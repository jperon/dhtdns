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
# Vendored Lua version: 5.4 (default, unchanged) or 5.5.
, luaVersion ? "5.4"
# Merge an x86_64 and an aarch64 build into a single fat APE.
, fat ? false
# Pinned Cosmopolitan toolchain (see cosmocc.nix); override to test another.
, cosmoccToolchain ? import ./cosmocc.nix { inherit lib stdenvNoCC fetchurl unzip; }
}:

let
  isAarch64 = arch == "aarch64";

  # Cosmopolitan ships its own APE loader as a *normal* ELF (`bin/ape-*.elf`).
  # Unlike the APE itself (whose MZ + shell-stub header only a shell can
  # interpret), that ELF runs under a plain `execve(2)` -- which is what
  # systemd and every non-shell launcher use. Each flavour gets a `bin/dhtdns`
  # shell wrapper around the matching loader; the loader is copied into the
  # package so the runtime closure stays tiny (the loader is ~9 KiB, the whole
  # `cosmocc` toolchain is much larger) while the portable `*.com` APE remains
  # in place and executable on its own from a shell.
  apeLoaderName = if isAarch64 then "ape-aarch64.elf" else "ape-x86_64.elf";

  # Common environment for every flavour.
  common = ''
    export COSMO="${cosmoccToolchain}"
    export LUA=luajit
    export MOONC=moonc
  '' + lib.optionalString (luaVersion != "5.4") ''
    export LUA_VERSION="${luaVersion}"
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
    install -Dm755 "${cosmoccToolchain}/bin/${apeLoaderName}" "$out/libexec/${apeLoaderName}"
    # `wrap_ape <installed-ape-path>` writes the `execve`-friendly entry point.
    # The managed file only ever execs the loader with the APE and the full
    # argument vector, so signals and exit status pass straight through.
    wrap_ape() {
      local ape="$1"
      cat > "$out/bin/dhtdns" <<EOF
#!${bash}/bin/bash
exec "$out/libexec/${apeLoaderName}" "$ape" "\$@"
EOF
      chmod 0755 "$out/bin/dhtdns"
    }
  '' + (
    if fat then ''
      install -Dm755 "$TMPDIR/dhtdns-fat.com" "$out/bin/dhtdns-fat.com"
      wrap_ape "$out/bin/dhtdns-fat.com"
    '' else if isAarch64 then ''
      install -Dm755 "$TMPDIR/dhtdns-aarch64.com" "$out/bin/dhtdns-aarch64.com"
      wrap_ape "$out/bin/dhtdns-aarch64.com"
    '' else ''
      install -Dm755 "$TMPDIR/dhtdns.com" "$out/bin/dhtdns.com"
      wrap_ape "$out/bin/dhtdns.com"
    ''
  ) + ''
    runHook postInstall
  '';

  meta = {
    description = "Peer-to-peer DNS service for Yggdrasil, as a single Cosmopolitan APE";
    license = lib.licenses.mit;
    mainProgram = "dhtdns";
    # Cross-builds for aarch64/fat run on an x86_64 host.
    platforms = [ "x86_64-linux" ];
  };
}
