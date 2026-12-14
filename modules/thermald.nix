# n1x-thermald, nixos-on-arm's SoC power / skin temperature controller, with
# two additions (pkgs/n1x-thermald/boost-and-power-mode.patch):
#
# GPU boost, NVIDIA's Dynamic Boost for the N1X. CPU and GPU share one SoC
# power limit (~80 W, firmware). Under a combined load the firmware's split
# favours the CPU and the GPU drops from ~2330 to ~1870 MHz. nvidia-powerd
# can't help: the N1X's GSP refuses GPU power limits. So the daemon moves the
# power from the CPU side: while the GPU is busy, below 93 % of its allowed
# clock and the SoC is at its limit, it lowers the CPU frequency cap in steps
# (to 60 % at most) and gives it back when there is headroom again or the GPU
# goes idle. Measured: GPU 1870 -> 2255 MHz, about +10 % frames.
# `boost = off` in /etc/n1x-thermald.conf disables it.
#
# Profile. Without `profile =` in the config (or with `profile = auto`):
# on AC "performance" (80 W), on battery "standard" (Windows' 42.5 W, skin
# 45 C), and "standard" whenever the desktop power mode is Power Saver
# (n1x-ppd, modules/power-profiles.nix). Balanced and Performance both get the
# AC/battery choice: the power mode changes the CPU tuning, not the budget.
#
# Also gives the service nvidia-smi: without it on PATH, n1x-thermald could
# never cap the GPU clock (also not in its HOT emergency state).
{ config, lib, pkgs, ... }:

let
  misc = pkgs.fetchFromGitHub {
    owner = "ikegam";
    repo = "surface-ultra-misc";
    rev = "8941bf68365168104fe057d37e8c905e047d629f"; # same pin as nixos-on-arm
    hash = "sha256-O8xlCUJi/aBqONFsJ27Q67kLviFjWym/qK13l/rixrk=";
  };
  thermald = pkgs.runCommand "n1x-thermald-boost" {
    nativeBuildInputs = [ pkgs.python3 ];
    meta.mainProgram = "n1x-thermald";
  } ''
    mkdir -p src $out/bin
    cp ${misc}/thermal/n1x-thermald src/n1x-thermald
    chmod u+w src/n1x-thermald
    patch -d src -p1 < ${../pkgs/n1x-thermald/boost-and-power-mode.patch}
    install -Dm755 src/n1x-thermald $out/bin/n1x-thermald
    patchShebangs $out/bin/n1x-thermald
    python3 -m py_compile $out/bin/n1x-thermald
    rm -rf $out/bin/__pycache__
  '';
in
{
  systemd.services.n1x-thermald = lib.mkIf config.hardware.surface-laptop-ultra.enableThermald {
    path = [ config.hardware.nvidia.package.bin ];
    serviceConfig.ExecStart = lib.mkForce (lib.getExe thermald);
  };
  environment.systemPackages = [ (lib.hiPrio thermald) ];
}
