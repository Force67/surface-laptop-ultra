# Live installer ISO: same kernel and hardware fixes as the installed system.
# Build with `nix build .#iso`. Tailscale is enabled but not logged in; run
# `tailscale up` on the stick (no auth key is baked into the image).
{ lib, pkgs, ... }:

{
  hardware.surface-laptop-ultra = {
    enableWakeTimer = false; # suspend workarounds are for the installed system
  };

  # The installer brings its own bootloader; the module's GRUB is for installs.
  boot.loader.grub.enable = lib.mkForce false;
  boot.supportedFilesystems.zfs = lib.mkForce false;

  # The all-hardware profile packs ~140 unrelated drivers into the initrd; keep
  # what finds the USB stick and NVMe (USB, xHCI, usb-storage, squashfs and the
  # MT8901 pinctrl/I2C are built into this kernel).
  hardware.enableAllHardware = lib.mkForce false;
  # No camera firmware on the stick; skip the camera modules.
  hardware.surface-laptop-ultra.enableCamera = false;
  boot.initrd.availableKernelModules = lib.mkForce [ "nvme" "uas" "isofs" "overlay" "sd_mod" "usbhid" "hid_generic" ];
  boot.initrd.allowMissingModules = true;

  services.tailscale = {
    authKeyFile = lib.mkForce null;
    extraUpFlags = lib.mkForce [ ];
  };

  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  environment.systemPackages = with pkgs; [
    git gptfdisk parted pciutils usbutils claude-code tmux vim curl jq
    i2c-tools evtest libinput nvme-cli iw btrfs-progs dosfstools efibootmgr
  ];
  isoImage.squashfsCompression = "zstd -Xcompression-level 6 -mem 2G";
}
