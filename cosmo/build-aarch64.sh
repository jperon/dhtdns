#!/usr/bin/env bash
# Build dhtdns for the aarch64 Cosmopolitan target, as a single-arch APE.
#
# The `cosmocc` wrapper of a release is a *fat* compiler: it builds both
# x86_64 and aarch64 and merges them with apelink. To keep a distinct
# aarch64-only artifact we link a raw aarch64 ELF with the cross compiler and
# graft the loader with `apelink` ourselves, exactly as Cosmopolitan's own
# Makefiles do for single-arch builds.
#
# Usage: cosmo/build-aarch64.sh [OUTPUT]
# Env:
#   COSMO          cosmocc root (default /opt/cosmo)
#   LUA_INCLUDE    directory holding lua.h (default cosmo/third_party/lua)
#   LUA_LIB        aarch64 lua.a (default: built by build-lua.sh)
#   APELINK        apelink executable (default $COSMO/bin/apelink)
#   AARCH64_CC     aarch64 C compiler (default aarch64-unknown-cosmo-cc)
#   MOONC          moonc executable used to precompile .moon (default moonc)
#   LUA            Lua interpreter used to run embed.lua (default lua)
#   BUILD_DIR      scratch directory (default $root/build/cosmo-aarch64)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

COSMO="${COSMO:-/opt/cosmo}"
LUA_ROOT="$root/cosmo"
LUA_INCLUDE="${LUA_INCLUDE:-$LUA_ROOT/third_party/lua}"
MOONC="${MOONC:-moonc}"
LUA="${LUA:-lua}"
OUTPUT="${1:-$root/dhtdns-aarch64.com}"
BUILD="${BUILD_DIR:-$root/build/cosmo-aarch64}"
LUA_LIB="${LUA_LIB:-$BUILD/lua.a}"
APELINK="${APELINK:-$COSMO/bin/apelink}"
AARCH64_CC="${AARCH64_CC:-aarch64-unknown-cosmo-cc}"

# Prefer the toolchain that ships with $COSMO over anything already on PATH.
[ -x "$COSMO/bin/$AARCH64_CC" ] && AARCH64_CC="$COSMO/bin/$AARCH64_CC"
[ -x "$COSMO/bin/apelink" ] && APELINK="$COSMO/bin/apelink"
export PATH="$COSMO/bin:$PATH"
command -v "$AARCH64_CC" >/dev/null 2>&1 || { echo "$AARCH64_CC introuvable" >&2; exit 1; }
command -v "$APELINK" >/dev/null 2>&1 || { echo "apelink introuvable ($APELINK)" >&2; exit 1; }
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

if [ ! -f "$LUA_LIB" ]; then
  echo "[0/5] building aarch64 lua.a"
  COSMO="$COSMO" ARCH=aarch64 COSMO_CC="$AARCH64_CC" BUILD_DIR="$BUILD" \
    bash "$root/cosmo/build-lua.sh" "$LUA_LIB"
fi

echo "[1/5] embedding + precompiling Lua/MoonScript modules"
MOONC="$MOONC" "$LUA" cosmo/embed.lua \
  "$BUILD/embedded_sources.c" "$BUILD/embedded_sources.h" "$BUILD/modules.list"

echo "[2/5] linking raw aarch64 ELF"
"$AARCH64_CC" -O2 \
  -I"$LUA_INCLUDE" -I"$BUILD" \
  -o "$BUILD/dhtdns-aarch64.elf" \
  cosmo/lua_dhtdns.c cosmo/dhtmod.c "$BUILD/embedded_sources.c" \
  "$LUA_LIB"

echo "[3/5] building APE with apelink"
"$APELINK" -o "$OUTPUT" "$BUILD/dhtdns-aarch64.elf"

echo "[4/5] done: $OUTPUT ($(stat -c %s "$OUTPUT") bytes)"
