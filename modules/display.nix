# Built-in display: colour profile and variable refresh rate.
#
# The panel (LG Display LP150UD1, eDP-1) is a 3270x2180 120 Hz mini-LED panel
# with a wide gamut and Adaptive Sync from 24 to 120 Hz. KWin colour-manages it from an ICC
# profile; the Surface profiles come from the Windows install
# (`slu-windows-assets` copies them to /var/lib/color/icc, see
# windows-assets.nix), they are Microsoft's and stay on the machine.
#
# The profiles are Windows "advanced color" profiles: the panel's DCI-P3
# primaries and D65 white, an sRGB tone curve, and an MHC2 tag (Windows'
# hardware calibration: a 3x4 matrix, per-channel LUTs and the luminance
# range), which KWin applies the way Windows does. On this machine the MHC2
# matrices are identity; Enhanced and Developer carry a small tone-curve LUT,
# the others an identity one. Enhanced, Vivid and Developer describe the
# panel's native gamut, which KWin maps sRGB content into (correct colours,
# like Windows). SurfacesRGB.icm claims sRGB primaries for the panel; used
# here it would make KWin skip the mapping and oversaturate everything, so
# it isn't offered.
#
# HDR: the panel does HDR10 (BT.2020/PQ, 1000 nits full screen, 2000 nits
# peak), but declares it only in its DisplayID block, which KWin doesn't
# read, so KWin offers no HDR switch for it. `hdr = true` tells KWin to
# assume HDR support (KWIN_FORCE_ASSUME_HDR_SUPPORT, all outputs); HDR is
# then switched on per screen in Display Settings. In HDR, KWin uses
# SurfaceHDR.icm, Windows' HDR profile (`hdrColorProfile`): from it KWin
# takes 2000 nits peak (MHC2), 1000 nits average (lumi) and a 0.1 nit black,
# tone-maps to those and sends them as HDR metadata. KWin's own fallback
# without a profile is 800/600 nits, and the luminance overrides that
# corrected it were dropped from KWin's output config. With the profile, the
# brightness slider sets SDR white up to the 1000 nits average.
#
# The panel's TCON drives the mini-LED backlight from the HDR metadata: it sets
# the LED current from the peak luminance and the PWM from the content. KWin
# fills those luminance fields only from a CTA HDR block, which this panel
# lacks, so it sent 0 nits and the backlight stayed off (black screen).
# pkgs/kwin/hdr-metadata-fallback.patch makes KWin fall back to its tone-mapping
# luminance; the login defaults below set the panel's 2000/1000 nits there.
# The patched KWin is swapped into the system closure (replaceDependencies),
# so nothing that links KWin is rebuilt.
#
# The TCON also keeps some settings only in RAM, which Windows sends at
# start-up (`panelInit`, below); n1x-edp-backlight re-sends them after a panel
# reset in SDR. With HDR on, nvidia-drm puts the panel's backlight on the PWM
# pin (DPCD 0x721 = 0x04); pkgs/n1x-edp-backlight/hdr.patch keeps the
# brightness daemon out of the way while the connector is in BT2020 (and
# doesn't take KWin's switch to full backlight as the user's brightness).
# `hdr` is off by default; KDE reverts an HDR switch after 15 s without "Keep".
#
# The scanout buffer is 10 bits per colour (ARGB2101010). nvidia-drm has no
# "max bpc" property here, so the link depth (8 or 10, per the DisplayID) is
# the driver's choice.
#
# `slu-color` switches profile and VRR in the running session. At login,
# `slu-display-defaults` applies the defaults below once; changes made later
# in System Settings or with slu-color stay until these defaults change.
# nixos-on-arm: this flake's input, passed in by flake.nix (lib.modules.importApply).
{ nixos-on-arm }:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.hardware.surface-laptop-ultra.display;
  slu = config.hardware.surface-laptop-ultra;

  # nixos-on-arm's backlight daemon, plus HDR awareness.
  backlight =
    (pkgs.callPackage "${nixos-on-arm}/packages/surface-ultra" {
      kernel = config.boot.kernelPackages.kernel;
      inherit (slu) cameraFirmware ssamUartViaAggregator enableMt8901Platform;
    }).surface-ultra-backlight.overrideAttrs
      {
        pname = "surface-ultra-backlight-hdr";
        postBuild = ''
          chmod +w source/n1x-edp-backlight
          patch --batch source/n1x-edp-backlight < ${../pkgs/n1x-edp-backlight/hdr.patch}
          chmod -w source/n1x-edp-backlight
        '';
      };
  # KWin fills the HDR metadata's luminance fields only from a CTA HDR block, which
  # this panel lacks, so it sent 0 nits; the patch falls back to KWin's tone-mapping
  # luminance. Swapped into the system closure, so nothing that links KWin rebuilds.
  kwin = pkgs.kdePackages.kwin;
  kwinHdr = kwin.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../pkgs/kwin/hdr-metadata-fallback.patch ];
  });
  iccDir = "/var/lib/color/icc";
  profiles = {
    enhanced = "SurfaceEnhanced.icm";
    vivid = "SurfaceVivid.icm";
    developer = "SurfaceDeveloper.icm";
  };
  hdrProfile = "SurfaceHDR.icm";

  slu-color = pkgs.writeShellApplication {
    name = "slu-color";
    runtimeInputs = with pkgs; [
      kdePackages.libkscreen
      jq
      coreutils
      gnused
    ];
    text = ''
      out=eDP-1
      usage() {
        cat <<EOF
      usage: slu-color [status]
             slu-color enhanced|vivid|developer   Surface ICC profile from Windows
             slu-color edid                       the panel's own EDID primaries
             slu-color off                        no colour management (oversaturated)
             slu-color hdr surface|edid           HDR: Windows' HDR profile or EDID
             slu-color vrr always|automatic|never
      EOF
      }
      status() {
        kscreen-doctor -j | jq -r --arg o "$out" '.outputs[] | select(.name == $o) |
          "\(.name): profile \(if .iccProfilePath == "" then "-" else .iccProfilePath end), " +
          "HDR \(if .hdr then "on" else "off" end), " +
          "VRR \(["never", "always", "automatic"][.vrrPolicy] // .vrrPolicy)"'
        # The JSON has no HDR profile; the text output does.
        kscreen-doctor -o | sed 's/\x1b\[[0-9;]*m//g' |
          sed -n "/^Output: .* $out /,/^Output: /{s/^[[:space:]]*\(HDR color profile source\|HDR ICC profile\):/  \1:/p}"
      }
      case "''${1:-status}" in
        status) status ;;
        enhanced|vivid|developer)
          case "$1" in
            enhanced) f=${profiles.enhanced} ;;
            vivid) f=${profiles.vivid} ;;
            developer) f=${profiles.developer} ;;
          esac
          if [ ! -r "${iccDir}/$f" ]; then
            echo "${iccDir}/$f is missing: run 'sudo slu-windows-assets' first" >&2
            exit 1
          fi
          kscreen-doctor "output.$out.iccprofile.${iccDir}/$f" "output.$out.colorProfileSource.ICC"
          status ;;
        edid) kscreen-doctor "output.$out.colorProfileSource.EDID"; status ;;
        off) kscreen-doctor "output.$out.colorProfileSource.sRGB"; status ;;
        hdr)
          case "''${2:-}" in
            surface)
              if [ ! -r "${iccDir}/${hdrProfile}" ]; then
                echo "${iccDir}/${hdrProfile} is missing: run 'sudo slu-windows-assets' first" >&2
                exit 1
              fi
              kscreen-doctor "output.$out.hdrIccProfile.${iccDir}/${hdrProfile}" "output.$out.hdrColorProfileSource.ICC"
              status ;;
            edid) kscreen-doctor "output.$out.hdrColorProfileSource.EDID"; status ;;
            *) usage; exit 1 ;;
          esac ;;
        vrr)
          case "''${2:-}" in
            always|automatic|never) kscreen-doctor "output.$out.vrrpolicy.$2"; status ;;
            *) usage; exit 1 ;;
          esac ;;
        *) usage; exit 1 ;;
      esac
    '';
  };

  # The panel's TCON (Novatek, I2C targets 0x60/0x62 of ACPI MSHW0380) keeps
  # some of its settings only in RAM. Windows sends them at every start; Linux
  # never did. These are
  # Windows' start-up values for this machine (product 0x8E), all RAM-only:
  # no flash commands. See docs/panel-tcon.md.
  panelInit = pkgs.writeShellApplication {
    name = "slu-panel-init";
    runtimeInputs = with pkgs; [
      i2c-tools
      coreutils
    ];
    text = ''
      dev=/sys/bus/i2c/devices/i2c-MSHW0380:00
      [ -e "$dev" ] || { echo "no MSHW0380 panel controller" >&2; exit 0; }
      bus=$(basename "$(readlink -f "$dev/..")"); bus=''${bus#i2c-}
      ready() {
        for _ in $(seq 15); do
          [ "$(i2ctransfer -y "$bus" w2@0x60 0x00 0xf2 r1)" = 0x02 ] && return 0
          sleep 0.02
        done
        echo "TCON not ready" >&2; exit 1
      }
      send() { ready; i2ctransfer -y "$bus" "w$#@0x62" "$@"; }
      send 0xff 0xbf 0x01                     # LDC power profile
      send 0xff 0x5b 0x0f 0xff 0x00 0x01      # LDC min PWM duty SDR 0xfff, HDR 1
      send 0xff 0xd1 0x60 0x60                # LDC average ratio
      send 0xff 0x9e 0x00 0x00 0x03 0x20      # LDC RGB offset SDR 0, HDR 0x320
      send 0xff 0x9a 0x0f 0xff 0x0f 0xff      # TPF bypass threshold
      send 0xff 0xf7 0x05                     # dimming mode: hybrid (customer)
      send 0xff 0x9c 0x0f 0xff 0x08 0xcc      # PLC ratio, start-up value
      send 0xff 0xf4 0x01 0x01                # demura on
      send 0xff 0xfa 0x00 0x01                # PLC on (SDR)
      send 0xff 0xfa 0x01 0x01                # PLC on (HDR)
      send 0xff 0xb6 0x01 0x02                # SPF LUT index SDR 1, HDR 2
      send 0xff 0xb7 0x02 0x02                # TPF LUT index
      send 0xff 0x9c 0x0d 0x99 0x07 0x33      # PLC ratio, desktop level
      send 0xff 0x9e 0x00 0x00 0x03 0x20      # LDC RGB offset
      ready
      echo "panel controller initialised (bus $bus)"
    '';
  };

  defaults = pkgs.writeShellApplication {
    name = "slu-display-defaults";
    runtimeInputs = with pkgs; [ coreutils ];
    text = ''
      want="${cfg.colorProfile} ${cfg.vrr}${lib.optionalString cfg.hdr " hdr ${cfg.hdrColorProfile}"}"
      stamp="''${XDG_STATE_HOME:-$HOME/.local/state}/slu-display/applied"
      [ "$(cat "$stamp" 2>/dev/null)" = "$want" ] && exit 0
      # Before the Windows assets are copied there is no profile: leave the
      # stamp unset, so the next login tries again.
      ${lib.getExe slu-color} ${cfg.colorProfile} || exit 0
      ${lib.getExe slu-color} vrr ${cfg.vrr}
      ${lib.optionalString cfg.hdr ''
        ${lib.getExe slu-color} hdr ${cfg.hdrColorProfile} || exit 0
        # For HDR without the profile (EDID source): the panel's DisplayID values
        # (KWin can't read them). The TCON sets its LED current from the HDR
        # metadata's peak; 600 nits for SDR content matched SDR brightness by eye
        # (KWin's default of 200 is far too dim on this panel).
        ${pkgs.kdePackages.libkscreen}/bin/kscreen-doctor \
          output.eDP-1.maxBrightnessOverride.2000 \
          output.eDP-1.maxAverageBrightnessOverride.1000 \
          output.eDP-1.sdr-brightness.600
      ''}
      mkdir -p "$(dirname "$stamp")"
      echo "$want" > "$stamp"
    '';
  };
in
{
  options.hardware.surface-laptop-ultra.display = {
    colorProfile = lib.mkOption {
      type = lib.types.enum (
        lib.attrNames profiles
        ++ [
          "edid"
          "off"
        ]
      );
      default = "enhanced";
      description = ''
        SDR colour profile for the built-in panel, applied once per user at
        login. Enhanced is Windows' default. KWin keeps a separate profile for
        HDR (`hdrColorProfile`).
      '';
    };
    hdr = lib.mkEnableOption "the HDR switch for the built-in panel in KWin (needs a new login)";
    hdrColorProfile = lib.mkOption {
      type = lib.types.enum [
        "surface"
        "edid"
      ];
      default = "surface";
      description = ''
        Colour profile KWin uses while HDR is on, applied once per user at
        login. "surface" is Windows' SurfaceHDR.icm (2000 nits peak, 1000
        average); "edid" is the panel's EDID primaries with the luminance
        overrides.
      '';
    };
    panelInit = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Send the panel controller (TCON) the RAM-only settings Windows sends at
        start-up, at boot and whenever the panel was reset. HDR needs them.
      '';
    };
    vrr = lib.mkOption {
      type = lib.types.enum [
        "always"
        "automatic"
        "never"
      ];
      default = "always";
      description = ''
        Variable refresh rate on the built-in panel. "always" lets the
        refresh rate fall to 24 Hz when nothing on screen changes (saves
        power); "automatic" only uses VRR for fullscreen games and video.
      '';
    };
  };

  config = {
    environment.systemPackages = [ slu-color ] ++ lib.optional cfg.panelInit panelInit;
    environment.sessionVariables = lib.mkIf cfg.hdr { KWIN_FORCE_ASSUME_HDR_SUPPORT = "1"; };
    system.replaceDependencies.replacements = lib.mkIf cfg.hdr [
      {
        oldDependency = kwin;
        newDependency = kwinHdr;
      }
    ];

    systemd.services.n1x-edp-backlight.serviceConfig.ExecStart = lib.mkIf (
      slu.enableTools && slu.useAutoBacklight
    ) (lib.mkForce "${backlight}/bin/n1x-edp-backlight");

    boot.kernelModules = lib.mkIf cfg.panelInit [ "i2c-dev" ];
    # Started at boot and by n1x-edp-backlight after each panel reset.
    systemd.services.slu-panel-init = lib.mkIf cfg.panelInit {
      description = "Surface panel controller: Windows' start-up settings (RAM only)";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-modules-load.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe panelInit;
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    systemd.user.services.slu-display-defaults = {
      description = "Built-in display defaults (colour profile, VRR)";
      wantedBy = [ "plasma-workspace.target" ];
      after = [
        "plasma-kwin_wayland.service"
        "plasma-kded6.service"
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe defaults;
      };
    };
  };
}
