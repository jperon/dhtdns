# `targetPkgs` selects the platform whose libc, LuaJIT, Monocypher and
# compiler are linked in. It defaults to the host's pkgs, so the x86_64
# build is unchanged; pass a cross package set (e.g.
# `pkgsCross.aarch64-multiplatform`) to cross-build. The *build tools*
# (luajit, moonc) are always taken from the host `pkgs`: they run during
# the build, they are not linked into the binary.
{ lib, pkgs, targetPkgs ? pkgs, source ? ./. }:

let
  static = targetPkgs.pkgsStatic;
  luajit = static.luajit;
  luajitBuild = pkgs.luajit;
  moonscript = pkgs.luajitPackages.moonscript;
  dkjson = pkgs.luajitPackages.dkjson;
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

  buildPhase = ''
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

    cp ${dkjson}/share/lua/5.1/dkjson.lua embedded/dkjson.lua
    printf 'dkjson=%s\n' embedded/dkjson.lua >> embedded/modules.list

    ${luajitBuild}/bin/luajit embed.lua embedded_sources.c embedded_sources.h embedded/modules.list
    ${cc} \
      -static \
      -I${static.stdenv.cc}/include \
      -I${luajit}/include/luajit-2.1 \
      -I${monocypher}/include \
      -I. \
      -o dhtdns \
      launcher.c embedded_sources.c \
      -Wl,--whole-archive ${monocypher}/lib/libmonocypher.a -Wl,--no-whole-archive \
      -Wl,--whole-archive ${luajit}/lib/libluajit-5.1.a -Wl,--no-whole-archive \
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
}
