# Charger detection. The EC's power-source value reads 1 with and without the
# charger and no adapter event arrives, so the stock surface_charger kept ADP1
# online forever and KDE, UPower and n1x-thermald never saw battery power.
{ config, pkgs, ... }:

{
  boot.extraModulePackages = [
    (pkgs.callPackage ../pkgs/surface-charger { kernel = config.boot.kernelPackages.kernel; })
  ];
}
