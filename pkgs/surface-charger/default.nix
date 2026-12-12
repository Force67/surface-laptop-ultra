# surface_charger (ADP1) with the AC state taken from the battery, polled. See
# poll-battery-state.patch. Installed to updates/, which depmod prefers over
# the in-tree module.
{ stdenv, kernel }:

stdenv.mkDerivation {
  pname = "surface-charger-n1x";
  version = kernel.modDirVersion;
  inherit (kernel) src;
  nativeBuildInputs = kernel.moduleBuildDependencies;

  unpackPhase = ''
    tar -xf $src --strip-components=4 --wildcards '*/drivers/power/supply/surface_charger.c'
    mkdir -p drivers/power/supply && mv surface_charger.c drivers/power/supply/
  '';
  patches = [ ./poll-battery-state.patch ];
  postPatch = ''
    mv drivers/power/supply/surface_charger.c .
    echo 'obj-m := surface_charger.o' > Kbuild
  '';

  makeFlags = [
    "-C" "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)" "ARCH=arm64"
  ];
  buildFlags = [ "modules" ];
  installFlags = [ "INSTALL_MOD_PATH=$(out)" "INSTALL_MOD_DIR=updates" ];
  installTargets = [ "modules_install" ];
}
