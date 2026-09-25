#!/usr/bin/env bash
# Build dhtdns.com — a single Cosmopolitan APE (Linux/macOS/Windows) that
# embeds Lua 5.4, mbedtls, the native dhtmod module and all Lua/MoonScript
# sources. Standalone equivalent of cosmo.nix; also invoked by it.
#
# Usage: cosmo/build.sh [OUTPUT]
# Env:
#   COSMO          root of a Cosmopolitan checkout (default /opt/cosmo)
#   COSMO_INCLUDE  include root holding third_party/mbedtls/*.h (default $COSMO)
#   LUA_INCLUDE    directory holding lua.h/lauxlib.h/lualib.h
#   LUA_LIB        path to lua.a
#   MBEDTLS_LIB    path to mbedtls.a
#   MOONC          moonc executable used to precompile .moon (default moonc)
#   LUA            Lua interpreter used to run embed.lua (default lua)
#   BUILD_DIR      scratch directory (default $root/build/cosmo)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

COSMO="${COSMO:-/opt/cosmo}"
COSMO_INCLUDE="${COSMO_INCLUDE:-$COSMO}"
LUA_INCLUDE="${LUA_INCLUDE:-$COSMO/third_party/lua}"
LUA_LIB="${LUA_LIB:-$COSMO/o/third_party/lua/lua.a}"
MBEDTLS_LIB="${MBEDTLS_LIB:-$COSMO/o/third_party/mbedtls/mbedtls.a}"
MOONC="${MOONC:-moonc}"
LUA="${LUA:-lua}"
OUTPUT="${1:-$root/dhtdns.com}"
BUILD="${BUILD_DIR:-$root/build/cosmo}"

if ! command -v cosmocc >/dev/null 2>&1 && [ -x "$COSMO/bin/cosmocc" ]; then
  export PATH="$COSMO/bin:$PATH"
fi
command -v cosmocc >/dev/null 2>&1 || { echo "cosmocc introuvable" >&2; exit 1; }
command -v "$MOONC" >/dev/null 2>&1 || { echo "moonc introuvable (MOONC=$MOONC)" >&2; exit 1; }
command -v "$LUA" >/dev/null 2>&1 || { echo "interpréteur Lua introuvable (LUA=$LUA)" >&2; exit 1; }

mkdir -p "$BUILD"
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
lib.store=lib/store.moon
lib.toml=lib/toml.moon
lib.transport=lib/transport.moon
lib.wire=lib/wire.moon
json=cosmo/json.lua
bit=cosmo/bit.lua
"
for entry in $modules; do
  printf '%s\n' "$entry" >> "$BUILD/modules.list"
done

echo "[1/3] embedding + precompiling Lua/MoonScript modules"
# embed.lua runs moonc on the .moon entries (MOONC propagated through env).
MOONC="$MOONC" "$LUA" cosmo/embed.lua \
  "$BUILD/embedded_sources.c" "$BUILD/embedded_sources.h" "$BUILD/modules.list"

echo "[2/3] compiling with cosmocc"
cosmocc -O2 \
  -I"$COSMO_INCLUDE" -I"$LUA_INCLUDE" -I"$BUILD" \
  -include "$root/cosmo/cosmo_prelude.h" \
  -o "$OUTPUT" \
  cosmo/lua_dhtdns.c cosmo/dhtmod.c "$BUILD/embedded_sources.c" \
  "$LUA_LIB" \
  "$MBEDTLS_LIB"

echo "[3/3] done: $OUTPUT ($(stat -c %s "$OUTPUT") bytes)"
