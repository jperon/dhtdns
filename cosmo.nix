# Build dhtdns as a Cosmopolitan APE, purely and offline.
#
# The toolchain is the pinned, fixed-output `cosmocc-4.0.2` GitHub release
# (fetched once by `fetchurl` and cached in the Nix store). It provides
# `bin/cosmocc`, `bin/{x86_64,aarch64}-unknown-cosmo-cc`, `bin/apelink`,
# `libcosmo.a` and the headers for both architectures, but **no** `lua.a` and
# **no** crypto library. The ChaCha20-Poly1305 AEAD therefore lives in
# `cosmo/dhtmod.c`, and `lua.a` is compiled from the vendored Lua 5.4.3
# sources (see README.md for provenance) by `cosmo/build-lua.sh`.
#
# `arch = "x86_64"` (default) builds a single-arch x86_64 APE with
# `x86_64-unknown-cosmo-cc`; `arch = "aarch64"` builds a single-arch aarch64
# APE by linking a raw ELF with `aarch64-unknown-cosmo-cc` and grafting the
# loader with `apelink`; `fat = true` merges both raw ELFs into one fat APE.
#
# There is no dependency on a local `/opt/cosmo` checkout: evaluation and
# build are pure (`nix build .#cosmo` needs no `--impure`).
{ lib
, stdenvNoCC
, fetchurl
, unzip
, luajit
, luajitPackages
, bash
# "x86_64" or "aarch64".
, arch ? "x86_64"
# Merge an x86_64 and an aarch64 build into a single fat APE.
, fat ? false
# Pinned Cosmopolitan toolchain (see cosmocc.nix); override to test another.
, cosmoccToolchain ? import ./cosmocc.nix { inherit lib stdenvNoCC fetchurl unzip; }
}:

let
  isAarch64 = arch == "aarch64";

  # Common environment for every flavour.
  common = ''
    export COSMO="${cosmoccToolchain}"
    export LUA=luajit
    export MOONC=moonc
  '';
in
stdenvNoCC.mkDerivation {
  pname =
    if fat then "dhtdns-cosmo-fat"
    else if isAarch64 then "dhtdns-cosmo-aarch64"
    else "dhtdns-cosmo";
  version = "0.1.0";
  src = lib.cleanSource ./.;

  nativeBuildInputs = [ luajit luajitPackages.moonscript bash ];

  dontConfigure = true;
  # The APE is self-contained: no ELF patching, no stripping.
  dontStrip = true;

  buildPhase = ''
    runHook preBuild
  '' + common + (
    if fat then ''
      export BUILD_DIR="$TMPDIR/build-cosmo-x86_64"
      bash cosmo/build.sh "$TMPDIR/dhtdns.com"
      export BUILD_DIR="$TMPDIR/build-cosmo-aarch64"
      bash cosmo/build-aarch64.sh "$TMPDIR/dhtdns-aarch64.com"
      "${cosmoccToolchain}/bin/apelink" -o "$TMPDIR/dhtdns-fat.com" \
        "$TMPDIR/dhtdns.com.dbg" "$TMPDIR/build-cosmo-aarch64/dhtdns-aarch64.elf"
    '' else if isAarch64 then ''
      export BUILD_DIR="$TMPDIR/build-cosmo-aarch64"
      bash cosmo/build-aarch64.sh "$TMPDIR/dhtdns-aarch64.com"
    '' else ''
      export BUILD_DIR="$TMPDIR/build-cosmo"
      bash cosmo/build.sh "$TMPDIR/dhtdns.com"
    ''
  ) + ''
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
  '' + (
    # Also expose a plain `dhtdns` entry point so the NixOS module's
    # `${package}/bin/dhtdns` works regardless of the APE's filename.
    if fat then ''
      install -Dm755 "$TMPDIR/dhtdns-fat.com" "$out/bin/dhtdns-fat.com"
      ln -s dhtdns-fat.com "$out/bin/dhtdns"
    '' else if isAarch64 then ''
      install -Dm755 "$TMPDIR/dhtdns-aarch64.com" "$out/bin/dhtdns-aarch64.com"
      ln -s dhtdns-aarch64.com "$out/bin/dhtdns"
    '' else ''
      install -Dm755 "$TMPDIR/dhtdns.com" "$out/bin/dhtdns.com"
      ln -s dhtdns.com "$out/bin/dhtdns"
    ''
  ) + ''
    runHook postInstall
  '';

  meta = {
    description = "Peer-to-peer DNS service for Yggdrasil, as a single Cosmopolitan APE";
    license = lib.licenses.mit;
    mainProgram =
      if fat then "dhtdns-fat.com"
      else if isAarch64 then "dhtdns-aarch64.com"
      else "dhtdns.com";
    # Cross-builds for aarch64/fat run on an x86_64 host.
    platforms = [ "x86_64-linux" ];
  };
}
