# GPU memory reservation: how much RAM the firmware sets aside for the GPU at
# boot (see pkgs/n1x-gpu-memory). The firmware default is half of RAM (62.5
# GiB with 128 GiB), which Linux never sees: the NVIDIA driver here allocates
# from system RAM and only puts display buffers in the reservation, so the
# rest sits unused. `n1x-gpu-memory` shows and sets it; this option keeps it
# set, also after Windows changes it. A change applies at the next boot, for
# Windows too (it reports the reservation as dedicated video memory).
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.hardware.surface-laptop-ultra.gpuMemory;
  n1x-gpu-memory = pkgs.writers.writePython3Bin "n1x-gpu-memory" {
    doCheck = false;
  } (builtins.readFile ../pkgs/n1x-gpu-memory/n1x-gpu-memory.py);
in
{
  options.hardware.surface-laptop-ultra.gpuMemory = lib.mkOption {
    type = lib.types.nullOr (lib.types.either lib.types.ints.positive (lib.types.enum [ "default" ]));
    default = null;
    example = 4096;
    description = ''
      RAM in MiB that the firmware reserves for the GPU, applied at the next
      boot: at least 4096, in steps of 512, capped by the firmware at a
      RAM-dependent maximum. "default" leaves it to the firmware (half of
      RAM), null leaves the setting alone.
    '';
  };

  config = lib.mkMerge [
    { environment.systemPackages = [ n1x-gpu-memory ]; }

    (lib.mkIf (cfg != null) {
      assertions = [
        {
          assertion = cfg == "default" || (cfg >= 4096 && lib.mod cfg 512 == 0);
          message = "hardware.surface-laptop-ultra.gpuMemory: at least 4096 MiB, in steps of 512 MiB";
        }
      ];

      systemd.services.n1x-gpu-memory = {
        description = "Request the GPU memory reservation for the next boot";
        wantedBy = [ "multi-user.target" ];
        unitConfig.ConditionPathExists = "/sys/firmware/efi/efivars/EXPOSED_DISP_FRM-4b086294-0740-4f71-a7b5-85a329c7ec5f";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${lib.getExe n1x-gpu-memory} set ${toString cfg} --quiet-if-same";
        };
      };
    })
  ];
}
