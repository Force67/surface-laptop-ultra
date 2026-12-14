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
  options.hardware.surface-laptop-ultra.powerProfiles.enable =
    lib.mkEnableOption "Windows' processor power management behind the power-profiles-daemon API (n1x-ppd)"
    // {
      default = true;
    };

  config = lib.mkIf cfg.enable {
    services.power-profiles-daemon.enable = lib.mkForce false;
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
  };
}
