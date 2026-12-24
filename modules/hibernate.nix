# Hibernation (S4) with the NVIDIA driver loaded. Experimental, off by default:
# hardware.surface-laptop-ultra.hibernate.enable. State, limits and how it
# works: docs/hibernation.md.
#
# Kernel, for the restore into an image after a power-off:
#  - smmu-v3, gic-v3-its, gic-v3-spi: the loader kernel leaves its own tables
#    in the SMMUs and the GIC. Program the image kernel's again.
#  - clean-image-to-poc: clean the image pages to DRAM for devices that don't
#    snoop the CPU caches. Based on patches 0021 and 0023 of
#    github.com/AL-255/slu-n1x-fw-drivers.
#  - flush-image: flush the disk cache before the power-off.
#  - xhci-freeze-without-d3: no Power Wrap D3 for the freeze; a D3 of the
#    shared USB3/USB4 PHY can't be undone by Linux.
#  - sof-dsp-reprobe, soundwire-sspm, pinctrl-drive-strength: sound setup that
#    otherwise happens once at boot: DSP power domains, SSPM votes, pin bias,
#    bus restart, and the 8 mA of nixos-on-arm's sdw_pad_drive.
# The approach of the first ones is from
# github.com/siliconpravda/nvidia-n1x-linux-hibernate.
{ nixos-on-arm }:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.hardware.surface-laptop-ultra.hibernate;

  sources = pkgs.callPackage "${nixos-on-arm}/packages/surface-ultra/surface-ultra-sources.nix" { };
  nvidia = pkgs.callPackage "${nixos-on-arm}/packages/surface-ultra/nvidia-n1x.nix" {
    inherit sources;
    kernel = config.boot.kernelPackages.kernel;
  };

  kernelPatch = name: {
    name = "hibernate-${name}";
    patch = ../pkgs/kernel-patches + "/hibernate-${name}.patch";
  };

  # Before: check that the image fits, leave the desktop's VT so that the
  # compositor sets the mode and repaints afterwards, and unload nvidia-uvm,
  # whose state doesn't survive. While a CUDA program runs it stays loaded, and
  # the driver refuses the hibernation. After: undo it, also after a failure.
  hook = pkgs.writeShellScript "n1x-gpu-hibernate" ''
    PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.kbd
        pkgs.kmod
      ]
    }
    D=/run/n1x-gpu-hibernate
    # nixos-on-arm's wake timer hook suspends again after a resume unless this
    # file exists.
    STAY=/run/n1x-wake-timer.stay-awake
    case "$1" in
    pre)
      # The driver saves close to 1 GB while the devices are being frozen.
      echo 2147483648 > /sys/power/reserved_size
      # The image is made of at most half of the memory and must fit into the swap.
      while read -r name kb _; do
        case $name in
        MemTotal:) total=$kb ;;
        MemAvailable:) used=$((total - kb)) ;;
        SwapFree:) swap=$kb ;;
        esac
      done < /proc/meminfo
      limit=$((total / 2 - 3145728))
      [ $swap -lt $limit ] && limit=$swap
      if [ $used -gt $limit ]; then
        echo "Not hibernating: $((used >> 20)) GiB of memory in use, at most $((limit >> 20)) GiB fit"
        exit 1
      fi
      # Better no hibernation than one with the desktop on the screen.
      read -r vt < /sys/class/tty/tty0/active
      [ -s $D ] || echo "''${vt#tty}" > $D
      timeout 10 chvt 63 || exit 1
      sleep 1
      touch $STAY
      if [ -d /sys/module/nvidia_uvm ]; then
        modprobe -r nvidia_uvm && touch $D.uvm
      fi
      ;;
    post)
      rm -f $STAY
      if [ -e $D.uvm ]; then
        modprobe nvidia_uvm
        rm $D.uvm
      fi
      if [ -s $D ]; then
        timeout 10 chvt "$(cat $D)"
        rm $D
      fi
      ;;
    esac
    exit 0
  '';

  # Hibernation freezes n1x-thermald, and the image is then allocated and
  # written at full clocks: the laptop once overheated and reset there. Cap the
  # cores meanwhile. image_size=0 keeps the image and with it that phase small.
  thermalCap = pkgs.writeShellScript "n1x-hibernate-thermal-cap" ''
    PATH=${lib.makeBinPath [ pkgs.coreutils ]}
    D=/run/n1x-hibernate-thermal-cap
    case "$1/$2" in
    pre/hibernate)
      echo 0 > /sys/power/image_size
      mkdir -p $D
      for p in /sys/devices/system/cpu/cpufreq/policy*; do
        cat $p/scaling_max_freq > $D/''${p##*/}
        echo 1404000 > $p/scaling_max_freq
      done
      ;;
    post/*)
      for f in $D/policy*; do
        [ -e "$f" ] || continue
        cat $f > /sys/devices/system/cpu/cpufreq/''${f##*/}/scaling_max_freq
      done
      rm -rf $D
      ;;
    esac
    exit 0
  '';

  service = description: extra: {
    inherit description;
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = 60; # a hanging hook would block every later suspend
      ExecStart = "${hook} ${extra}";
    };
  };
in
{
  options.hardware.surface-laptop-ultra.hibernate.enable = lib.mkEnableOption ''
    hibernation with the NVIDIA driver loaded (experimental, see
    docs/hibernation.md). Patches the kernel and the NVIDIA driver. The host
    provides the swap space and, for a swap file, boot.resumeDevice and
    resume_offset'';

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.swapDevices != [ ];
        message = "hardware.surface-laptop-ultra.hibernate needs swap space on disk (swapDevices)";
      }
    ];

    # mkAfter: they touch files that n1x-kernel's patches add or change.
    boot.kernelPatches = lib.mkAfter (
      [
        {
          # A device callback that hangs for 60 s panics, so that the log lands
          # in pstore, instead of a black screen without a trace.
          name = "hibernate-dpm-watchdog";
          patch = null;
          structuredExtraConfig = with lib.kernel; {
            DPM_WATCHDOG = yes;
            DPM_WATCHDOG_TIMEOUT = freeform "60";
            DPM_WATCHDOG_WARNING_TIMEOUT = freeform "20";
          };
        }
      ]
      ++ map kernelPatch [
        "smmu-v3"
        "gic-v3-its"
        "gic-v3-spi"
        "flush-image"
        "xhci-freeze-without-d3"
        "sof-dsp-reprobe"
        "clean-image-to-poc"
        "soundwire-sspm"
        "pinctrl-drive-strength"
      ]
    );

    hardware.nvidia.package = lib.mkForce (
      nvidia
      // {
        open = nvidia.open.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [ ../pkgs/nvidia/hibernate.patch ];
        });
      }
    );

    boot.kernelParams = [
      # nvidia.nv_gsp_cold_pm=0 in the boot menu turns it off: hibernation is
      # then refused.
      "nvidia.nv_gsp_cold_pm=1"
      "nvidia.nv_gsp_cold_preserve=1"
      # Reboot instead of leaving a hung GPU that heats up.
      "nvidia.nv_panic_on_restore_failure=1"
      "panic=10"
    ];

    # These write an image too, but without the hook.
    systemd.sleep.settings.Sleep = {
      AllowHybridSleep = false;
      AllowSuspendThenHibernate = false;
    };
    services.upower.criticalPowerAction = lib.mkDefault "PowerOff"; # was HybridSleep

    environment.etc."systemd/system-sleep/n1x-hibernate-thermal-cap".source = thermalCap;

    systemd.services.n1x-gpu-hibernate-pre = service "Prepare the GPU for hibernation" "pre" // {
      before = [ "systemd-hibernate.service" ];
      requiredBy = [ "systemd-hibernate.service" ];
    };
    systemd.services.n1x-gpu-hibernate-post =
      service "Return to the desktop after hibernation" "post"
      // {
        after = [ "systemd-hibernate.service" ];
        wantedBy = [ "systemd-hibernate.service" ];
      };
  };
}
