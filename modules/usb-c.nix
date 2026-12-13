# USB-C ports in /sys/class/typec: data and power role, partner, PD contracts
# (power_supply ucsi-source-psy-*) and alternate modes.
#
# The PD controllers sit behind the EC, which exposes a UCSI 1.2 interface as a
# HID device on the Surface Aggregator (SAM HID instance 7). Windows drives it
# with SurfaceUcmUcsiHidClient.sys; surface_ucsi does the same over surface_hid.
# The SSAM client hub from nixos-on-arm doesn't register that HID device, so
# this module swaps in a copy that does.
# nixos-on-arm: this flake's input, passed in by flake.nix.
{ nixos-on-arm }:
{ config, pkgs, ... }:

let
  slu = config.hardware.surface-laptop-ultra;
  kernel = config.boot.kernelPackages.kernel;

  ssamHelper =
    (pkgs.callPackage "${nixos-on-arm}/packages/surface-ultra" {
      inherit kernel;
      inherit (slu) cameraFirmware ssamUartViaAggregator enableMt8901Platform;
    }).surface-ultra-ssam-helper.overrideAttrs
      (old: {
        pname = "surface-ultra-ssam-helper-ucsi";
        patches = (old.patches or [ ]) ++ [ ../pkgs/surface-ucsi/ssam-ucsi-node.patch ];
      });
in
{
  hardware.surface-laptop-ultra.useSsamHelperModules = false;

  boot.extraModulePackages = [
    ssamHelper
    (pkgs.callPackage ../pkgs/surface-ucsi { inherit kernel; })
  ];
}
