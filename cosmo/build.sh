#!/usr/bin/env bash
# Build dhtdns.com — a self-contained x86_64 Cosmopolitan APE
# (Linux/macOS/Windows) that embeds Lua 5.4, the native dhtmod module and all
# Lua/MoonScript sources. Standalone equivalent of cosmo.nix; also invoked by
# it. No external crypto library: ChaCha20-Poly1305 lives in dhtmod.c.
#
# Usage: cosmo/build.sh [OUTPUT]
# Env:
#   COSMO          cosmocc root (a release tarball or a checkout; default /opt/cosmo)
#   LUA_INCLUDE    directory holding lua.h/lauxlib.h/lualib.h
#   LUA_LIB        path to lua.a (default: checkout archive, else built here)
#   CC             x86_64 cross compiler (default x86_64-unknown-cosmo-cc)
#   MOONC          moonc executable used to precompile .moon (default moonc)
#   LUA            Lua interpreter used to run embed.lua (default lua)
#   BUILD_DIR      scratch directory (default $root/build/cosmo)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

COSMO="${COSMO:-/opt/cosmo}"
LUA_ROOT="$root/cosmo"
LUA_INCLUDE="${LUA_INCLUDE:-$LUA_ROOT/third_party/lua}"
CC="${COSMO_CC:-x86_64-unknown-cosmo-cc}"
MOONC="${MOONC:-moonc}"
LUA="${LUA:-lua}"
OUTPUT="${1:-$root/dhtdns.com}"
BUILD="${BUILD_DIR:-$root/build/cosmo}"
LUA_LIB="${LUA_LIB:-$COSMO/o/third_party/lua/lua.a}"

# Prefer the toolchain that ships with $COSMO over anything already on PATH.
[ -x "$COSMO/bin/$CC" ] && CC="$COSMO/bin/$CC"
export PATH="$COSMO/bin:$PATH"
command -v "$CC" >/dev/null 2>&1 || { echo "$CC introuvable" >&2; exit 1; }
command -v "$MOONC" >/dev/null 2>&1 || { echo "moonc introuvable (MOONC=$MOONC)" >&2; exit 1; }
command -v "$LUA" >/dev/null 2>&1 || { echo "interpréteur Lua introuvable (LUA=$LUA)" >&2; exit 1; }

mkdir -p "$BUILD"

if [ ! -f "$LUA_LIB" ]; then
  echo "[0/4] no lua.a in $COSMO, building one from the vendored sources"
  COSMO="$COSMO" ARCH=x86_64 COSMO_CC="$CC" BUILD_DIR="$BUILD" \
    bash "$root/cosmo/build-lua.sh" "$BUILD/lua.a"
  LUA_LIB="$BUILD/lua.a"
fi

rm -f "$BUILD/modules.list"

modules="
dhtdns=dhtdns.moon
lib.config=lib/config.moon
lib.crypto=lib/crypto.moon
lib.dht=lib/dht.moon
lib.dns=lib/dns.moon
lib.fs=lib/fs.moon
lib.net=lib/net.moon
lib.records=lib/records.moon
lib.resolver=lib/resolver.moon
lib.socks5udp=lib/socks5udp.moon
lib.store=lib/store.moon
lib.toml=lib/toml.moon
lib.transport=lib/transport.moon
lib.wire=lib/wire.moon
lib.json=lib/json.lua
bit=cosmo/bit.lua
"
for entry in $modules; do
  printf '%s\n' "$entry" >> "$BUILD/modules.list"
done

echo "[1/4] embedding + precompiling Lua/MoonScript modules"
# embed.lua runs moonc on the .moon entries (MOONC propagated through env).
MOONC="$MOONC" "$LUA" cosmo/embed.lua \
  "$BUILD/embedded_sources.c" "$BUILD/embedded_sources.h" "$BUILD/modules.list"

echo "[2/4] compiling x86_64 APE with $CC"
"$CC" -O2 \
  -I"$LUA_INCLUDE" -I"$BUILD" \
  -o "$OUTPUT" \
  cosmo/lua_dhtdns.c cosmo/dhtmod.c "$BUILD/embedded_sources.c" \
  "$LUA_LIB"

echo "[3/4] done: $OUTPUT ($(stat -c %s "$OUTPUT") bytes)"
