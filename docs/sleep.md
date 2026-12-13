# Suspend-to-idle

Status: broken. Hosts should refuse every sleep state (`systemd.sleep.settings`)
and let the lid lock the session.

## Kernel with the sleep patches (2026-12-13)

`n1x-kernel` carries Omarchy's suspend-to-idle set (1021, 1023, 1024, 1031,
1090, 1091, 1095, 1119). On this laptop, UEFI 8.53.1, with a USB-C Ethernet
adapter on port 0, every real s2idle entry reset the SoC:

| Test | Result |
|---|---|
| `pm_test=devices` (all drivers suspend and resume, no sleep) | passes |
| `pm_test=platform` (adds the late/noirq phases: PCIe host gating, LPS0 notifications) | passes |
| real s2idle, wake timer at 60 s | reset |
| real s2idle, 30 s, `thunderbolt_platform` unloaded | reset |
| real s2idle, 30 s, TPM unbound (`tpm_crb`, `ffa-crb`) | reset |
| real s2idle, 30 s, DRIPS idle states (state5/6) disabled | reset |
| real s2idle, 30 s, every idle state except WFI disabled | reset |
| real s2idle, 30 s, "ISO" suspend mode written to SYSRAM by hand | reset |
| real s2idle, 30 s, xhci-mtk-v2 (1092, 1093, 1097) and the ISO flag at boot | reset |
| same, NVIDIA driver blacklisted (`no-nvidia`) | reset |

The machine comes back within one or two seconds of the reset (journal: last
line `PM: suspend entry (s2idle)`, next boot's first line about 6 to 12 s
later, which includes UEFI and the 5 s GRUB menu). There is no pstore record,
so it's a hardware reset, not a panic. The resets happen well before the wake
timer fires.

So the drivers and the noirq hooks are fine, and the CPU idle state doesn't
matter. The reset comes once the CPUs actually idle: in `pm_test` they
busy-wait instead. At that point the SoC's power manager (SSPM) takes over,
with the LPS0 entry notifications sent, the PCIe hosts gated (1091) and the
NVMe drive shut down (1119).

What Windows does differently (from its drivers, 2026-12-13):

- `nvpep.sys` (the PEP for NVDA6210) writes the suspend mode "ISO"
  (0x4F5349) to SPM SYSRAM 0x12FF00 and the DVFSRC flag to 0x12FC00 at boot
  and after hibernate. power_wrap now writes both.
- `nvxhcifilter.sys` sits below the xHCI controllers (NVDA8000/8001) and
  powers them down through Power Wrap with the IPPC asleep. Omarchy's
  xhci-mtk-v2 (1092) does the same and is in the kernel now: all USB ports
  work with it, but the SoC still resets.
- The rest of the PEP sends SSPM commands from data tables when the platform
  enters its idle state. Linux doesn't send those yet.

Not tested yet:

- Without the USB-C Ethernet adapter. nixos-on-arm warns that "a bad SSPM
  USB4 power request can reset the SoC" with a USB4 device attached; the
  adapter was the only network link, so it stayed in.
- Kernels without 1091 (PCIe host gating) or 1119 (NVMe shutdown). The old
  kernel had neither and survived one suspend (it froze on the second).

## How to test without hands at the laptop

`n1x_wake_timer` (loaded on godbook) has a one-shot alarm:

```sh
echo 0  > /sys/module/n1x_wake_timer/parameters/period
echo 30 > /sys/module/n1x_wake_timer/parameters/seconds
echo mem > /sys/power/state     # bypasses systemd's AllowSuspend=no
```

Run it as a detached unit (`systemd-run`, with `PATH` set in the script) that
logs to disk with `sync` after every line. The hardware watchdog does not run
during s2idle, so only the wake timer brings the machine back from a hang.
