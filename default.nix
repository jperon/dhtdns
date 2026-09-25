{ lib, stdenvNoCC, luajitPackages, monocypher, makeWrapper, source ? (builtins.toString ./.) }:

stdenvNoCC.mkDerivation {
  pname = "dhtdns";
  version = "0.1.0";
  src = lib.cleanSource source;
  nativeBuildInputs = [ makeWrapper ];
  buildInputs = [ luajitPackages.moonscript luajitPackages.dkjson luajitPackages.luafilesystem monocypher ];
  installPhase = ''
    runHook preInstall
    mkdir -p $out/libexec $out/bin
    cp dhtdns.moon $out/libexec/dhtdns.moon
    cp -r lib $out/libexec/lib
    makeWrapper ${luajitPackages.moonscript}/bin/moon $out/bin/dhtdns \
      --set DHTDNS_LIBMONOCYPHER ${monocypher}/lib/libmonocypher.so \
      --set LUA_PATH "${luajitPackages.dkjson}/share/lua/5.1/?.lua;${luajitPackages.dkjson}/share/lua/5.1/?/init.lua;${luajitPackages.moonscript}/share/lua/5.1/?.lua;${luajitPackages.moonscript}/share/lua/5.1/?/init.lua;;" \
      --set LUA_CPATH "${luajitPackages.luafilesystem}/lib/lua/5.1/?.so;;" \
      --add-flags "$out/libexec/dhtdns.moon"
    runHook postInstall
  '';
  meta = {
    description = "Peer-to-peer DNS service for Yggdrasil";
    license = lib.licenses.mit;
    mainProgram = "dhtdns";
    platforms = lib.platforms.unix;
  };
}
