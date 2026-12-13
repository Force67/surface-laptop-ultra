# MT8901 drivers that vanilla 7.3 lacks, ported from NVIDIA's series in the
# Omarchy kernel (which runs on this laptop), on top of nixos-on-arm's subset:
#
#   power_wrap  SSPM power/clock requests that audio and SPI depend on
#               (nixos-on-arm leaves it out)
#   1030        audio: MT8901 AFE, SoundWire manager and machine driver for
#               the speakers (2x RT1320), microphones and jack (RT721)
#   1034/1035   SoundWire link quiesce and RT1320 regcache fixes
#   1060        sound card subsystem ID
#   gist        this laptop's codec layout in the SoundWire machine table
#   1094        NVDA0210 SPI controllers: SPI3 carries the sensor hub with
#               the ambient light sensor (driver: nixos-on-arm's n1x-spi-hid)
#
# nixos-on-arm already provides the rest: the RT721 jack codec backport, the
# SoundWire pad drive module, the UCM profile and n1x-sdw-settle.
{ lib, pkgs, ... }:

let
  omarchy =
    name: hash:
    pkgs.fetchurl {
      url = "https://raw.githubusercontent.com/omacom/omarchy-pkgs/c43e20d049889de9fbd0b720bf60e7b6bfdf98f5/pkgbuilds/linux-omarchy-aarch64/${name}";
      inherit hash;
    };

  # Only the power_wrap commits (11-17) of the platform series; the rest of
  # it is what nixos-on-arm's 0010-0020 patches already carry.
  powerWrap = pkgs.runCommand "n1x-power-wrap.patch" { nativeBuildInputs = [ pkgs.git ]; } ''
    mkdir split
    git mailsplit -osplit ${omarchy "1000-n1x-mediatek-platform.patch" "sha256-aYvliCH+hyspRa0KEtx+Mu/lXdKlaE21+id23lEjGxw="} >/dev/null
    grep -q "power_wrap: release usb4" split/0017
    cat split/00{11..17} > $out
  '';

  patch = name: file: {
    inherit name;
    patch = file;
  };
in
{
  boot.kernelPatches = [
    (patch "n1x-power-wrap" powerWrap)
    (patch "power-wrap-lps0" (
      omarchy "1111-power_wrap-send-the-LPS0-notifications-on-MT8901.patch" "sha256-vSZL0x1cFr3a/CNlpDBe3eqT4dkNUEabHsnBiINiNd0="
    ))
    (patch "power-wrap-s2idle" (
      omarchy "1113-power_wrap-use-suspend-to-idle-by-default-on-MT8901.patch" "sha256-kcwqfnlU1kc1CAySQqn8V0d8MTUtyzgtYPyFclErnhI="
    ))
    # Omarchy's 1112 needs a newer power_wrap; same effect for this laptop.
    (patch "power-wrap-keep-usb4" ../pkgs/kernel-patches/power-wrap-keep-usb4.patch)
    (patch "n1x-audio" (
      omarchy "1030-n1x-audio.patch" "sha256-R+U5GJy7D25pRCIoT9nnBYtQelRl/p3XBUg0Q1lxZPY="
    ))
    (patch "sdw-mtk-quiesce" (
      omarchy "1034-soundwire-mediatek-close-the-interrupt-gate-before-quiescing-a-link.patch" "sha256-AlF2bFKt0N+3kmFt2TJEqiQvQG3X/4sg7sBDs/5Q+kc="
    ))
    (patch "rt1320-regcache" (
      omarchy "1035-ASoC-rt1320-sdw-sync-regcache-on-attach.patch" "sha256-YCwYF4pmY+joRJ63/4PeSCK3QPVyLkss9mxFopp4B18="
    ))
    (patch "mt8901-card-ssid" (
      omarchy "1060-ASoC-mediatek-mt8901-give-the-card-the-ACPI-subsystem-ID.patch" "sha256-djwThVnX8cgxpuprKKO6PIicWGYombzDVw1J/8Trox0="
    ))
    (patch "surface-ultra-mach" (
      pkgs.fetchurl {
        url = "https://gist.githubusercontent.com/teo-casares/8b64949638e1952602a7f435bb34d5b8/raw/surface-ultra-mach.patch";
        hash = "sha256-YIPjPMSE5LI2undVvLEmK7zat9b0ItGVSpXKGtATAbs=";
      }
    ))
    (patch "spi-mt65xx-acpi" (
      omarchy "1094-spi-mt65xx-enable-ACPI-and-power-management.patch" "sha256-TZf1S0X8v5ZMi9+iYtdzkiB+bn7MJtW8KAN6v6MYJUw="
    ))
    {
      name = "n1x-kernel-config";
      patch = null;
      structuredExtraConfig = with lib.kernel; {
        MTK_POWER_WRAP = yes;
        SOUNDWIRE_MTK = module;
        SND_SOC_MT8901 = module;
        SND_SOC_MT8901_LEGACY_SDW_MACH = module;
        SPI_MT65XX = module;
      };
    }
  ];
}
