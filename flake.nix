{
  description = "NixOS support for the Microsoft Surface Laptop Ultra (NVIDIA N1X)";

  inputs = {
    nixos-on-arm.url = "github:ProjectInitiative/nixos-on-arm";
    # Same nixpkgs the nixos-on-arm Surface module is tested against (has linux_7_3).
    nixpkgs.follows = "nixos-on-arm/nixpkgs";
  };

  outputs =
    {
      self,
      nixpkgs,
      nixos-on-arm,
      ...
    }:
    let
      system = "aarch64-linux";
    in
    {
      nixosModules = {
        # The base: nixos-on-arm's surface-laptop-ultra module, enabled, plus the
        # fixes this machine needs (module signing, carveout ranges, GPU trim).
        surface-laptop-ultra = {
          imports = [
            nixos-on-arm.nixosModules.surface-laptop-ultra
            self.nixosModules.base
          ];
        };
        # Just this repo's fixes, without nixos-on-arm's module; for hosts that
        # list nixos-on-arm's module themselves.
        base = ./modules/surface-laptop-ultra.nix;
        camera = ./modules/camera.nix;
        windows-assets = ./modules/windows-assets.nix;
        n1x-kernel = ./modules/n1x-kernel.nix;
        thermald = ./modules/thermald.nix;
        power-profiles = ./modules/power-profiles.nix;
        gpu-memory = ./modules/gpu-memory.nix;
        charger = ./modules/charger.nix;
        alsa-ucm = ./modules/alsa-ucm.nix;
        speaker-amp = ./modules/speaker-amp.nix;
        touchpad = ./modules/touchpad.nix;
        # Gets this flake's nixos-on-arm input. Applied in place rather than with
        # lib.modules.importApply, whose wrapper module would move its
        # definitions in merged lists (see the host flake's module order).
        display =
          let
            module = import ./modules/display.nix { inherit nixos-on-arm; };
          in
          nixpkgs.lib.mirrorFunctionArgs module (
            args: module args // { _file = toString ./modules/display.nix; }
          );

        # Same as display: gets this flake's nixos-on-arm input.
        usb-c =
          let
            module = import ./modules/usb-c.nix { inherit nixos-on-arm; };
          in
          nixpkgs.lib.mirrorFunctionArgs module (
            args: module args // { _file = toString ./modules/usb-c.nix; }
          );

        # Same as display: gets this flake's nixos-on-arm input. Off by default.
        hibernate =
          let
            module = import ./modules/hibernate.nix { inherit nixos-on-arm; };
          in
          nixpkgs.lib.mirrorFunctionArgs module (
            args: module args // { _file = toString ./modules/hibernate.nix; }
          );

        # Optional: IR face unlock (Howdy) for sudo, lock screen and polkit.
        face-unlock = ./modules/face-unlock.nix;
        # For a live/installer image built with the base module.
        installer = ./modules/installer.nix;

        # Everything the laptop needs: the base and all hardware modules.
        default = {
          imports = with self.nixosModules; [
            surface-laptop-ultra
            camera
            windows-assets
            n1x-kernel
            thermald
            power-profiles
            gpu-memory
            charger
            alsa-ucm
            speaker-amp
            display
            touchpad
            usb-c
            hibernate
          ];
        };
      };

      formatter.${system} = nixpkgs.legacyPackages.${system}.nixfmt;
    };
}
