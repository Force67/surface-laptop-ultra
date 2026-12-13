# Hardware support for the Surface Laptop Ultra on top of nixos-on-arm's
# `surface-laptop-ultra` module, plus the fixes this machine (UEFI 8.53.1,
# nixpkgs 0bb2eed) needs.
{
  config,
  lib,
  pkgs,
  ...
}:

{
  hardware.surface-laptop-ultra = {
    enable = true;
    # MT8901 pinctrl/I2C/xHCI patches: keyboard, touchpad and USB.
    enableMt8901Platform = true;
    # The module's default adds nvme.quirks=1344:5428:simple_suspend, which
    # oopses in quirks_param_set [nvme] on 7.3.8 and hangs boot at udev
    # coldplug. Keep it off until that's fixed upstream.
    nvmeSuspendQuirk = null;
  };

  # This laptop only uses nvidia-open: drop the big unused GPU drivers from the
  # kernel. Sub-options vanish with their parent driver, so force them off too.
  boot.kernelPatches = [
    {
      name = "slu-trim-unused-gpu";
      patch = null;
      structuredExtraConfig =
        with lib.kernel;
        lib.genAttrs [
          "DRM_AMDGPU"
          "DRM_RADEON"
          "DRM_NOUVEAU"
          "DRM_AMDGPU_CIK"
          "DRM_AMDGPU_SI"
          "DRM_AMDGPU_USERPTR"
          "DRM_AMD_ACP"
          "DRM_AMD_DC_FP"
          "DRM_AMD_DC_SI"
          "DRM_AMD_ISP"
          "DRM_AMD_SECURE_DISPLAY"
          "DRM_NOUVEAU_SVM"
          "HSA_AMD"
          "HSA_AMD_P2P"
        ] (_: lib.mkForce (option no));
    }
  ];

  # Out-of-tree module fixes, applied to every package in the module tree:
  # - Signing: this nixpkgs signs modules with kmodigest and expects
  #   <module>.ko.cer, but the SLU drivers run `make modules_install` without
  #   nixpkgs' cmd_sign override. `$` is doubled because make un-escapes
  #   variables read from MAKEFLAGS. (nvidia-open already signs correctly.)
  # - n1x-carveout-memmap: use ranges measured on this firmware, see
  #   pkgs/n1x-carveout-memmap/n1x_carveout_memmap.c.
  system.modulesTree =
    let
      kmodigest = lib.getExe pkgs.buildPackages.kmodigest;
      fix =
        p:
        if lib.hasPrefix "nvidia" (p.pname or p.name) then
          p
        else
          p.overrideAttrs (
            o:
            {
              env = (o.env or { }) // {
                MAKEFLAGS = "cmd_sign=${kmodigest}$$(space)$$@";
              };
            }
            // lib.optionalAttrs ((p.pname or "") == "n1x-carveout-memmap") {
              preBuild = (o.preBuild or "") + ''
                ln -sf ${../pkgs/n1x-carveout-memmap/n1x_carveout_memmap.c} n1x_carveout_memmap.c
              '';
            }
          );
    in
    lib.mkForce (
      [ (lib.getOutput "modules" config.boot.kernelPackages.kernel) ]
      ++ map fix config.boot.extraModulePackages
    );

  # Without n1x-kernel the firmware TPM (NTC0702) doesn't answer
  # (tpm_crb_acpi: -62, see n1x-kernel.nix); don't wait ~90 s for /dev/tpm0
  # at every boot. With it the TPM is up long before systemd asks.
  boot.kernelParams = [ "systemd.tpm2_wait=0" ];

  # The SBSA watchdog cannot be stopped once armed (docs/sleep.md): with a
  # systemd runtime watchdog, every suspend resets the SoC.
  warnings =
    lib.optional
      (
        !builtins.elem (config.systemd.settings.Manager.RuntimeWatchdogSec or null) [
          null
          "off"
          "0"
          0
        ]
      )
      "surface-laptop-ultra: systemd's RuntimeWatchdogSec arms the SBSA watchdog, which can't be stopped again on this SoC, so suspend will reset the laptop. See docs/sleep.md.";

  # Firmware that can't be redistributed (camera CCU, speaker amp DSP) is copied
  # from this machine's Windows install into /var/lib/firmware. The kernel
  # searches /lib/firmware/updates after the NixOS store path.
  systemd.tmpfiles.rules = [
    "d /var/lib/firmware 0755 root root -"
    "L+ /lib/firmware/updates - - - - /var/lib/firmware"
  ];

  nixpkgs.config.allowUnfree = true;
  hardware.enableRedistributableFirmware = true; # MT7925 Wi-Fi/BT
}
