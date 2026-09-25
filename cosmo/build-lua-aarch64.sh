#!/usr/bin/env bash
# Build a static `lua.a` for the aarch64 Cosmopolitan target from the Lua
# 5.4.3 sources bundled in a Cosmopolitan checkout, using the aarch64
# cross compiler. Mirrors third_party/lua/lua.mk (same source set, same
# per-file flags) but without the Landlock Make build system.
#
# Usage: cosmo/build-lua-aarch64.sh [OUTPUT]
# Env:
#   COSMO         root of a Cosmopolitan checkout (default /opt/cosmo)
#   AARCH64_CC    aarch64 C compiler (default aarch64-unknown-cosmo-cc)
#   AARCH64_AR    aarch64 archiver   (default aarch64-unknown-cosmo-ar)
#   BUILD_DIR     scratch directory  (default <root>/build/cosmo-aarch64)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"

COSMO="${COSMO:-/opt/cosmo}"
AARCH64_CC="${AARCH64_CC:-aarch64-unknown-cosmo-cc}"
AARCH64_AR="${AARCH64_AR:-aarch64-unknown-cosmo-ar}"
OUTPUT="${1:-$root/build/cosmo-aarch64/lua.a}"
BUILD="${BUILD_DIR:-$root/build/cosmo-aarch64}"

if ! command -v "$AARCH64_CC" >/dev/null 2>&1 && [ -x "$COSMO/bin/$AARCH64_CC" ]; then
  export PATH="$COSMO/bin:$PATH"
fi
command -v "$AARCH64_CC" >/dev/null 2>&1 || { echo "$AARCH64_CC introuvable" >&2; exit 1; }
command -v "$AARCH64_AR" >/dev/null 2>&1 || { echo "$AARCH64_AR introuvable" >&2; exit 1; }

# Lua 5.4.3 core plus the Cosmopolitan extras, exactly as lua.mk lists in
# THIRD_PARTY_LUA_A_SRCS. Kept explicit so the build needs no Python.
sources="
lapi.c lauxlib.c lbaselib.c lcode.c lcorolib.c ldblib.c ldebug.c ldo.c
ldump.c lfunc.c lgc.c linit.c liolib.c llex.c llock.c lmathlib.c lmem.c
loadlib.c lobject.c lopcodes.c loslib.c lparser.c lrepl.c lstate.c lstring.c
lstrlib.c ltable.c ltablib.c ltests.c ltm.c luacallwithtrace.c
luaencodejsondata.c luaencodeluadata.c luaencodeurl.c luaformatstack.c
luaparseurl.c luaprintstack.c luapushheader.c luapushheaders.c luapushlatin1.c
luapushurlparams.c lundump.c lutf8lib.c lvm.c lzio.c serialize.c visitor.c
"

mkdir -p "$BUILD/lua-obj"
# The Cosmopolitan build compiles without __COSMOCC__ (the Makefile invokes
# the raw cross GCC) and defines _COSMO_SOURCE, so `bool` comes from
# libc/stdbool.h and UNLIKELY() from libc/intrin/likely.h. The cosmocc
# wrapper defines __COSMOCC__ on its own, which suppresses both; -U restores
# the Makefile behaviour. `-include cosmo_prelude.h` provides IsModeDbg().
CFLAGS="-c -O2 -ffunction-sections -fdata-sections -U__COSMOCC__ -D_COSMO_SOURCE -include $root/cosmo/cosmo_prelude.h"
export COSMO AARCH64_CC CFLAGS BUILD

compile_one() {
  name="$1"
  base="${name%.c}"
  extra=""
  [ "$base" = "lvm" ] && extra="-fno-gcse"   # lua.mk: lvm.c needs -fno-gcse
  # GCC emits `.include "libc/disclaimer.inc"` in its assembly, which the
  # assembler resolves relative to the CWD; Cosmopolitan's Makefile compiles
  # from the checkout root, so do the same.
  ( cd "$COSMO" && "$AARCH64_CC" $CFLAGS $extra \
      -o "$BUILD/lua-obj/$base.o" "third_party/lua/$name" )
}
export -f compile_one

echo "[1/2] compiling Lua objects for aarch64"
printf '%s\n' $sources | xargs -P "$(nproc)" -n1 bash -c 'compile_one "$1"' _

echo "[2/2] archiving $OUTPUT"
mkdir -p "$(dirname "$OUTPUT")"
rm -f "$OUTPUT"
( cd "$BUILD/lua-obj" && "$AARCH64_AR" rc "$OUTPUT" *.o )
echo "done: $OUTPUT ($(stat -c %s "$OUTPUT") bytes)"
