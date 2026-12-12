# Front (OV02C10) and IR (VD55G1) cameras through ikegam/surface-ultra-camera:
# kernel modules from the nixos-on-arm module, libcamera simple pipeline with
# the software ISP on the CPU, exposed to apps by PipeWire.
#
# The CCU firmware (nvCCU.img) belongs to NVIDIA and is not in this repo or the
# Nix store: `slu-windows-assets` (windows-assets.nix) copies it from this
# machine's Windows install to /var/lib/firmware.
{ config, lib, pkgs, ... }:

let
  src = pkgs.fetchFromGitHub {
    owner = "ikegam";
    repo = "surface-ultra-camera";
    rev = "ab9c7511f759e23de4c2107ea39c92f60251d85e"; # same pin as nixos-on-arm
    hash = "sha256-dbwTsiYhjVOZGxkta+FwO7P69JgkSoQBuRT6hLlfjQs=";
  };
  fwDir = "/var/lib/firmware/nvidia/n1x";

in
{
  hardware.surface-laptop-ultra.enableCamera = true;

  boot.extraModprobeConfig = ''
    options surface_ccu_boot go=1
    blacklist ov02c10
    options surface_ultra_cam mdev_name=mtk-seninf
  '';
  boot.kernelModules = [ "surface_ultra_cam" ];

  # The driver DMAs through its own platform device and expects the camera
  # blocks (ACPI NVDA28xx) to sit behind an identity SMMU, as on kernels that
  # default to IOMMU passthrough. nixpkgs defaults to translated DMA, so
  # camsv's writes went nowhere (all-zero frames). These devices have no Linux
  # driver, so their groups can switch to identity at runtime.
  systemd.services.slu-camera-iommu = {
    description = "Identity IOMMU domains for the camera blocks";
    wantedBy = [ "multi-user.target" ];
    before = [ "systemd-modules-load.service" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      for dev in /sys/bus/acpi/devices/NVDA28*; do
        [ -e "$dev/physical_node/iommu_group" ] || continue
        group=$(readlink -f "$dev/physical_node/iommu_group")
        if [ "$(cat "$group/type")" != identity ]; then
          echo identity > "$group/type" && echo "$(basename "$dev"): identity"
        fi
      done
    '';
  };

  systemd.tmpfiles.rules = [ "d ${fwDir} 0755 root root -" ];

  # libcamera only reads configuration.yaml from $XDG_CONFIG_HOME/libcamera or
  # its own store path, so link it into every user's config directory.
  environment.etc."libcamera/configuration.yaml".source = "${src}/libcamera/configuration.yaml";
  environment.etc."libcamera/ipa/simple/ov02c10.yaml".source = "${src}/libcamera/ipa/simple/ov02c10.yaml";
  systemd.user.tmpfiles.rules = [
    "L+ %h/.config/libcamera/configuration.yaml - - - - /etc/libcamera/configuration.yaml"
  ];

  # The GPU software ISP fails on NVIDIA's EGL; the CPU one does 1080p30.
  environment.sessionVariables = {
    LIBCAMERA_SOFTISP_MODE = "cpu";
    LIBCAMERA_IPA_CONFIG_PATH = "/etc/libcamera/ipa";
  };
  systemd.user.services =
    lib.genAttrs [ "pipewire" "wireplumber" ] (_: {
      environment = {
        LIBCAMERA_SOFTISP_MODE = "cpu";
        LIBCAMERA_IPA_CONFIG_PATH = "/etc/libcamera/ipa";
      };
    });

  services.pipewire.wireplumber.configPackages = [
    (pkgs.runCommand "surface-ultra-camera-wireplumber" { } ''
      install -Dm644 ${src}/wireplumber/50-surface-ultra-camera.conf \
        $out/share/wireplumber/wireplumber.conf.d/50-surface-ultra-camera.conf
    '')
  ];

  environment.systemPackages = [ pkgs.libcamera pkgs.v4l-utils ];
}
