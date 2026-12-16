# Built-in panel controller (TCON + backlight FPGA)

Notes on how Windows drives the Surface Laptop Ultra's mini-LED panel
(LGD07CD), worked out from the behaviour of Microsoft's
`SurfaceDisplayHardwareDriver` and `SurfacePanelDriver` (Windows DriverStore)
for interoperability. Nothing here is needed for SDR; the panel runs on its
power-on defaults. HDR on Linux needed one fix outside the TCON (HDR
metadata, below; see `modules/display.nix`).

## Hardware

ACPI `\_SB.I2C2.FINK` (`MSHW0380`, SSDT3), Linux `i2c-MSHW0380:00` on bus
`i2c-2`, 100 kHz, no Linux driver. Four I2C targets:

| addr | what |
|------|------|
| 0x60 | Novatek TCON status port |
| 0x62 | Novatek TCON command port |
| 0x6C | backlight FPGA (master current) |
| 0x40 | probably FPGA firmware programming: **never touch** |

`_CRS` also has a GPIO output (`\_SB.GIO0` pin 200); don't touch it either.
Windows picks this path from the UEFI variable
`GET_PRODUCT_INFO_VALUE-4aae3859-…` (product byte 0x8E).

## Protocol

Plain I2C, no length or checksum. TCON commands are writes to 0x62 of
`FF <opcode> <args>`, 16-bit values big-endian; SDR/HDR pairs are sent as
`<sdr> <hdr>`. Before each command Windows polls the MCU status: write
`00 F2` to 0x60, read 1 byte, 0x02 = ready (15 tries, 20 ms apart).

Read-only, tried on the laptop 2026-12-12:

    i2ctransfer -y 2 w2@0x60 0x00 0xf2 r1   -> 0x02 (ready)
    i2ctransfer -y 2 w1@0x6c 0x00 r1        -> 0x10 (FPGA firmware)
    i2ctransfer -y 2 w1@0x6c 0x01 r9        -> cc 93 47 8e 01 01 01 01 16

FPGA state: average PWM 0xCC93, SDR master current 0x47, HDR master current
0x8E, TCON→FPGA current 0x16 (bytes 0-1, 2, 3, 8).

## Commands

Runtime (believed lost at power-off; not tried):
`F5` backlight current / TCON PWM, `F7` dimming mode, `F8` local dimming,
`F4` edge dimming, `FA` PLC enable, `D1` LDC average ratio, `5B` LDC min PWM
duty, `9E` LDC RGB offset, `B6`/`B7` SPF/TPF LUT index, `FC`/`FD`/`FB` PLC LUT
select (SDR/HDR/logo), `9C` PLC ratio, `9B` PLC current scaling, `9A` TPF
bypass threshold. FPGA: write `03 <sdr> <hdr>` to 0x6C = master currents.

**Persistent (flash/EEPROM), never send:** `53 5A A8 B4 B5 BD 9F AB 9D 99 AC
AA 59 50 B8-BB AD-AF BC F3 5D E3`, the EEPROM reset, anything on 0x40. The
Windows driver itself rewrites boot defaults when its checksums disagree; a
Linux tool must not copy that.

## SDR → HDR on Windows

The panel driver sees the BT.2020/PQ output and tells the hardware driver
"HDR on". That sends the changed SDR/HDR tuning pairs (static local dimming:
ratio 0x60 both; min PWM 0x0400 SDR / 0x0029 HDR; PLC off SDR / on HDR, PLC
LUT 1) and the SDR/HDR master currents to the FPGA. There is no separate
"switch to HDR" command on this bus; the TCON holds both sets. HDR
brightness goes to the GPU driver in millinits.

## Linux HDR (2026-12-12)

FPGA register 01 read while KWin had the panel in HDR (BT2020_RGB). The first
16-bit word is the average PWM; its top two bits are flags, the low 12 bits the
duty (0xC000 = 0 %):

| | SDR | HDR, KWin 6.8.2 | HDR, patched KWin, peak 1000 | peak 2000 |
|---|---|---|---|---|
| average PWM | 0xCC50 (77 %) | 0xC000 (0 %) | 0xC5B4 (36 %) | 0xC450 (27 %) |
| TCON→FPGA current (byte 9) | 0x16-0x47 | 0x1E | 0x4B | 0x93 |
| screen | lit | black | lit | lit |

The black HDR screen was the backlight, not the picture. The TCON drives the
mini-LEDs from the HDR static metadata: it sets the LED current from the peak
luminance (byte 9: 0x1E at 400 nits, 0x26 at 500, 0x4B at 1000, 0x93 at
2000) and the PWM from the content. KWin takes the metadata's luminance fields
only from the EDID's CTA HDR block. This panel gives its luminance only in
DisplayID 2.0 (1000 nits full screen, 2000 nits at 10 %), so KWin sent
`max_display_mastering_luminance = max_cll = max_fall = 0` and the TCON put
out 0 % PWM. DPCD brightness (0x721 modes, 0x722, 0x734) has no effect in HDR.
DPCD is otherwise identical between SDR and HDR, apart from 0x721
(0x84 → 0x04, nvidia-drm) and 0x739-0x73B (applied luminance:
270 nits → 0xFFF).

`pkgs/kwin/hdr-metadata-fallback.patch` makes KWin fall back to its
tone-mapping luminance (user overrides, else 800 nits peak). `display.nix`
sets the overrides to the panel's 2000/1000 nits and the HDR SDR reference
to 600 nits. KWin's default of 200 nits looked much darker than SDR, 800
too bright.

KWin 6.8 dropped those overrides from its output config again (2026-12-16:
metadata back at 800/600 nits). Since then `display.nix` gives KWin Windows'
`SurfaceHDR.icm` as the HDR profile instead: KWin reads 2000 nits peak from
its MHC2 tag and 1000 nits average from `lumi`, and the metadata carries
those (checked with drm_info: `max_cll` 2000, `max_fall` 1000). The SDR
reference then follows the brightness slider, up to 1000 nits.

Not known whether HDR also needs the RAM-only start-up values below (LDC
power profile, min PWM duty, average ratio, RGB offset, TPF threshold, hybrid
dimming mode 5, PLC ratio, demura, PLC enable, SPF/TPF LUT index; from the
driver's tables for product 0x8E, no flash commands). They were sent in every
working test, and Windows sends them at each start, so `display.nix`
(`panelInit`) sends them at boot and after a panel reset in SDR.

Windows sends nothing to the TCON when it switches between SDR and HDR: the
TCON holds both value sets and switches by itself. The DEPROM_PROG line
Windows drives low at start-up ("UEFI bug WA") is GPIO45 on NVDA9221, and
is already an output at 0 on Linux.

Nothing about this TCON (MSHW0380) exists in the other Linux work for this
laptop (surface-ultra-misc, nixos-on-arm).
