# Built-in display: colour profile and variable refresh rate.
#
# The panel (LG Display LP150UD1, eDP-1) is a 3270x2180 120 Hz mini-LED panel
# with a wide gamut and Adaptive Sync from 24 to 120 Hz. KWin colour-manages it from an ICC
# profile; the Surface profiles come from the Windows install
# (`slu-windows-assets` copies them to /var/lib/color/icc, see
# windows-assets.nix), they are Microsoft's and stay on the machine.
#
# Which profile fits: Enhanced, Vivid and Developer describe the panel's
# native gamut, which KWin then maps sRGB content into (correct colours,
# like Windows). SurfacesRGB.icm describes the panel after Windows clamps it
# to sRGB in hardware (an MHC2 matrix Linux can't load); used here it would
# make KWin skip the mapping and oversaturate everything, so it isn't offered.
#
# HDR: the panel does HDR10 (BT.2020/PQ, 1000 nits full screen, 2000 nits
# peak), but declares it only in its DisplayID block, which KWin doesn't
# read, so KWin offers no HDR switch for it. `hdr = true` tells KWin to
# assume HDR support (KWIN_FORCE_ASSUME_HDR_SUPPORT, all outputs); HDR is
# then switched on per screen in Display Settings.
#
# It doesn't work yet (tested 2026-12-12): with HDR on, nvidia-drm sends the
# HDR infoframe and BT2020 colorimetry and switches the panel's backlight to
# the PWM pin (DPCD 0x721 = 0x04), and the panel stays black. Putting it
# back into luminance control (0x721 = 0x84, 300 nits) leaves it black too,
# so the panel doesn't take this HDR signal; Windows likely sets it up in a
# way the Linux driver doesn't. So `hdr` is off by default.
# pkgs/n1x-edp-backlight/hdr.patch keeps the brightness daemon out of the
# way while the connector is in BT2020 (and doesn't take KWin's switch to
# full backlight as the user's brightness), so trying HDR is safe: KDE
# reverts it after 15 s without "Keep".
#
# `slu-color` switches profile and VRR in the running session. At login,
# `slu-display-defaults` applies the defaults below once; changes made later
# in System Settings or with slu-color stay until these defaults change.
# nixos-on-arm: this flake's input, passed in by flake.nix (lib.modules.importApply).
{ nixos-on-arm }:
{ config, lib, pkgs, ... }:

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
  iccDir = "/var/lib/color/icc";
  profiles = {
    enhanced = "SurfaceEnhanced.icm";
    vivid = "SurfaceVivid.icm";
    developer = "SurfaceDeveloper.icm";
  };

  slu-color = pkgs.writeShellApplication {
    name = "slu-color";
    runtimeInputs = with pkgs; [ kdePackages.libkscreen jq coreutils ];
    text = ''
      out=eDP-1
      usage() {
        cat <<EOF
      usage: slu-color [status]
             slu-color enhanced|vivid|developer   Surface ICC profile from Windows
             slu-color edid                       the panel's own EDID primaries
             slu-color off                        no colour management (oversaturated)
             slu-color vrr always|automatic|never
      EOF
      }
      status() {
        kscreen-doctor -j | jq -r --arg o "$out" '.outputs[] | select(.name == $o) |
          "\(.name): profile \(if .iccProfilePath == "" then "-" else .iccProfilePath end), " +
          "VRR \(["never", "always", "automatic"][.vrrPolicy] // .vrrPolicy)"'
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
        vrr)
          case "''${2:-}" in
            always|automatic|never) kscreen-doctor "output.$out.vrrpolicy.$2"; status ;;
            *) usage; exit 1 ;;
          esac ;;
        *) usage; exit 1 ;;
      esac
    '';
  };

  defaults = pkgs.writeShellApplication {
    name = "slu-display-defaults";
    runtimeInputs = with pkgs; [ coreutils ];
    text = ''
      want="${cfg.colorProfile} ${cfg.vrr}"
      stamp="''${XDG_STATE_HOME:-$HOME/.local/state}/slu-display/applied"
      [ "$(cat "$stamp" 2>/dev/null)" = "$want" ] && exit 0
      # Before the Windows assets are copied there is no profile: leave the
      # stamp unset, so the next login tries again.
      ${lib.getExe slu-color} ${cfg.colorProfile} || exit 0
      ${lib.getExe slu-color} vrr ${cfg.vrr}
      mkdir -p "$(dirname "$stamp")"
      echo "$want" > "$stamp"
    '';
  };
in
{
  options.hardware.surface-laptop-ultra.display = {
    colorProfile = lib.mkOption {
      type = lib.types.enum (lib.attrNames profiles ++ [ "edid" "off" ]);
      default = "enhanced";
      description = "Colour profile for the built-in panel, applied once per user at login.";
    };
    hdr = lib.mkEnableOption "the HDR switch for the built-in panel in KWin (needs a new login)";
    vrr = lib.mkOption {
      type = lib.types.enum [ "always" "automatic" "never" ];
      default = "always";
      description = ''
        Variable refresh rate on the built-in panel. "always" lets the
        refresh rate fall to 24 Hz when nothing on screen changes (saves
        power); "automatic" only uses VRR for fullscreen games and video.
      '';
    };
  };

  config = {
    environment.systemPackages = [ slu-color ];
    environment.sessionVariables = lib.mkIf cfg.hdr { KWIN_FORCE_ASSUME_HDR_SUPPORT = "1"; };

    systemd.services.n1x-edp-backlight.serviceConfig.ExecStart = lib.mkIf (
      slu.enableTools && slu.useAutoBacklight
    ) (lib.mkForce "${backlight}/bin/n1x-edp-backlight");

    systemd.user.services.slu-display-defaults = {
      description = "Built-in display defaults (colour profile, VRR)";
      wantedBy = [ "plasma-workspace.target" ];
      after = [ "plasma-kwin_wayland.service" "plasma-kded6.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe defaults;
      };
    };
  };
}
