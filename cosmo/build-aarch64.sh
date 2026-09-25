#!/usr/bin/env bash
# Build dhtdns.com for the aarch64 Cosmopolitan target, as an APE.
#
# The cosmocc wrapper does NOT produce a usable APE for aarch64 (it emits a
# plain aarch64 ELF: the x86_64 path relies on `objcopy -O binary` on a
# layout whose first segment begins with the MZ stub, which has no aarch64
# equivalent). The correct path, as used by Cosmopolitan's own Makefiles, is
# to link a raw ELF with the aarch64 toolchain and then run `apelink` to
# graft the loader, program headers and zip container on top.
#
# Usage: cosmo/build-aarch64.sh [OUTPUT]
# Env:
#   COSMO          root of a Cosmopolitan checkout (default /opt/cosmo)
#   COSMO_INCLUDE  include root (default $COSMO)
#   LUA_INCLUDE    directory holding lua.h (default $COSMO/third_party/lua)
#   LUA_LIB        aarch64 lua.a (default: built by build-lua-aarch64.sh)
#   MBEDTLS_LIB    aarch64 mbedtls.a
#   APELINK        apelink executable (default $COSMO/bin/apelink)
#   AARCH64_CC     aarch64 C compiler (default aarch64-unknown-cosmo-cc)
#   MOONC          moonc executable used to precompile .moon (default moonc)
#   LUA            Lua interpreter used to run embed.lua (default lua)
#   BUILD_DIR      scratch directory (default $root/build/cosmo-aarch64)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

COSMO="${COSMO:-/opt/cosmo}"
COSMO_INCLUDE="${COSMO_INCLUDE:-$COSMO}"
LUA_INCLUDE="${LUA_INCLUDE:-$COSMO/third_party/lua}"
MBEDTLS_LIB="${MBEDTLS_LIB:-$COSMO/o/aarch64/third_party/mbedtls/mbedtls.a}"
MOONC="${MOONC:-moonc}"
LUA="${LUA:-lua}"
OUTPUT="${1:-$root/dhtdns-aarch64.com}"
BUILD="${BUILD_DIR:-$root/build/cosmo-aarch64}"
LUA_LIB="${LUA_LIB:-$BUILD/lua.a}"
APELINK="${APELINK:-$COSMO/bin/apelink}"
AARCH64_CC="${AARCH64_CC:-aarch64-unknown-cosmo-cc}"

if ! command -v "$AARCH64_CC" >/dev/null 2>&1 && [ -x "$COSMO/bin/$AARCH64_CC" ]; then
  export PATH="$COSMO/bin:$PATH"
fi
command -v "$AARCH64_CC" >/dev/null 2>&1 || { echo "$AARCH64_CC introuvable" >&2; exit 1; }
command -v "$APELINK" >/dev/null 2>&1 || { echo "apelink introuvable ($APELINK)" >&2; exit 1; }
command -v "$MOONC" >/dev/null 2>&1 || { echo "moonc introuvable (MOONC=$MOONC)" >&2; exit 1; }
command -v "$LUA" >/dev/null 2>&1 || { echo "interpréteur Lua introuvable (LUA=$LUA)" >&2; exit 1; }
[ -f "$MBEDTLS_LIB" ] || { echo "mbedtls.a aarch64 introuvable ($MBEDTLS_LIB)" >&2; exit 1; }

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

if [ ! -f "$LUA_LIB" ]; then
  echo "[0/4] building aarch64 lua.a"
  COSMO="$COSMO" BUILD_DIR="$BUILD" AARCH64_CC="$AARCH64_CC" \
    bash "$root/cosmo/build-lua-aarch64.sh" "$LUA_LIB"
fi

echo "[1/4] embedding + precompiling Lua/MoonScript modules"
MOONC="$MOONC" "$LUA" cosmo/embed.lua \
  "$BUILD/embedded_sources.c" "$BUILD/embedded_sources.h" "$BUILD/modules.list"

echo "[2/4] linking aarch64 ELF"
"$AARCH64_CC" -O2 \
  -I"$COSMO_INCLUDE" -I"$LUA_INCLUDE" -I"$BUILD" \
  -include "$root/cosmo/cosmo_prelude.h" \
  -o "$BUILD/dhtdns-aarch64.elf" \
  cosmo/lua_dhtdns.c cosmo/dhtmod.c "$BUILD/embedded_sources.c" \
  "$LUA_LIB" \
  "$MBEDTLS_LIB"

echo "[3/4] building APE with apelink"
"$APELINK" -o "$OUTPUT" "$BUILD/dhtdns-aarch64.elf"

echo "[4/4] done: $OUTPUT ($(stat -c %s "$OUTPUT") bytes)"
