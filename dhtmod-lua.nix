# dhtmod as a shared Lua module for the host Lua 5.4 interpreter.
#
# `static.nix`/`cosmo.nix` link `cosmo/dhtmod.c` statically into the dhtdns
# binary; this derivation builds the exact same source as a loadable module
# against the host `lua5_4`, so the test suite (`nix develop -c busted spec`)
# exercises the dhtmod backend instead of the retired LuaJIT/ffi one.
{ lib, stdenv, lua5_4, source ? ./. }:

stdenv.mkDerivation {
  pname = "dhtmod-lua";
  version = "0.1.0";
  src = lib.cleanSource source;
  strictDeps = true;
  buildInputs = [ lua5_4 ];
  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    $CC -shared -fPIC -O2 \
      -I "${lua5_4}/include" \
      -o dhtmod.so cosmo/dhtmod.c \
      -L "${lua5_4}/lib" -llua
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 dhtmod.so "$out/lib/lua/5.4/dhtmod.so"
    runHook postInstall
  '';

  meta = {
    description = "dhtmod native primitives for host Lua 5.4 (test suite)";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
  };
}
