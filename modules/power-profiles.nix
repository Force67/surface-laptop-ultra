# Power modes as on Windows: n1x-ppd (pkgs/n1x-ppd) applies the processor
# power management Windows uses on this machine (CPPC autonomous mode, energy
# performance preference and minimum clock per core class, X925 cores
# preferred for the user session's threads) and serves the
# power-profiles-daemon D-Bus API, so KDE's power mode switch, powerprofilesctl
# and n1x-thermald's Power Saver check drive it.
#
# It replaces power-profiles-daemon, which has no driver for this SoC: there
# it only offers Balanced and Power Saver, and neither changes anything.
#
# Measured against the kernel defaults (schedutil, EAS packing): a burst of
# CPU work after an idle gap runs in 33 instead of 52 ms (an X925 core
# instead of an A725 one ramping up from 338 MHz), and the idle SoC power
# drops from ~21 to ~11 W (autonomous mode).
#
# nixos-on-arm's n1x-epp-profile (a power-profiles-daemon -> EPP bridge)
# turns autonomous mode off on every core when it starts, three seconds after
# n1x-ppd, so it is switched off here. Measured on battery 2026-12-16 with
# light desktop load: 23.2 W with it, 15.4 W without.
#
# Idle states: the firmware's ACPI LPI table offers core power-down
# (LPI-1, "CoreIdle-OFF") and five deeper states that also power down the
# cluster (DSU) and platform. The firmware rejects those deeper states
# (`rejected` in sysfs: ~30 000 per second per core, 83 entries out of 50
# million): it seems to expect Windows' OS-initiated coordination, which
# Linux's ACPI idle driver doesn't do. A rejected entry returns at once and
# the idle loop picks the same state again, so idle cores spun instead of
# sleeping (5-20 % of idle time in an idle state). With those turned off,
# idle cores sleep 95-100 % of the time, battery draw 15.2 -> 13.0 W at the
# same load.
#
# Core power-down is suspected of hanging cores: since 2026-12-19 the box has
# frozen repeatedly with 8-16 cores that no longer answer an NMI, and a DGX
# Spark (GB10) with the same panic ran 10 days without a reset with it off
# (https://forums.developer.nvidia.com/t/386469). So `limitIdleStates` leaves
# only WFI. Being tested since 2026-12-24; the extra battery draw is not
# measured. To allow core power-down again, match *PlatIdle* below.
#
# PCIe link power: the firmware leaves ASPM off on the Wi-Fi link and the
# L1.1/L1.2 substates off on the NVMe link. `pcieLinkPowerSaving` sets the
# kernel's powersupersave policy, which enables both: 0.65 W less on
# battery (12.76 -> 12.10 W, three interleaved rounds). If the MT7925 ever
# drops off the bus with it, turn this off first.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.hardware.surface-laptop-ultra.powerProfiles;
  n1x-ppd = pkgs.writers.writePython3Bin "n1x-ppd" {
    libraries = [ pkgs.python3Packages.dbus-fast ];
    doCheck = false;
  } (builtins.readFile ../pkgs/n1x-ppd/n1x-ppd.py);
  # The bus names power-profiles-daemon uses; any user may switch (as with
  # power-profiles-daemon's polkit default for local sessions).
  busPolicy = pkgs.writeTextDir "share/dbus-1/system.d/n1x-ppd.conf" ''
    <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
     "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
    <busconfig>
      <policy user="root">
        <allow own="org.freedesktop.UPower.PowerProfiles"/>
        <allow own="net.hadess.PowerProfiles"/>
      </policy>
      <policy context="default">
        <allow send_destination="org.freedesktop.UPower.PowerProfiles"/>
        <allow send_destination="net.hadess.PowerProfiles"/>
      </policy>
    </busconfig>
  '';
  # Only the client, without power-profiles-daemon's unit and bus files.
  powerprofilesctl = pkgs.runCommand "powerprofilesctl" { } ''
    install -Dm755 -t $out/bin ${pkgs.power-profiles-daemon}/bin/powerprofilesctl
  '';
in
{
  options.hardware.surface-laptop-ultra.powerProfiles = {
    enable =
      lib.mkEnableOption "Windows' processor power management behind the power-profiles-daemon API (n1x-ppd)"
      // {
        default = true;
      };
    limitIdleStates =
      lib.mkEnableOption "only the WFI CPU idle state, no core power-down"
      // {
        default = true;
      };
    pcieLinkPowerSaving =
      lib.mkEnableOption "PCIe ASPM with L1 substates on every link (powersupersave)"
      // {
        default = true;
      };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.pcieLinkPowerSaving {
      boot.kernelParams = [ "pcie_aspm.policy=powersupersave" ];
    })
    (lib.mkIf cfg.limitIdleStates {
      # Core power-down is "CoreIdle-OFF", the states past it
      # "CoreIdle-OFF+PlatIdle-...".
      systemd.services.n1x-idle-states = {
        description = "CPU idle: WFI only";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          for s in /sys/devices/system/cpu/cpu*/cpuidle/state*; do
            case "$(cat "$s/desc")" in
              CoreIdle-OFF*) echo 1 > "$s/disable" ;;
            esac
          done
        '';
      };
    })
    (lib.mkIf cfg.enable {
      services.power-profiles-daemon.enable = lib.mkForce false;
      # Turns autonomous mode off again (see above).
      systemd.services.n1x-epp-profile.enable = lib.mkForce false;
      services.dbus.packages = [ busPolicy ];
      environment.systemPackages = [ powerprofilesctl ];

      systemd.services.n1x-ppd = {
        description = "Surface Laptop Ultra (N1X) power modes, Windows' processor power management";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "dbus";
          BusName = "org.freedesktop.UPower.PowerProfiles";
          ExecStart = lib.getExe n1x-ppd;
          StateDirectory = "n1x-ppd";
          Restart = "on-failure";
        };
      };
    })
  ];
}
