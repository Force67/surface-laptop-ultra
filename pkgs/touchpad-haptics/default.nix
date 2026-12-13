{ stdenv }:

stdenv.mkDerivation {
  pname = "slu-touchpad-haptics";
  version = "1.0";
  src = ./touchpad-haptics.c;
  dontUnpack = true;
  buildPhase = "$CC -O2 -Wall -o slu-touchpad-haptics $src";
  installPhase = "install -Dm755 slu-touchpad-haptics -t $out/bin";
  meta.mainProgram = "slu-touchpad-haptics";
}
