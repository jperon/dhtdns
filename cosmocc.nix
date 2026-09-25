# Pinned Cosmopolitan 4.0.2 toolchain, as a faithful unpack of the official
# GitHub release. Fixed-output (the zip is hashed) so it is cached and the
# dhtdns build stays pure and offline. Exposes `bin/cosmocc`,
# `bin/{x86_64,aarch64}-unknown-cosmo-cc`, `bin/apelink`, the per-arch
# `libcosmo.a` and headers, and `bin/ape-aarch64.elf` (used to run aarch64
# APEs under qemu).
{ lib
, stdenvNoCC
, fetchurl
, unzip
, version ? "4.0.2"
, srcArchive ? fetchurl {
    url = "https://github.com/jart/cosmopolitan/releases/download/4.0.2/cosmocc-4.0.2.zip";
    hash = "sha256-hbjDekBthi5latTsFL6fbOR0wbQ2uWFekaVSCKztP0Q=";
  }
}:
stdenvNoCC.mkDerivation {
  pname = "cosmocc";
  inherit version;
  src = srcArchive;

  nativeBuildInputs = [ unzip ];
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    unzip -q "$src" -d "$out"
    runHook postInstall
  '';

  meta = {
    description = "Cosmopolitan toolchain (x86_64 + aarch64 APE), release ${version}";
    homepage = "https://github.com/jart/cosmopolitan";
    license = lib.licenses.isc;
    platforms = [ "x86_64-linux" ];
  };
}
