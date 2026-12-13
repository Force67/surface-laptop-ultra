# Suspend-to-idle

Status: works on `n1x-kernel` as long as nothing arms the SBSA hardware
watchdog. Do not set systemd's `RuntimeWatchdogSec`: the module warns when it
is set.

## The SoC reset was the hardware watchdog (2026-12-13)

Every s2idle entry, and every `pm_test` run with a long enough hold, reset the
SoC a few seconds in. The cause was systemd's runtime watchdog
(`RuntimeWatchdogSec=30s` on godbook):

- On this SoC a write of 0 to the SBSA watchdog's control register (WCS) does
  not stop it. Once armed, it fires about 15 s after the last refresh.
- `sbsa_gwdt` "stops" the watchdog in its suspend callback, and freezing tasks
  stops systemd's refreshes. Either way the watchdog runs out within 15 s, so
  the reset came 2 to 16 s after the start of a sleep, depending on when the
  last refresh was.
- With the runtime watchdog stopped by hand while awake
  (`busctl set-property ... RuntimeWatchdogUSec t 0`), the laptop reset
  3 s later, with nothing suspended.
- `pm_test=freezer` (tasks frozen, no device touched) reset too.

The UEFI CPER record (`HwErrRec*`) of these resets is the same as that of a
clean reboot. The firmware clears RAM on the way, so there is no pstore record
and no surviving trace buffer.

A reboot disarms the watchdog. With `RuntimeWatchdogSec` off, the next boot
shows it unarmed (`/sys/class/watchdog/watchdog0/status` 0x0), and on the same
boot, with the stock EC driver and no test hooks, everything passed:

| Test | Result |
|---|---|
| `pm_test=platform`, 30 s hold, twice | passes |
| real s2idle, wake timer at 30 s, twice in a row | passes |

Windows never arms this watchdog.

Earlier findings that this explains, and that were wrong:

- `pm_test=devices` and `platform` "passed" with the default 5 s hold: the
  refresh before the freeze happened to be recent enough.
- The EC's D0-exit notification and individual device power-downs looked
  like triggers in single runs. With the watchdog armed, any run of more than
  about 15 s reset at random, so single runs could not tell them apart.
  `surface_aggregator` also sends display-off and D0-exit to the EC when it
  is unbound or removed, which broke those tests' "EC left in D0" setup.
- The resets with xhci-mtk-v2, the ISO suspend mode, `no-nvidia`, idle states
  disabled, TPM unbound and USB4 unloaded all had the watchdog armed.

xhci-mtk-v2 (1092, 1093, 1097) and the ISO/DVFSRC flags that `nvpep.sys`
writes stay in the kernel: they match Windows and do no harm. Whether the SoC
reaches DRIPS during sleep, and the power draw, are not measured yet.

## How to test without hands at the laptop

`n1x_wake_timer` (loaded on godbook) has a one-shot alarm:

```sh
echo 0  > /sys/module/n1x_wake_timer/parameters/period
echo 30 > /sys/module/n1x_wake_timer/parameters/seconds
echo mem > /sys/power/state     # bypasses systemd's AllowSuspend=no
```

Run it as a detached unit (`systemd-run`, with `PATH` set in the script) that
logs to disk with `sync` after every line. Only the wake timer brings the
machine back from a hang in s2idle: the hardware watchdog must stay unarmed.
