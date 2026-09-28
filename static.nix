# Statically linked dhtdns for Linux, built with `zig cc`.
#
# Unlike the historical Monocypher `launcher.c` build, this links the
# same Lua 5.4 + dhtmod launcher as the Cosmopolitan APE (`cosmo/lua_dhtdns.c`
# + `cosmo/dhtmod.c` + embedded Lua/MoonScript sources). Only the compiler,
# its musl libc and compiler-rt come from `zig`; there is no GCC cross
# toolchain, no `pkgsCross`/`pkgsStatic` and no Monocypher.
#
# `zigTarget` is a `zig cc -target` triple; `zigCpu` (optional) selects the
# target CPU, e.g. the OpenWrt ipq806x tuning (`cortex_a15`) for armv7.
# Build tools (host Lua 5.5 interpreter, moonc) run during the build only,
# are never linked into the binary, and only emit Lua *source* (embed.lua
# embeds text, no bytecode), so the host version cannot change the binary.
{ lib, pkgs, zigTarget ? "x86_64-linux-musl"
, zigCpu ? null
, luaVersion ? "5.4"
, source ? ./. }:

let
  zig = pkgs.zig;
  targetFlag = "-target ${zigTarget}"
             + lib.optionalString (zigCpu != null) " -mcpu=${zigCpu}";
  # `zig cc` defaults to Debug: -O0 *plus the UBSan runtime*. Force an
  # optimised, sanitizer-free build, matching the former GCC/Cosmo -O2.
  cc = "${zig}/bin/zig cc ${targetFlag} -O2 -fno-sanitize=undefined";
  ar = "${zig}/bin/zig ar rcs";

  # Vendored Lua sources under cosmo/third_party/{lua,lua55} (same provenance
  # as the Cosmo APE); CORE_O + LIB_O of src/Makefile, no interpreter, no test
  # library. Lua 5.4.3 and Lua 5.5.0 share the exact same object list; the
  # directory is selected by `luaVersion` (default 5.4, unchanged).
  luaVendors = {
    "5.4" = {
      dir = "cosmo/third_party/lua";
      sources = [
        "lapi.c" "lcode.c" "lctype.c" "ldebug.c" "ldo.c" "ldump.c" "lfunc.c"
        "lgc.c" "llex.c" "lmem.c" "lobject.c" "lopcodes.c" "lparser.c"
        "lstate.c" "lstring.c" "ltable.c" "ltm.c" "lundump.c" "lvm.c" "lzio.c"
        "lauxlib.c" "lbaselib.c" "lcorolib.c" "ldblib.c" "liolib.c"
        "lmathlib.c" "loadlib.c" "loslib.c" "lstrlib.c" "ltablib.c"
        "lutf8lib.c" "linit.c"
      ];
    };
    "5.5" = {
      dir = "cosmo/third_party/lua55";
      sources = [
        "lapi.c" "lcode.c" "lctype.c" "ldebug.c" "ldo.c" "ldump.c" "lfunc.c"
        "lgc.c" "llex.c" "lmem.c" "lobject.c" "lopcodes.c" "lparser.c"
        "lstate.c" "lstring.c" "ltable.c" "ltm.c" "lundump.c" "lvm.c" "lzio.c"
        "lauxlib.c" "lbaselib.c" "lcorolib.c" "ldblib.c" "liolib.c"
        "lmathlib.c" "loadlib.c" "loslib.c" "lstrlib.c" "ltablib.c"
        "lutf8lib.c" "linit.c"
      ];
    };
  };
  luaVendor = luaVendors.${luaVersion} or (throw
    "luaVersion non supportée : ${luaVersion} (attendu 5.4 ou 5.5)");
  luaSources = luaVendor.sources;
  luaInclude = luaVendor.dir;
  # Empty for the default 5.4 so the 5.4 build script stays byte-identical to
  # the pre-luaVersion one (same derivation, same output hash).
  luaTag = lib.optionalString (luaVersion != "5.4") " (Lua ${luaVersion})";

  # Keep zig's caches inside $TMPDIR: the store is read-only and an explicit
  # cache directory avoids polluting `$HOME` in the sandbox.
  zigCache = ''
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-global-cache
    export ZIG_LOCAL_CACHE_DIR=$TMPDIR/zig-local-cache
  '';
in
pkgs.stdenvNoCC.mkDerivation {
  pname = "dhtdns-static";
  version = "0.1.0";
  src = lib.cleanSource source;
  strictDeps = true;
  nativeBuildInputs = [ pkgs.lua5_5 pkgs.lua5_5.pkgs.moonscript zig ];
  dontConfigure = true;
  dontStrip = true;
  dontPatchELF = true;

  buildPhase = zigCache + ''
    runHook preBuild

    echo "[1/3] building lua.a for ${zigTarget}${luaTag}"
    mkdir -p lua-obj
    for src in ${lib.concatStringsSep " " luaSources}; do
      ${cc} -c -O2 -I ${luaInclude} \
        -o "lua-obj/''${src%.c}.o" "${luaInclude}/$src"
    done
    ${ar} liblua.a lua-obj/*.o

    echo "[2/3] embedding + precompiling Lua/MoonScript modules"
    # The single embedded-module list lives at the repository root, shared
    # with cosmo/build.sh and cosmo/build-aarch64.sh (see modules.list).
    MOONC=${pkgs.lua5_5.pkgs.moonscript}/bin/moonc \
      ${pkgs.lua5_5}/bin/lua cosmo/embed.lua \
      embedded_sources.c embedded_sources.h modules.list

    echo "[3/3] linking static $out/bin/dhtdns"
    ${cc} \
      -I ${luaInclude} -I. \
      -o dhtdns \
      cosmo/lua_dhtdns.c cosmo/dhtmod.c embedded_sources.c \
      liblua.a \
      -static -lm

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin"
    cp dhtdns "$out/bin/dhtdns"
    runHook postInstall
  '';

  meta = {
    description = "Peer-to-peer DNS service for Yggdrasil, statically linked (Lua 5.4 + dhtmod)";
    license = lib.licenses.mit;
    mainProgram = "dhtdns";
    platforms = [ "x86_64-linux" "aarch64-linux" "armv7l-linux" ];
  };
}
