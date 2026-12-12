# Speaker amps (2x RT1320) with the DSP firmware and Surface tuning from this
# machine's Windows install, as Windows runs them: EQ, speaker protection,
# left/right voicing. From ikegam/surface-ultra-misc (speaker-amp/):
#
# - a patched rt1320-sdw (shadows the in-tree module) that starts the DSP the
#   way Realtek's Windows driver does and loads firmware + per-amp tuning
# - UCM: proper L/R routing, and amp gain raised from -9 dB to -1.5 dB only
#   while both DSPs run (their speaker protection makes that safe)
# - a udev-triggered power cycle when an amp's DSP is found stopped
#
# The firmware is Realtek's/Microsoft's and stays on the machine:
# `slu-windows-assets` (windows-assets.nix) writes it to
# /var/lib/firmware/realtek/rt1320.
{ config, lib, pkgs, ... }:

let
  misc = pkgs.fetchFromGitHub {
    owner = "ikegam";
    repo = "surface-ultra-misc";
    rev = "8941bf68365168104fe057d37e8c905e047d629f"; # same pin as nixos-on-arm
    hash = "sha256-O8xlCUJi/aBqONFsJ27Q67kLviFjWym/qK13l/rixrk=";
  };
  amp = "${misc}/speaker-amp";
  kernel = config.boot.kernelPackages.kernel;

  rt1320 = pkgs.stdenv.mkDerivation {
    pname = "rt1320-sdw-surface";
    version = "7.3-surface1";
    src = "${amp}/module";
    nativeBuildInputs = kernel.moduleBuildDependencies;
    makeFlags = [
      "-C" "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
      "M=$(PWD)" "ARCH=arm64"
    ];
    buildFlags = [ "modules" ];
    installFlags = [ "INSTALL_MOD_PATH=$(out)" "INSTALL_MOD_DIR=updates" ];
    installTargets = [ "modules_install" ];
  };

  withPath = name: deps: file: pkgs.runCommand name { } ''
    { echo '#!${pkgs.runtimeShell}'
      echo 'export PATH=${lib.makeBinPath deps}:$PATH'
      tail -n +2 ${file}
    } > $out
    chmod +x $out
  '';

  gain = withPath "speaker-amp-gain"
    (with pkgs; [ alsa-utils coreutils gnugrep util-linux ])
    "${amp}/speaker-amp-gain";

  recover = withPath "surface-ultra-amp-recover"
    (with pkgs; [ alsa-utils coreutils gnugrep findutils procps util-linux kmod libgpiod pipewire pulseaudio systemd ])
    "${amp}/surface-ultra-amp-sleep";

  # nixos-on-arm's UCM profile plus the gain hook, as speaker-amp's install.sh adds it.
  hifi = pkgs.runCommand "HiFi-surface-laptop-ultra.conf" { } ''
    sed "/cset \"name='rt1320-2 FU21 Playback Volume'/a\\\\t\\texec \"-${gain}\"" \
      ${pkgs.fetchurl {
        url = "https://gist.githubusercontent.com/teo-casares/8b64949638e1952602a7f435bb34d5b8/raw/HiFi-surface-laptop-ultra.conf";
        hash = "sha256-0+LJNB04soU+gDVOS+pIj6u5TwASaqODHtGSDC548ak=";
      }} > $out
    grep -q speaker-amp-gain $out
  '';

in
{
  boot.extraModulePackages = [ rt1320 ];
  # With silence detection on, one amp came back ~2.5 s after the other.
  boot.extraModprobeConfig = ''
    options snd_soc_rt1320_sdw silence_detect=0
  '';

  environment.etc."alsa/ucm2/conf.d/mt8901-soundwir/HiFi-surface-laptop-ultra.conf".source =
    lib.mkForce hifi;

  services.udev.extraRules = ''
    ACTION=="change", SUBSYSTEM=="soundwire", ENV{RT1320_DSP}=="lost", RUN+="${pkgs.systemd}/bin/systemd-run --no-block --collect --unit=surface-ultra-amp-recover ${recover} recover"
  '';

  # The amps' DSP corrects each speaker; what it leaves out is body. Windows
  # adds Dolby on top. speaker-tuning (same repo) derives a bass enhancer and a
  # -1 dBFS limiter from this machine's Dolby tuning, as a WirePlumber smart
  # filter: only the built-in speakers pass through it, headphones don't.
  #
  # Upstream dropped the converted graph's +4 dB into the limiter; here it is
  # back (limiter g_in), as speakers at full volume were too quiet next to
  # Windows. Peaks stay capped at -1 dBFS and the amp DSP protects the drivers.
  services.pipewire.configPackages = [
    (pkgs.runCommand "surface-ultra-speaker-filter" { } ''
      f=$out/share/pipewire/pipewire.conf.d/60-surface-ultra-speaker.conf
      install -Dm644 ${misc}/speaker-tuning/surface-ultra-speaker.conf $f
      substituteInPlace $f --replace-fail "g_in = 1" "g_in = 1.584893192"
    '')
  ];
  services.pipewire.extraLv2Packages = [ pkgs.calf pkgs.lsp-plugins ];

  # Windows' Voice Clarity: echo cancellation, noise suppression and gain
  # control for calls. Offered as an extra microphone, "Voice Clarity", so
  # apps that want the raw mic still get it.
  services.pipewire.extraConfig.pipewire."61-voice-clarity" = {
    "context.modules" = [{
      name = "libpipewire-module-echo-cancel";
      flags = [ "ifexists" "nofail" ];
      args = {
        "library.name" = "aec/libspa-aec-webrtc";
        "aec.args" = {
          "webrtc.noise_suppression" = true;
          "webrtc.gain_control" = true;
          "webrtc.extended_filter" = true;
        };
        "capture.props"."node.name" = "voice_clarity.capture";
        "source.props" = {
          "node.name" = "voice_clarity";
          "node.description" = "Voice Clarity (echo and noise cancelled)";
        };
        "sink.props" = {
          "node.name" = "voice_clarity.sink";
          "node.description" = "Voice Clarity reference";
          "node.passive" = true;
        };
        "playback.props"."node.name" = "voice_clarity.playback";
      };
    }];
  };

  environment.systemPackages = [ pkgs.alsa-utils ];
}
