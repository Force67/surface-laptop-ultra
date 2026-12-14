// Give the NVIDIA N1x GPU carveout a memmap on the Surface Laptop Ultra.
//
// The firmware leaves the GPU's carveouts (IORT RMR ranges) out of the EFI
// memory map, so Linux has no struct pages for them, and the NVIDIA driver's
// vmap() of allocations that mix them with RAM fails (vmalloc.c pfn_valid
// WARN, "Unable to allocate LUT memory"). On the Dell/ASUS N1x laptops the
// firmware lists the carveout as reserved memory, which gives it a memmap but
// no linear mapping. This reproduces that state: memremap_pages() with
// MEMORY_DEVICE_PRIVATE adds struct pages without mapping the range, so the
// CPU never touches the carveout unless a driver maps it. Load before nvidia.
//
// The ranges come from the IORT RMR nodes, because their size follows the
// firmware's GPU memory reservation (EXPOSED_DISP_FRM, 4 GiB to half of RAM,
// see pkgs/n1x-gpu-memory): on UEFI 8.53.1 with 128 GiB and the default
// 62.5 GiB the RMR is 0x200000000-0x119fffffff, plus 0x1fd000000-0x1ffffffff
// and 0xa1600000-0xb97fffff. Every part of an RMR range that has no memmap gets
// one, except that a hole over 8 GiB only gets its first 4 GiB (display
// surfaces) and last 1 GiB (nvidia-modeset puts its output LUT at the top,
// seen at 0x119fffb000): struct pages for all 62.5 GiB would cost 1 GiB of
// RAM, and the driver allocates everything else from system memory.
#include <linux/acpi.h>
#include <linux/module.h>
#include <linux/memremap.h>
#include <linux/mm.h>
#include <linux/pagemap.h>
#include <linux/sizes.h>
#include <linux/slab.h>

#define N1X_MAX_RANGES	16
#define N1X_FULL_LIMIT	(8ULL * SZ_1G)
#define N1X_HEAD	(4ULL * SZ_1G)
#define N1X_TAIL	(1ULL * SZ_1G)

static struct dev_pagemap *n1x_pgmaps;
static int n1x_count;

static void n1x_folio_free(struct folio *folio)
{
	/* Nothing to free: the pages belong to the firmware carveout. */
}

static vm_fault_t n1x_migrate_to_ram(struct vm_fault *vmf)
{
	/* No user mappings ever point at these pages. */
	return VM_FAULT_SIGBUS;
}

static const struct dev_pagemap_ops n1x_ops = {
	.folio_free = n1x_folio_free,
	.migrate_to_ram = n1x_migrate_to_ram,
};

/*
 * Device-private pages start with refcount 0, so a get_page()/put_page() pair
 * from a driver would "free" them. Hold one reference on each, like the
 * reserved pages the Dell/ASUS firmware's memmap has, and drop it on unload.
 */
static void n1x_hold_pages(struct dev_pagemap *pgmap, bool hold)
{
	unsigned long pfn;

	for (pfn = PHYS_PFN(pgmap->range.start);
	     pfn <= PHYS_PFN(pgmap->range.end); pfn++) {
		struct page *page = pfn_to_page(pfn);

		if (hold) {
			zone_device_page_init(page, pgmap, 0);
			if (PageLocked(page))
				unlock_page(page);
		} else if (page_ref_count(page) == 1) {
			put_page(page);
		}
		if ((pfn & 0xffff) == 0)
			cond_resched();
	}
}

static void n1x_unmap_all(void)
{
	while (n1x_count > 0) {
		struct dev_pagemap *pgmap = &n1x_pgmaps[--n1x_count];

		n1x_hold_pages(pgmap, false);
		memunmap_pages(pgmap);
	}
}

static int n1x_map(u64 start, u64 end)
{
	struct dev_pagemap *pgmap;
	void *ret;

	if (n1x_count == N1X_MAX_RANGES) {
		pr_warn("n1x_carveout: too many ranges, skipping %#llx-%#llx\n",
			start, end);
		return 0;
	}

	pgmap = &n1x_pgmaps[n1x_count];
	pgmap->type = MEMORY_DEVICE_PRIVATE;
	pgmap->range.start = start;
	pgmap->range.end = end;
	pgmap->nr_range = 1;
	pgmap->ops = &n1x_ops;
	pgmap->owner = &n1x_pgmaps;

	ret = memremap_pages(pgmap, NUMA_NO_NODE);
	if (IS_ERR(ret)) {
		pr_err("n1x_carveout: memremap_pages %#llx-%#llx failed: %ld\n",
		       start, end, PTR_ERR(ret));
		return PTR_ERR(ret);
	}
	n1x_count++;
	n1x_hold_pages(pgmap, true);
	pr_info("n1x_carveout: memmap for %#llx-%#llx\n", start, end);
	return 0;
}

/* Map one run of subsections without a memmap, [start, end). */
static int n1x_map_hole(u64 start, u64 end)
{
	int err;

	if (end - start <= N1X_FULL_LIMIT)
		return n1x_map(start, end - 1);

	err = n1x_map(start, start + N1X_HEAD - 1);
	if (!err)
		err = n1x_map(end - N1X_TAIL, end - 1);
	return err;
}

/*
 * Walk an RMR range in subsections (the memmap's granularity) and map every
 * run that has no struct pages. Parts that are RAM, or share a memory section
 * with RAM, already have them.
 */
static int n1x_map_rmr(u64 base, u64 len)
{
	u64 start = ALIGN(base, SUBSECTION_SIZE);
	u64 end = ALIGN_DOWN(base + len, SUBSECTION_SIZE);
	u64 hole = 0, addr;
	bool in_hole = false;
	int err;

	pr_info("n1x_carveout: RMR %#llx-%#llx (%llu MiB)\n",
		base, base + len - 1, len >> 20);

	for (addr = start; addr < end; addr += SUBSECTION_SIZE) {
		bool valid = pfn_valid(PHYS_PFN(addr));

		if (!valid && !in_hole) {
			hole = addr;
			in_hole = true;
		} else if (valid && in_hole) {
			err = n1x_map_hole(hole, addr);
			if (err)
				return err;
			in_hole = false;
		}
	}
	return in_hole ? n1x_map_hole(hole, end) : 0;
}

static int n1x_walk_iort(struct acpi_table_header *table)
{
	struct acpi_table_iort *iort = (struct acpi_table_iort *)table;
	struct acpi_iort_node *node;
	void *table_end = (void *)table + table->length;
	u32 i, j;
	int err;

	node = ACPI_ADD_PTR(struct acpi_iort_node, iort, iort->node_offset);
	for (i = 0; i < iort->node_count; i++) {
		if ((void *)node + sizeof(*node) > table_end ||
		    !node->length || (void *)node + node->length > table_end) {
			pr_err("n1x_carveout: IORT node %u out of bounds\n", i);
			return -EINVAL;
		}

		/* Revision 0 RMR nodes predate the spec (IORT E.c) layout. */
		if (node->type == ACPI_IORT_NODE_RMR && node->revision >= 1) {
			struct acpi_iort_rmr *rmr = (void *)node->node_data;
			struct acpi_iort_rmr_desc *desc;

			desc = ACPI_ADD_PTR(struct acpi_iort_rmr_desc, node,
					    rmr->rmr_offset);
			for (j = 0; j < rmr->rmr_count; j++, desc++) {
				if ((void *)(desc + 1) > (void *)node + node->length)
					break;
				err = n1x_map_rmr(desc->base_address, desc->length);
				if (err)
					return err;
			}
		}
		node = ACPI_ADD_PTR(struct acpi_iort_node, node, node->length);
	}
	return 0;
}

static int __init n1x_init(void)
{
	struct acpi_table_header *table;
	acpi_status status;
	int err;

	status = acpi_get_table(ACPI_SIG_IORT, 0, &table);
	if (ACPI_FAILURE(status)) {
		pr_info("n1x_carveout: no IORT, nothing to do\n");
		return 0;
	}

	n1x_pgmaps = kcalloc(N1X_MAX_RANGES, sizeof(*n1x_pgmaps), GFP_KERNEL);
	if (!n1x_pgmaps) {
		acpi_put_table(table);
		return -ENOMEM;
	}

	err = n1x_walk_iort(table);
	acpi_put_table(table);
	if (err) {
		n1x_unmap_all();
		kfree(n1x_pgmaps);
	}
	return err;
}

static void __exit n1x_exit(void)
{
	n1x_unmap_all();
	kfree(n1x_pgmaps);
}

module_init(n1x_init);
module_exit(n1x_exit);
MODULE_DESCRIPTION("memmap for the NVIDIA N1x GPU carveout (Surface Laptop Ultra)");
MODULE_LICENSE("GPL");
