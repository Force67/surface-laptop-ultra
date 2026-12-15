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
#   USB4        1071-1089, 1105, 0605: thunderbolt_platform, the connection
#               manager for the N1x USB4 host routers, and its fixes
#   sleep       1021-1031, 1090-1095, 1119: suspend-to-idle on the N1x
#   TPM         FF-A transport built in, so the built-in tpm_crb can use it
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
  omarchyPatch = file: hash: patch (lib.removeSuffix ".patch" file) (omarchy file hash);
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
    # i2c-mt65xx: read the bus speed from the ACPI I2cSerialBus ConnectionSpeed
    # (400 kHz on the touchscreen, touchpad and keyboard buses) instead of
    # falling back to 100 kHz.
    (patch "i2c-mt65xx-acpi-bus-speed" ../pkgs/kernel-patches/i2c-mt65xx-acpi-bus-speed.patch)
  ]
  # USB4: a connection manager for the N1x host routers (\_SB.UBF0-2,
  # NVDA8100), which are ACPI platform devices, not PCIe NHIs; without it USB4
  # and Thunderbolt devices only get their USB functions. Omarchy's 1076 is
  # ported to this power_wrap.
  ++ map (p: p // { name = "usb4-" + p.name; }) [
    (omarchyPatch "0605-thunderbolt-pcie-rescan-after-tunnel.patch" "sha256-72b2wyrJijEbdDcmWyGoxwdG8epN++KK/2Ved40Jwos=")
    (omarchyPatch "1071-usb-typec-ucsi-acpi-query-the-_DSM-functions-before-using-them.patch" "sha256-4TBegVORBwDNZJ2cD/bZN2x/Fp8SVDQeG8K4LHItHGk=")
    (omarchyPatch "1073-thunderbolt-check-for-a-PCI-NHI-before-treating-it-as-one.patch" "sha256-DLqwyHTbwqzwMQyuJOWhbyhT2GIYpojim+tzlOEKYaM=")
    (omarchyPatch "1074-thunderbolt-nhi-let-a-single-wired-interrupt-service-the-rings.patch" "sha256-HCWa7XukAE+jI6yUyfTor464M/WfTdjJ2r1ggPuzuzE=")
    (omarchyPatch "1075-thunderbolt-nhi-share-teardown-and-export-the-NHI-core.patch" "sha256-cd3n56RX5PXp+h57HuauvJfuqOC8BaLAWtG+/lcmFbc=")
    (patch "power-wrap-usb4-released" ../pkgs/kernel-patches/power-wrap-usb4-released.patch)
    (omarchyPatch "1077-thunderbolt-add-a-driver-for-USB4-host-interfaces-described-by-ACPI.patch" "sha256-nuUHDgTcLKOgGDwPQmSp11hXV+HD+V0387qR1v4INSk=")
    (omarchyPatch "1078-PCI-Keep-hotplug-bridges-below-a-switch-to-their-share-of-bus-numbers.patch" "sha256-yHulGbt99nFLSahIzDHKym+Ro/oygF+UfvTPyR9n9O8=")
    (omarchyPatch "1079-thunderbolt-quirks-disable-CL-states-on-the-NVIDIA-N1x-host-router.patch" "sha256-KFeidnAQKdRs2Entavl5lxSi9wTyDgzfmlMIYIX/jE0=")
    (omarchyPatch "1080-thunderbolt-keep-the-NVIDIA-N1x-routers-awake-in-system-sleep.patch" "sha256-hdax7P33QD9EmebnmUnlfpsO4bAT+r+3/F+FuArF1JU=")
    (omarchyPatch "1081-thunderbolt-platform-leave-the-N1x-host-routers-powered.patch" "sha256-o1/ryslOJGmLZdYjypNxJbmJU3qYhtwvYWydA1rdQCU=")
    (omarchyPatch "1082-thunderbolt-retry-the-NVIDIA-N1x-DP-IN-adapters-after-a-DPRX-failure.patch" "sha256-XCSSPtnk0WEW6AZ8u9CwB0ti7rEgqGFiBSoWWSfBFzI=")
    (omarchyPatch "1083-usb-typec-ucsi-retry-init-when-the-PPM-answers-early-commands-incorrectly.patch" "sha256-RNNNhIUkKUl+FG1fjxm1dqXDbIuanz5/RXkvUf17Tm8=")
    (omarchyPatch "1084-usb-typec-ucsi-allow-retries-of-ucsi_resume_work.patch" "sha256-Y8N0Gig9zXYt5byXW46XqiNjKN5o6P1mI79tf9Elw6I=")
    (omarchyPatch "1085-thunderbolt-keep-the-tunnels-of-routers-kept-awake-in-system-sleep.patch" "sha256-Hee1I8p/6g3NSku9W3r9KCSICtdHSODqg7eoP2x0pF0=")
    (omarchyPatch "1086-thunderbolt-space-out-the-NVIDIA-N1x-DP-tunnel-teardowns.patch" "sha256-gRfJBg3yb8k/dcd/uK3ugGl7OW/UheQEYSdnVsIF5Uw=")
    (omarchyPatch "1087-PCI-ACPI-Mark-USB4-tunneled-devices-removable-on-every-ACPI-platform.patch" "sha256-urGouljiQH/C/UI6ZMS6ldMPaj+oh68yRxGFUF3ljg4=")
    (omarchyPatch "1088-iommu-Give-external-facing-ports-the-domain-of-untrusted-devices.patch" "sha256-dO2IY4kpA0Uv5RF7dnLY/jL87zBUOGtHKkNdSw7vGwA=")
    (omarchyPatch "1089-thunderbolt-platform-report-IOMMU-DMA-protection-for-the-NVIDIA-N1x.patch" "sha256-Pou/JXhwuPbTdumEoi7IGaHB5n3ke2HQujXtKLA55RY=")
    (omarchyPatch "1105-thunderbolt-platform-keep-the-N1x-tunnel-Root-Ports-awake-for-PCIe-tunnels.patch" "sha256-72/sB07OzT0qBrWasfhjUWI2v6z6v4GbZ3yisM05PEc=")
  ]
  # Suspend-to-idle: reach the N1x's deepest sleep state (DRIPS) and keep the
  # clocks right across it, let the NVMe link and drive power down (1119 names
  # this laptop: 11-14 W asleep without it, under 2 W with it), sleep/resume
  # hardening for power_wrap clients, and HDMI/DP audio after resume.
  ++ map (p: p // { name = "sleep-" + p.name; }) [
    (omarchyPatch "1021-ACPI-processor_idle-let-LPI-states-freeze-the-tick-in-suspend-to-idle.patch" "sha256-rE1PX25VLXt4NpSwudikqca6fxhY0D9FJhm+yYf/NZo=")
    (omarchyPatch "1023-ACPI-processor_idle-let-suspend-to-idle-reach-the-NVIDIA-N1x-DRIPS-state.patch" "sha256-l4ejElXVsx+j+K55uYJaZglEtDuDWISE1Q1+ua2h+so=")
    (omarchyPatch "1024-PCI-quirks-let-the-NVIDIA-N1x-NVMe-link-reach-L1.2-so-the-SoC-can-sleep.patch" "sha256-/IpXmL5X0LBRRgH66KWSo/nbDkTuBO63MBQtbB8larc=")
    (omarchyPatch "1031-ALSA-hda-acpi-add-runtime-PM-suspend-resume-to-the-ACPI-controller.patch" "sha256-RfauDqU+TttAphpJEAQTvY5mqBT7lejRF1k412oStPw=")
    (omarchyPatch "1090-sspm_ci-distinguish-not-submitted-from-completion-unknown.patch" "sha256-i9c4JZHRNvNf7lFf1jR2f/qLLsG7KOlF/dAfrAzBRpw=")
    (omarchyPatch "1091-PCI-harden-MediaTek-Power-Wrap-system-sleep.patch" "sha256-YvmW8Nihcjzlqixz4JiI7OmB5rRrTzeEICIRAGe3Ero=")
    (omarchyPatch "1095-i2c-mt65xx-enable-suspend-and-resume.patch" "sha256-wnw1WI0Kr+5OVyFIfa985YYk1b5Cu1OpSpYECEsdL4M=")
    (omarchyPatch "1119-nvme-pci-shut-the-drive-down-for-suspend-to-idle-on-the-Surface-Laptop-Ultra-and-ProArt-P16.patch" "sha256-GXRN8Nflc8jVplt2Arjbr4ZkgBAeqdxcY/LWAoHWKUw=")
    # NVIDIA's xHCI glue for the MT8901 controllers (NVDA8000/8001): D0/D3
    # through Power Wrap, IPPC sleep, the wake interrupt. Without it the
    # generic xhci-plat leaves the USB IPs awake when the SoC goes to sleep.
    # Windows does the same in nvxhcifilter.sys. 1092 is ported to 7.3.
    (patch "1092-xhci-mtk-v2-acpi-pm" ../pkgs/kernel-patches/xhci-mtk-v2-acpi-pm.patch)
    (omarchyPatch "1093-usb-xhci-add-XHCI_DELAY_BEFORE_CRS-quirk-for-MediaTek-v2.patch" "sha256-tDIv9do1DGKocGJ/nwAeCk0mdXuWpGNHhfOzArsRurg=")
    (omarchyPatch "1097-usb-xhci-plat-use-firmware-managed-USB-without-SSPM.patch" "sha256-w2U2n8+KX7PT18xQHuMX2rCT3tguY6G752zd7oBI6+8=")
    # Windows writes the "ISO" suspend mode to SPM SYSRAM at boot (nvpep.sys).
    (patch "power-wrap-iso-suspend-mode" ../pkgs/kernel-patches/power-wrap-iso-suspend-mode.patch)
  ]
  ++ [
    {
      name = "n1x-kernel-config";
      patch = null;
      structuredExtraConfig = with lib.kernel; {
        MTK_POWER_WRAP = yes;
        SOUNDWIRE_MTK = module;
        SND_SOC_MT8901 = module;
        SND_SOC_MT8901_LEGACY_SDW_MACH = module;
        SPI_MT65XX = module;
        USB4_PLATFORM_NHI = module;
        USB_XHCI_MTK_V2 = yes;
        # The TPM sits behind Arm FF-A (TPM2 table start method 15). tpm_crb
        # only rings the FF-A doorbell when it can reach tpm_crb_ffa; a
        # built-in tpm_crb with a modular tpm_crb_ffa times out on every
        # command. All three built in: the TPM is there early in boot, and
        # tpm_crb defers its probe until FF-A is up.
        ARM_FFA_TRANSPORT = yes;
        TCG_CRB = yes;
        TCG_ARM_CRB_FFA = yes;
      };
    }
  ];
}
