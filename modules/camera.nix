# Front (OV02C10) and IR (VD55G1) cameras through ikegam/surface-ultra-camera:
# kernel modules built here (patched, see below), libcamera simple pipeline with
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

  # Same build as nixos-on-arm's package, plus a fix: at stream stop camsv kept
  # writing the frame in flight into vb2 buffers that were already handed back
  # and freed (identity SMMU, nothing catches it). IR frames ended up in slab
  # memory and the next face-unlock stream start oopsed in kfree (2026-12-17).
  kernel = config.boot.kernelPackages.kernel;
  arch = if kernel.stdenv.hostPlatform.isAarch64 then "arm64" else "x86_64";
  modules = pkgs.stdenv.mkDerivation {
    pname = "surface-ultra-camera";
    version = "unstable-2026-11-10-slu1";
    inherit src;
    sourceRoot = "${src.name}/kernel";
    patches = [ ../pkgs/surface-ultra-camera/camsv-stop-drain.patch ];
    nativeBuildInputs = kernel.moduleBuildDependencies;
    buildPhase = ''
      runHook preBuild
      make -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build M=$PWD ARCH=${arch} modules
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      make -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build M=$PWD ARCH=${arch} \
        INSTALL_MOD_PATH=$out modules_install
      runHook postInstall
    '';
  };

in
{
  # nixos-on-arm's switch would add its unpatched modules; it only does that and
  # installs libcamera + alsa-ucm-conf, which are added here instead.
  hardware.surface-laptop-ultra.enableCamera = false;
  boot.extraModulePackages = [ modules ];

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

  environment.systemPackages = [
    pkgs.libcamera
    pkgs.alsa-ucm-conf
    pkgs.v4l-utils
  ];
}
