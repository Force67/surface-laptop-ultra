# ALSA UCM profiles from environment.etc."alsa/ucm2/...".
#
# nixos-on-arm installs the Surface Laptop Ultra profile under
# /etc/alsa/ucm2/conf.d, but alsa-lib only reads the UCM tree in its own
# store path, so the profile never loaded: no speaker or microphone in
# PipeWire, only HDMI. This builds one tree, alsa-ucm-conf plus every
# alsa/ucm2 file the configuration defines (speaker-amp.nix replaces the
# HiFi file), and points ALSA_CONFIG_UCM2 at it.
#
# WirePlumber also has to wait for n1x-sdw-settle, the SoundWire link reset
# ~12-18 s into boot. The login screen's WirePlumber probed the card during
# that reset, the UCM profile failed to open and the card was left with
# only "off" and "pro-audio" until WirePlumber restarted. The reset leaves a
# marker; WirePlumber waits for it, at most 20 s and only after a boot.
{ config, lib, pkgs, ... }:

let
  files = lib.filterAttrs (n: f: lib.hasPrefix "alsa/ucm2/" n && f.enable) config.environment.etc;
  ucm2 = pkgs.runCommand "alsa-ucm2-merged" { } (''
    mkdir -p $out
    cp -rs --no-preserve=mode ${pkgs.alsa-ucm-conf}/share/alsa/ucm2/. $out/
  '' + lib.concatStrings (lib.mapAttrsToList (n: f:
    let rel = lib.removePrefix "alsa/ucm2/" n; in ''
      mkdir -p "$(dirname "$out/${rel}")"
      ln -sfn ${f.source} "$out/${rel}"
    '') files));
  env.ALSA_CONFIG_UCM2 = "${ucm2}";
  settled = "/run/n1x-sdw-settled";
  waitSettled = pkgs.writeShellScript "wait-sdw-settled" ''
    for _ in $(${pkgs.coreutils}/bin/seq 40); do
      [ -e ${settled} ] && exit 0
      ${pkgs.coreutils}/bin/sleep 0.5
    done
  '';
in
{
  environment.sessionVariables = env;
  systemd.user.services.pipewire.environment = env;
  systemd.user.services.wireplumber.environment = env;

  systemd.services.n1x-sdw-settle.serviceConfig.ExecStopPost = "${pkgs.coreutils}/bin/touch ${settled}";
  systemd.user.services.wireplumber.serviceConfig.ExecStartPre = [ "${waitSettled}" ];
}
