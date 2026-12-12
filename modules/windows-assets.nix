# Files this machine's Windows install has and Linux needs, but that can't be
# redistributed (NVIDIA, Realtek, Microsoft). `slu-windows-assets` copies them
# out of the Windows partition, read-only, into /var/lib:
#
#   /var/lib/firmware/nvidia/n1x/nvCCU.img      camera CCU firmware
#   /var/lib/firmware/realtek/rt1320/*.dat      speaker amp DSP firmware + tuning
#   /var/lib/color/icc/Surface*.icm             display color profiles
#
# C: is BitLocker with protection suspended (clear key). cryptsetup and
# dislocker 0.7.4 can't read this volume's metadata; libbde can. The kernel
# finds /var/lib/firmware through /lib/firmware/updates.
{ pkgs, ... }:

let
  misc = pkgs.fetchFromGitHub {
    owner = "ikegam";
    repo = "surface-ultra-misc";
    rev = "8941bf68365168104fe057d37e8c905e047d629f";
    hash = "sha256-O8xlCUJi/aBqONFsJ27Q67kLviFjWym/qK13l/rixrk=";
  };

  assets = pkgs.writeShellApplication {
    name = "slu-windows-assets";
    runtimeInputs = with pkgs; [ libbde util-linux coreutils gnugrep gnused python3 ];
    text = ''
      part=''${1:-/dev/nvme0n1p3}
      tmp=$(mktemp -d)
      cleanup() {
        umount "$tmp/win" 2>/dev/null || true
        umount "$tmp/bde" 2>/dev/null || true
        rm -rf "$tmp"
      }
      trap cleanup EXIT
      mkdir "$tmp/bde" "$tmp/win" "$tmp/amp"
      bdemount "$part" "$tmp/bde"
      mount -t ntfs3 -o ro,loop "$tmp/bde/bde1" "$tmp/win"
      win=$tmp/win/Windows
      store=$win/System32/DriverStore/FileRepository

      # Camera: the newest nvccu driver package, by DriverVer date.
      best="" best_key=0
      for d in "$store"/nvccu.inf_arm64_*/; do
        [ -f "$d/nvCCU.img" ] || continue
        key=$(grep -ai '^DriverVer' "$d/nvCCU.inf" | head -1 |
          sed -nE 's#.*= *([0-9]{2})/([0-9]{2})/([0-9]{4}).*#\3\1\2#p')
        if [ "''${key:-0}" -gt "$best_key" ]; then best=$d best_key=$key; fi
      done
      if [ -n "$best" ]; then
        install -Dm644 "$best/nvCCU.img" /var/lib/firmware/nvidia/n1x/nvCCU.img
        echo "camera: nvCCU.img from $(basename "$best") ($best_key)"
      else
        echo "camera: no nvCCU.img found" >&2
      fi

      # Speaker amps: Realtek's RTKDAT_10EC.dat, decoded with the key in RtkSdcaXu.sys.
      if python3 -I ${misc}/speaker-amp/extract.py "$win" "$tmp/amp"; then
        install -d /var/lib/firmware/realtek/rt1320
        install -m644 "$tmp"/amp/rt1320_*.dat /var/lib/firmware/realtek/rt1320/
      else
        echo "speaker amps: extraction failed" >&2
      fi

      # Display color profiles.
      install -d /var/lib/color/icc
      install -m644 "$win"/System32/spool/drivers/color/Surface*.icm /var/lib/color/icc/
      echo "icc: $(cd /var/lib/color/icc && echo Surface*.icm)"
    '';
  };
in
{
  environment.systemPackages = [ assets ];
}
