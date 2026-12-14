"""Show or set how much RAM the firmware reserves for the N1X GPU.

The UEFI (PlatformMtkSiliconPolicyOverrideLibSec, UpdateDisplayFrmSettings)
reads EXPOSED_DISP_FRM at boot: u32 size in MiB, u64 increment, u64 minimum,
u8 IsSetFromWindows. The size is honored only when the variable is 21 bytes
long and the flag is 1; it is then rounded up to the increment (512 MiB),
raised to the minimum (4 GiB) and capped at a RAM-dependent maximum (62.5 GiB
with 128 GiB). With the flag at 0 the firmware writes its default there. The
reserved range is left out of the EFI memory map (Linux doesn't see it) and
goes to the GPU; Windows reports it as dedicated video memory. On Linux the
GPU allocates from system RAM, so a small reservation leaves the most memory
to both. DISP_FRM_STATUS holds the size reserved at this boot.
"""

import argparse
import fcntl
import os
import struct
import sys

GUID = "4b086294-0740-4f71-a7b5-85a329c7ec5f"
EFIVARS = "/sys/firmware/efi/efivars"
EXPOSED = f"{EFIVARS}/EXPOSED_DISP_FRM-{GUID}"
STATUS = f"{EFIVARS}/DISP_FRM_STATUS-{GUID}"
FS_IOC_GETFLAGS, FS_IOC_SETFLAGS, FS_IMMUTABLE_FL = 0x80086601, 0x40086602, 0x10


def read_var(path):
    raw = open(path, "rb").read()
    return raw[:4], bytearray(raw[4:])


def exposed():
    attrs, data = read_var(EXPOSED)
    if len(data) != 21:
        sys.exit(f"EXPOSED_DISP_FRM is {len(data)} bytes, expected 21; not touching it")
    mib, step, minimum = struct.unpack_from("<IQQ", data, 0)
    return attrs, data, mib, step, minimum, data[20]


def reserved():
    _, data = read_var(STATUS)
    return struct.unpack_from("<Q", data, 8)[0]


def write_exposed(attrs, data):
    # efivarfs files are immutable by default and need one write with the
    # attributes in front.
    fd = os.open(EXPOSED, os.O_RDONLY)
    try:
        flags = bytearray(4)
        fcntl.ioctl(fd, FS_IOC_GETFLAGS, flags)
        flags = struct.unpack("<I", flags)[0] & ~FS_IMMUTABLE_FL
        fcntl.ioctl(fd, FS_IOC_SETFLAGS, struct.pack("<I", flags))
    finally:
        os.close(fd)
    with open(EXPOSED, "wb", buffering=0) as f:
        f.write(attrs + bytes(data))
    if read_var(EXPOSED)[1] != data:
        sys.exit("EXPOSED_DISP_FRM did not read back as written")


def gib(n):
    return f"{n / 2**30:g} GiB"


def show():
    _, _, mib, step, minimum, flag = exposed()
    print(f"reserved now: {gib(reserved())}")
    if flag:
        print(f"requested:    {gib(mib << 20)} (applies at boot)")
    else:
        print(f"requested:    firmware default ({gib(mib << 20)})")
    print(f"limits:       at least {gib(minimum)}, steps of {step >> 20} MiB, "
          "at most a RAM-dependent maximum")


def set_size(value, quiet_if_same):
    attrs, data, mib, step, minimum, flag = exposed()
    if value == "default":
        if not flag:
            if not quiet_if_same:
                print("already the firmware default")
            return
        data[20] = 0
        write_exposed(attrs, data)
        print("set to the firmware default; reboot to apply")
        return

    want = int(value)
    if (want << 20) < minimum or (want << 20) % step:
        sys.exit(f"{want} MiB: must be at least {minimum >> 20} MiB "
                 f"and a multiple of {step >> 20} MiB")
    if flag and mib == want:
        if not quiet_if_same:
            print(f"already {gib(want << 20)}")
        if reserved() != want << 20:
            print(f"requested {gib(want << 20)}, reserved {gib(reserved())}: "
                  "reboot to apply (or the firmware capped it)")
        return
    struct.pack_into("<I", data, 0, want)
    data[20] = 1
    write_exposed(attrs, data)
    print(f"requested {gib(want << 20)} (was {gib(reserved())}); reboot to apply")


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = p.add_subparsers(dest="cmd")
    sub.add_parser("show", help="show the reserved and requested size (default)")
    s = sub.add_parser("set", help="request a size for the next boot")
    s.add_argument("size", help="size in MiB (multiple of 512, at least 4096), or 'default'")
    s.add_argument("--quiet-if-same", action="store_true", help=argparse.SUPPRESS)
    args = p.parse_args()

    if not os.path.exists(EXPOSED):
        sys.exit("no EXPOSED_DISP_FRM variable: not an N1X Surface firmware")
    if args.cmd == "set":
        set_size(args.size, args.quiet_if_same)
    else:
        show()


if __name__ == "__main__":
    main()
