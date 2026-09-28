# `targetPkgs` selects the platform whose libc, LuaJIT, Monocypher and
# compiler are linked in. It defaults to the host's pkgs, so the x86_64
# build is unchanged; pass a cross package set (e.g.
# `pkgsCross.aarch64-multiplatform`) to cross-build. The *build tools*
# (luajit, moonc) are always taken from the host `pkgs`: they run during
# the build, they are not linked into the binary.
#
# `zigTarget` is an alternative to `targetPkgs`: when set (e.g.
# "arm-linux-musleabihf"), `zig cc` becomes the cross compiler and LuaJIT
# and Monocypher are rebuilt from their upstream sources with it. No GCC
# cross toolchain is ever evaluated, which keeps the armv7 output out of
# the (uncached) `pkgsCross.armv7l-hf-multiplatform.pkgsStatic.stdenv.cc`
# graph. `zigCpu` selects the target CPU (default the OpenWrt ipq806x
# tuning, see below).
{ lib, pkgs, targetPkgs ? pkgs, zigTarget ? null, zigCpu ? "cortex_a15"
, source ? ./. }:

let
  # The embedded module list and the link line live in exactly one place,
  # shared by the GCC-cross and the zig builds. Only the provenance of the
  # compiler, LuaJIT and Monocypher is parameterised.
  mkBuildPhase = { cc, ccSysInclude, luajitBuild, luajitInclude
                 , monocypherInclude, monocypherLib, luajitLib }: ''
    runHook preBuild
    mkdir -p embedded
    : > embedded/modules.list

    moonc -p dhtdns.moon > embedded/dhtdns.lua
    printf 'dhtdns=%s\n' embedded/dhtdns.lua >> embedded/modules.list
    moonc -p lib/config.moon > embedded/lib_config.lua
    printf 'lib.config=%s\n' embedded/lib_config.lua >> embedded/modules.list
    moonc -p lib/crypto.moon > embedded/lib_crypto.lua
    printf 'lib.crypto=%s\n' embedded/lib_crypto.lua >> embedded/modules.list
    moonc -p lib/dht.moon > embedded/lib_dht.lua
    printf 'lib.dht=%s\n' embedded/lib_dht.lua >> embedded/modules.list
    moonc -p lib/dns.moon > embedded/lib_dns.lua
    printf 'lib.dns=%s\n' embedded/lib_dns.lua >> embedded/modules.list
    moonc -p lib/fs.moon > embedded/lib_fs.lua
    printf 'lib.fs=%s\n' embedded/lib_fs.lua >> embedded/modules.list
    moonc -p lib/net.moon > embedded/lib_net.lua
    printf 'lib.net=%s\n' embedded/lib_net.lua >> embedded/modules.list
    moonc -p lib/records.moon > embedded/lib_records.lua
    printf 'lib.records=%s\n' embedded/lib_records.lua >> embedded/modules.list
    moonc -p lib/resolver.moon > embedded/lib_resolver.lua
    printf 'lib.resolver=%s\n' embedded/lib_resolver.lua >> embedded/modules.list
    moonc -p lib/socks5udp.moon > embedded/lib_socks5udp.lua
    printf 'lib.socks5udp=%s\n' embedded/lib_socks5udp.lua >> embedded/modules.list
    moonc -p lib/store.moon > embedded/lib_store.lua
    printf 'lib.store=%s\n' embedded/lib_store.lua >> embedded/modules.list
    moonc -p lib/toml.moon > embedded/lib_toml.lua
    printf 'lib.toml=%s\n' embedded/lib_toml.lua >> embedded/modules.list
    moonc -p lib/transport.moon > embedded/lib_transport.lua
    printf 'lib.transport=%s\n' embedded/lib_transport.lua >> embedded/modules.list
    moonc -p lib/wire.moon > embedded/lib_wire.lua
    printf 'lib.wire=%s\n' embedded/lib_wire.lua >> embedded/modules.list

    cp lib/json.lua embedded/lib_json.lua
    printf 'lib.json=%s\n' embedded/lib_json.lua >> embedded/modules.list

    ${luajitBuild}/bin/luajit embed.lua embedded_sources.c embedded_sources.h embedded/modules.list
    ${cc} \
      -static \
      ${ccSysInclude} \
      -I${luajitInclude} \
      -I${monocypherInclude} \
      -I. \
      -o dhtdns \
      launcher.c embedded_sources.c \
      -Wl,--whole-archive ${monocypherLib} -Wl,--no-whole-archive \
      -Wl,--whole-archive ${luajitLib} -Wl,--no-whole-archive \
      -Wl,-Bstatic -lm -ldl
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin"
    cp dhtdns "$out/bin/dhtdns"
    runHook postInstall
  '';

  meta = {
    description = "Peer-to-peer DNS service for Yggdrasil, with embedded LuaJIT, Monocypher, and libc";
    license = lib.licenses.mit;
    mainProgram = "dhtdns";
    platforms = [ "x86_64-linux" "aarch64-linux" "armv7l-linux" ];
  };
in
if zigTarget != null then
  let
    zig = pkgs.zig;
    isArm = lib.hasPrefix "arm" zigTarget;
    # `zig cc` defaults to Debug: -O0 *plus the UBSan runtime*. Force an
    # optimised, sanitizer-free build everywhere zig compiles (launcher,
    # embedded_sources, Monocypher), matching the GCC branch's -O2.
    cc = "${zig}/bin/zig cc -target ${zigTarget} -mcpu=${zigCpu} -O2 -fno-sanitize=undefined";
    hostCc = "${zig}/bin/zig cc -target x86-linux-musl";
    zigCache = ''
      export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-global-cache
      export ZIG_LOCAL_CACHE_DIR=$TMPDIR/zig-local-cache
    '';

    # Rust-style bare `__floatdidf` helpers are what LuaJIT's `lj_ir_callinfo`
    # references on a hard-float 32-bit ARM target (`lj_ircall.h`), but zig's
    # compiler-rt only exports the EABI names `__aeabi_l2d` & co. Bridge them
    # here rather than patching LuaJIT.
    luajitCompatC = pkgs.writeText "luajit-arm-fp64-compat.c" ''
      #include <stdint.h>
      extern double __aeabi_l2d(int64_t);
      extern double __aeabi_ul2d(uint64_t);
      extern float __aeabi_l2f(int64_t);
      extern float __aeabi_ul2f(uint64_t);
      double __floatdidf(int64_t x) { return __aeabi_l2d(x); }
      double __floatundidf(uint64_t x) { return __aeabi_ul2d(x); }
      float __floatdisf(int64_t x) { return __aeabi_l2f(x); }
      float __floatundisf(uint64_t x) { return __aeabi_ul2f(x); }
    '';

    ## LuaJIT
    ## `buildvm` must be a 32-bit host binary to match the 32-bit target
    ## pointer size, hence HOST_CC runs on zig's `x86-linux-musl`. On ARM the
    ## `__gnu_unwind_frame`/`_Unwind_*` helpers of GCC's `libgcc_eh` do not
    ## exist in zig's libunwind, so external unwinding is compiled out with
    ## `LUAJIT_NO_UNWIND` (the embedded host uses no C++ exceptions).
    ## Only `libluajit.a` is built; linking the standalone `luajit` binary is
    ## not needed and would additionally require those unwinding symbols.
    luajit = pkgs.stdenvNoCC.mkDerivation {
      pname = "luajit-zig-${zigTarget}";
      version = pkgs.luajit.version;
      src = pkgs.luajit.src;
      nativeBuildInputs = [ pkgs.gnumake zig ];
      dontConfigure = true;
      buildPhase = ''
        ${zigCache}
        runHook preBuild
        make -C src -j$NIX_BUILD_CORES libluajit.a "LJCORE_O=ljamalg.o" \
          DEFAULT_CC="${cc}" \
          CROSS= \
          HOST_CC="${hostCc}" \
          TARGET_AR="${zig}/bin/zig ar rcus" \
          TARGET_LD="${cc}" \
          XCFLAGS="${lib.optionalString isArm "-DLUAJIT_NO_UNWIND"}" \
          BUILDMODE=static
        cp src/libluajit.a libluajit.a
        ${lib.optionalString isArm ''
          ${cc} -c -o compat.o ${luajitCompatC}
          ${zig}/bin/zig ar rcus libluajit.a compat.o
        ''}
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        mkdir -p "$out/lib" "$out/include/luajit-2.1"
        cp libluajit.a "$out/lib/libluajit-5.1.a"
        cp src/lua.h src/lauxlib.h src/lualib.h src/luaconf.h src/luajit.h \
          "$out/include/luajit-2.1/"
        runHook postInstall
      '';
    };

    ## Monocypher
    monocypher = pkgs.stdenvNoCC.mkDerivation {
      pname = "monocypher-zig-${zigTarget}";
      version = pkgs.monocypher.version;
      src = pkgs.monocypher.src;
      nativeBuildInputs = [ zig ];
      dontConfigure = true;
      buildPhase = ''
        ${zigCache}
        runHook preBuild
        ${cc} -c -o monocypher.o src/monocypher.c
        ${zig}/bin/zig ar rcus libmonocypher.a monocypher.o
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        mkdir -p "$out/lib" "$out/include"
        cp libmonocypher.a "$out/lib/libmonocypher.a"
        cp src/monocypher.h "$out/include/monocypher.h"
        runHook postInstall
      '';
    };
  in
  pkgs.stdenvNoCC.mkDerivation {
    pname = "dhtdns-static-armv7";
    version = "0.1.0";
    src = lib.cleanSource source;
    strictDeps = true;
    nativeBuildInputs = [ pkgs.luajit pkgs.luajitPackages.moonscript zig ];
    buildInputs = [ luajit monocypher ];
    dontStrip = true;
    dontPatchELF = true;

    buildPhase = zigCache + mkBuildPhase {
      inherit cc;
      ccSysInclude = "";
      luajitBuild = pkgs.luajit;
      luajitInclude = "${luajit}/include/luajit-2.1";
      monocypherInclude = "${monocypher}/include";
      monocypherLib = "${monocypher}/lib/libmonocypher.a";
      luajitLib = "${luajit}/lib/libluajit-5.1.a";
    };

    inherit installPhase meta;
  }
else
  let
    static = targetPkgs.pkgsStatic;
    luajit = static.luajit;
    luajitBuild = pkgs.luajit;
    moonscript = pkgs.luajitPackages.moonscript;
    # `static.monocypher` builds a shared library and fails to link; the
    # musl (non-"static") variant is the one that ships `lib/libmonocypher.a`.
    monocypher = targetPkgs.pkgsMusl.monocypher;
    cc = "${static.stdenv.cc}/bin/${static.stdenv.cc.targetPrefix}gcc";
  in
  static.stdenv.mkDerivation {
    pname = "dhtdns";
    version = "0.1.0";
    src = lib.cleanSource source;
    strictDeps = true;
    nativeBuildInputs = [ luajitBuild moonscript ];
    buildInputs = [ luajit monocypher ];
    dontStrip = true;
    dontPatchELF = true;

    buildPhase = mkBuildPhase {
      inherit cc;
      ccSysInclude = "-I${static.stdenv.cc}/include";
      luajitBuild = luajitBuild;
      luajitInclude = "${luajit}/include/luajit-2.1";
      monocypherInclude = "${monocypher}/include";
      monocypherLib = "${monocypher}/lib/libmonocypher.a";
      luajitLib = "${luajit}/lib/libluajit-5.1.a";
    };

    inherit installPhase meta;
  }
