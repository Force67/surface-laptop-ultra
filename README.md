# NixOS on the Surface Laptop Ultra

NixOS modules for the Microsoft Surface Laptop Ultra (NVIDIA N1X, aarch64).
They build on the `surface-laptop-ultra` module from
[nixos-on-arm](https://github.com/ProjectInitiative/nixos-on-arm) and add what
the machine (tested on UEFI 8.53.1) needs on top: drivers, firmware handling,
audio, display, power and thermal fixes. Desktop, users, disks and remote
access are left to the host flake.

## Use

```nix
{
  inputs = {
    surface-laptop-ultra.url = "git+https://github.com/Force67/surface-laptop-ultra";
    # One nixpkgs for host and hardware: the one nixos-on-arm is tested with.
    nixos-on-arm.follows = "surface-laptop-ultra/nixos-on-arm";
    nixpkgs.follows = "surface-laptop-ultra/nixpkgs";
  };

  outputs = { nixpkgs, surface-laptop-ultra, ... }: {
    nixosConfigurations.my-laptop = nixpkgs.lib.nixosSystem {
      system = "aarch64-linux";
      modules = [
        surface-laptop-ultra.nixosModules.default
        surface-laptop-ultra.nixosModules.face-unlock # optional
        ./configuration.nix # desktop, users, file systems, ...
      ];
    };
  };
}
```

The repository is private: Nix fetches it with git, so git needs GitHub
credentials (for example `gh auth setup-git`).

After the first boot, copy the files that can't be redistributed from the
Windows partition: `sudo slu-windows-assets` (see below).

## Modules

| `nixosModules.` | File | Purpose |
|---|---|---|
| `default` | | all of the below except `face-unlock` and `installer` |
| `surface-laptop-ultra` | | nixos-on-arm's module plus `base` |
| `base` | `modules/surface-laptop-ultra.nix` | enables nixos-on-arm's module; module signing fix, NVIDIA carveout memmap (ranges from the IORT), GPU driver trim, no boot wait for the TPM |
| `n1x-kernel` | `modules/n1x-kernel.nix` | MT8901 drivers from the Omarchy kernel: power_wrap, audio (speakers, mics, jack), SPI (light sensor), USB4, suspend-to-idle; TPM over FF-A |
| `camera` | `modules/camera.nix` | front and IR cameras (libcamera through PipeWire) |
| `windows-assets` | `modules/windows-assets.nix` | `slu-windows-assets`: copies firmware and colour profiles from Windows |
| `alsa-ucm` | `modules/alsa-ucm.nix` | one ALSA UCM tree with the Surface profile; alsa-lib never reads `/etc/alsa/ucm2` |
| `speaker-amp` | `modules/speaker-amp.nix` | speakers as on Windows: amp DSP firmware + tuning, L/R routing, bass/limiter filter; "Voice Clarity" mic |
| `display` | `modules/display.nix` | built-in panel: Surface colour profile and VRR defaults, `slu-color`, HDR (patched KWin, HDR-aware brightness daemon) |
| `thermald` | `modules/thermald.nix` | `n1x-thermald` with GPU boost (moves SoC power from CPU to GPU); 80 W on AC, Windows' 42.5 W on battery or in Power Saver |
| `power-profiles` | `modules/power-profiles.nix` | `n1x-ppd`: Windows' processor power management (CPPC autonomous mode, per-class EPP and minimum clock, X925 cores preferred for the session) behind the power-profiles-daemon API, so KDE's power mode switch works; replaces power-profiles-daemon |
| `gpu-memory` | `modules/gpu-memory.nix` | `n1x-gpu-memory`: the RAM the firmware reserves for the GPU (default half of RAM, minimum 4 GiB); `hardware.surface-laptop-ultra.gpuMemory` keeps it set |
| `charger` | `modules/charger.nix` | patched `surface_charger`: detects the charger from the battery state (the EC never reports it) |
| `touchpad` | `modules/touchpad.nix` | `slu-touchpad-haptics`: haptic click strength, firmware default unless set |
| `usb-c` | `modules/usb-c.nix` | USB-C ports in `/sys/class/typec` with PD contracts and USB power supplies: `surface_ucsi` drives the EC's UCSI interface |
| `hibernate` | `modules/hibernate.nix` | hibernation with the NVIDIA driver loaded, experimental; does nothing unless `hardware.surface-laptop-ultra.hibernate.enable` is set, see [docs/hibernation.md](docs/hibernation.md) |
| `face-unlock` | `modules/face-unlock.nix` | IR face unlock (Howdy) for sudo, lock screen and polkit |
| `installer` | `modules/installer.nix` | settings for a live/installer ISO built with `surface-laptop-ultra` |

Options under `hardware.surface-laptop-ultra.display`: `colorProfile`
(`enhanced`, `vivid`, `developer`, `edid`, `off`), `vrr` (`always`,
`automatic`, `never`), `hdr` (offers KDE's HDR switch, patches KWin's HDR
metadata), `hdrColorProfile` (`surface`: Windows' HDR profile, 2000/1000
nits; `edid`), `panelInit` (sends the panel
controller Windows' start-up settings, see [docs/panel-tcon.md](docs/panel-tcon.md)).

`pkgs/` holds the local sources and patches, `docs/` notes on the hardware.

## Files from Windows (not in this repository)

| Path | What |
|---|---|
| `/var/lib/firmware/nvidia/n1x/nvCCU.img` | camera CCU firmware (NVIDIA) |
| `/var/lib/firmware/realtek/rt1320/*.dat` | speaker amp DSP firmware and tuning (Realtek/Microsoft) |
| `/var/lib/color/icc/Surface*.icm` | display colour profiles (Microsoft) |

`slu-windows-assets` recreates them: it mounts the Windows partition
read-only (BitLocker clear key via libbde). The kernel finds
`/var/lib/firmware` through `/lib/firmware/updates`.

## Hardware status

| Part | Status |
|---|---|
| Display, NVIDIA (nvidia-open 620.85.02), HDMI | works; carveout memmap from the IORT RMR ranges |
| Keyboard, touchpad, touchscreen | work |
| Keyboard backlight, display brightness | work |
| Wi-Fi (MT7925), Bluetooth | work |
| USB-C Ethernet, USB4 | work: `n1x-kernel` adds `thunderbolt_platform` for the three N1x USB4 routers (`boltctl domains`) |
| Battery, fan, thermals | work (SSAM) |
| USB-C port info | `usb-c`: `/sys/class/typec/port0..2` (roles, partner, cable, alternate modes), PD source and sink capabilities, a `ucsi-source-psy-*` power supply per port (charger voltage and current). Plug and unplug events come from the EC |
| Charger detection | `charger`: the EC always reports AC; online is taken from the battery state, polled every 2 s |
| HDMI audio | works |
| Speakers, microphones, jack | work: MT8901 driver (`n1x-kernel`), UCM profile (`alsa-ucm`), both amps run Microsoft's DSP firmware and tuning (`speaker-amp`) |
| Front and IR cameras | work, need the firmware above |
| Ambient light sensor | works (iio `als`): `n1x-kernel` SPI controller + nixos-on-arm's `n1x-spi-hid` |
| HDR on the built-in panel | works with `display.hdr`: KWin uses Windows' `SurfaceHDR.icm` (2000 nits peak, 1000 average) and is patched to send that luminance in the HDR metadata (the TCON switches the backlight off at 0 nits). Switch in Display Settings; see [docs/panel-tcon.md](docs/panel-tcon.md) |
| Suspend (s2idle) | works with `n1x-kernel`, as long as systemd's `RuntimeWatchdogSec` stays off (the SBSA watchdog can't be stopped once armed). See [docs/sleep.md](docs/sleep.md) |
| Hibernation | experimental, off by default: `hibernate.enable`, see [docs/hibernation.md](docs/hibernation.md) |
| TPM | works with `n1x-kernel` (TPM 2.0 over Arm FF-A): `systemd-analyze has-tpm2`, `systemd-cryptenroll --tpm2-device=auto` |

## Windows parity

| Windows | Linux here |
|---|---|
| Surface colour modes (Enhanced/Vivid/sRGB) | `slu-color enhanced\|vivid\|developer`, default Enhanced. KWin maps sRGB content into the panel's wide gamut; KWin applies the profiles' MHC2 calibration like Windows. `SurfacesRGB.icm` claims sRGB primaries for the panel, so it isn't offered |
| Dynamic refresh rate | VRR 24-120 Hz on the panel, `always` by default (`slu-color vrr always\|automatic\|never`) |
| Realtek amp DSP + Dolby speaker tuning | `speaker-amp` |
| Voice Clarity | "Voice Clarity" microphone (WebRTC AEC + noise suppression) |
| Windows Hello face | Howdy with the IR camera (weaker: no liveness check) |
| Battery limit (80%) | Surface UEFI setting "Battery Limit"; applies to every OS |
| Power modes (Best performance / Balanced / Power saver) and Surface's PPM tuning | `power-profiles`: KDE's Performance / Balanced / Power Saver apply the values Windows provisions for this machine (`pkgs/n1x-ppd/n1x-ppd.py` lists them). Bursty CPU work 52 → 33 ms, idle SoC ~21 → ~11 W against the kernel defaults. Not done: the 6 s all-core burst on app launch |
| GPU memory split (dedicated / shared) | `gpu-memory`: the UEFI reserves `EXPOSED_DISP_FRM` MiB for the GPU at boot (default half of RAM: 62.5 of 128 GiB), left out of Linux's memory map. On Linux the GPU allocates from system RAM and only display buffers live in the reservation, so `gpuMemory = 4096` (the firmware minimum) gives Linux 120 GiB that CPU and GPU share; a 96 GiB CUDA allocation works. Applies at the next boot, for Windows too |
| NVIDIA Dynamic Boost | `thermald`: nvidia-powerd can't work on N1X (the GSP refuses GPU power limits), so n1x-thermald lowers the CPU cap to 60 % in steps while a busy GPU is held back at the SoC's 80 W limit. GPU 1870 → 2255 MHz, about +10 % frames in a combined load. `boost = off` in `/etc/n1x-thermald.conf` disables it |
| Adaptive brightness | `n1x-edp-backlight` with the light sensor |
| USB-C port and charger info (UCSI) | `usb-c`: the same UCSI interface (HID feature report 0x32 on SAM HID instance 7) through `surface_ucsi`; see the comments in `pkgs/surface-ucsi/surface_ucsi.c` |
| Touchpad haptic intensity | `slu-touchpad-haptics <0-100>`, or `hardware.surface-laptop-ultra.touchpad.hapticIntensity`. Unset, both systems use the touchpad's firmware default. The firmware can't report the current value |

## Notes

- Kernel 7.3.8 with nixos-on-arm patches. Do not move to 7.4 before
  nvidia-open supports it.
- `nvme.quirks=...simple_suspend` oopses on 7.3.8 and hangs boot; it is off.
- Every out-of-tree module is signed via a `MAKEFLAGS` override: this
  nixpkgs expects a `.ko.cer` next to each module. Out-of-tree modules
  install to `updates/`, which wins over the in-tree copies.
- The camera driver needs identity IOMMU domains for the camera blocks,
  which `slu-camera-iommu.service` sets at boot.
- Module order matters for reproducing a system bit for bit: the merge order
  of list options (packages, kernel parameters) follows the import order and
  depth. Using `default` instead of listing the modules gives the same
  system with those lists in a different order.
