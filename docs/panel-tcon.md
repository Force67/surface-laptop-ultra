# Built-in panel controller (TCON + backlight FPGA)

Notes on how Windows drives the Surface Laptop Ultra's mini-LED panel
(LGD07CD), worked out from the behaviour of Microsoft's
`SurfaceDisplayHardwareDriver` and `SurfacePanelDriver` (Windows DriverStore)
for interoperability. Nothing here is needed for SDR; the panel runs on its
power-on defaults. It matters for HDR, which is black on Linux (see
`modules/display.nix`).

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

## Linux HDR test (2026-12-12)

FPGA state read while KWin had the panel in HDR (BT2020_RGB), read-only:

| | SDR | HDR, 1-3 s | SDR again |
|---|---|---|---|
| average PWM | 0xCC93 | 0xC000 | 0xCC1F |
| SDR / HDR master current | 0x47 / 0x8E | 0x47 / 0x8E | 0x47 / 0x8E |
| TCON→FPGA current | 0x16 | 0x1E | 0x47 |
| TCON MCU status | 0x02 | 0x02 | 0x02 |

The TCON notices HDR on its own (TCON→FPGA current changes) and the
backlight stays on (~75 % PWM), so the black screen is the picture: the
TCON's HDR pixel path puts out black. Suspects: the HDR LUT selection
(`B6`/`B7` SPF/TPF LUT index, `FD` PLC LUT) and HDR local-dimming tuning
that Windows sends and Linux never does. 

Then the RAM-only start-up values Windows sends (from the driver's tables
for product 0x8E: LDC power profile, min PWM duty, average ratio, RGB
offset, TPF threshold, hybrid dimming mode 5, PLC ratio, demura, PLC
enable, SPF/TPF LUT index) were sent by hand, no flash commands: all
accepted, MCU ready throughout, and HDR showed a picture. The FPGA state in
HDR was the same as before, so these settings fix the TCON's picture path,
not the backlight. `display.nix` (`panelInit`) now sends them at boot and
after each panel reset.

Windows sends nothing to the TCON when it switches between SDR and HDR: the
TCON holds both value sets and switches by itself. The DEPROM_PROG line
Windows drives low at start-up ("UEFI bug WA") is GPIO45 on NVDA9221, and
is already an output at 0 on Linux.

Nothing about this TCON (MSHW0380) exists in the other Linux work for this
laptop (surface-ultra-misc, nixos-on-arm).
