# Haptic click strength of the touchpad, Windows' "haptic feedback intensity"
# slider. Unset, the touchpad keeps its firmware default, which is also what
# Windows uses until the slider is moved. `slu-touchpad-haptics <0-100>` sets
# it by hand.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.hardware.surface-laptop-ultra.touchpad;
  tool = pkgs.callPackage ../pkgs/touchpad-haptics { };
  apply = "${lib.getExe tool} ${toString cfg.hapticIntensity}";
in
{
  options.hardware.surface-laptop-ultra.touchpad.hapticIntensity = lib.mkOption {
    type = lib.types.nullOr (lib.types.ints.between 0 100);
    default = null;
    example = 70;
    description = "Click strength (0-100). null keeps the firmware default.";
  };

  config = lib.mkMerge [
    { environment.systemPackages = [ tool ]; }
    (lib.mkIf (cfg.hapticIntensity != null) {
      services.udev.extraRules = ''
        SUBSYSTEM=="hidraw", KERNELS=="0018:04F3:3358.*", ACTION=="add", RUN+="${apply}"
      '';
      powerManagement.resumeCommands = "${apply} || true";
    })
  ];
}
