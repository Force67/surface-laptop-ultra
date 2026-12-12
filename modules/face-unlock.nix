# Face unlock with the IR camera (Windows Hello's job), through Howdy.
#
# Howdy is weaker than Windows Hello: no liveness check beyond the IR image.
# So it is only an alternative to the password ("sufficient"), and only for
# sudo, the lock screen and polkit prompts. Login at SDDM still takes the
# password, which also unlocks KWallet. Over SSH Howdy steps aside.
#
# Enroll once, at the laptop:  sudo howdy add
{ lib, ... }:

{
  # howdy pulls in opencv4Full, which hardcodes Intel IPP (x86 only). Capture
  # and face detection only need the plain module, which has V4L2.
  nixpkgs.overlays = [
    (final: prev: {
      pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
        (pyfinal: pyprev: { opencv4Full = pyfinal.opencv4; })
      ];
    })
  ];

  services.howdy = {
    enable = true;
    control = "sufficient";
    settings = {
      core = {
        abort_if_ssh = true;
        abort_if_lid_closed = true;
        detection_notice = true;
      };
      video = {
        # surface-ultra-cam.1 is the IR camera (VD55G1, 592x600 grey, IR LED
        # on while streaming); .0 is the colour front camera.
        device_path = "/dev/v4l/by-path/platform-surface-ultra-cam.1-video-index0";
        # The IR image is lit only by the LED, so it reads darker than a
        # webcam frame; Howdy skips frames darker than this percentage.
        dark_threshold = 80;
        timeout = 4;
      };
    };
  };

  # services.howdy turns the PAM module on for every service; limit it.
  security.pam.howdy.enable = lib.mkForce false;
  security.pam.services = lib.genAttrs [ "sudo" "kde" "polkit-1" ] (_: {
    howdy.enable = true;
  });
}
