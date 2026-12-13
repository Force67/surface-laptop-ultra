# surface_ucsi: UCSI over the Surface Aggregator HID device, see surface_ucsi.c.
# ucsi.h is internal to the kernel tree, so it comes from the kernel source.
# The driver uses only its constants and function prototypes, not struct ucsi.
{ stdenv, kernel }:

stdenv.mkDerivation {
  pname = "surface-ucsi";
  version = kernel.modDirVersion;
  inherit (kernel) src;
  nativeBuildInputs = kernel.moduleBuildDependencies;

  unpackPhase = ''
    tar -xf $src --strip-components=5 --wildcards '*/drivers/usb/typec/ucsi/ucsi.h'
    cp ${./surface_ucsi.c} surface_ucsi.c
    echo 'obj-m := surface_ucsi.o' > Kbuild
  '';

  makeFlags = [
    "-C"
    "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)"
    "ARCH=arm64"
  ];
  buildFlags = [ "modules" ];
  installFlags = [
    "INSTALL_MOD_PATH=$(out)"
    "INSTALL_MOD_DIR=updates"
  ];
  installTargets = [ "modules_install" ];
}
