#!/usr/bin/env bash
# Build a static `lua.a` for a Cosmopolitan target from the vendored Lua
# sources (provenance and SHA-256 in cosmo/third_party/lua55/README.md for
# 5.5; the 5.4.3 copy in cosmo/third_party/lua has no provenance file). The
# cosmocc release ships `libcosmo.a` but no Lua archive, so dhtdns compiles
# its own; the source set is exactly the version's CORE_O + LIB_O (no
# interpreter, no test library).
#
# Usage: cosmo/build-lua.sh [OUTPUT]      (ARCH=x86_64 or aarch64)
# Env:
#   COSMO       cosmocc root (default /opt/cosmo)
#   ARCH        target architecture (default x86_64)
#   CC / AR     compiler and archiver (default <ARCH>-unknown-cosmo-{cc,ar})
#   BUILD_DIR   scratch directory (default <root>/build/cosmo-lua-<ARCH>)
#   LUA_VERSION vendored Lua version: 5.4 (default) or 5.5
#   LUA_SRC     override the vendored source directory
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"

COSMO="${COSMO:-/opt/cosmo}"
ARCH="${ARCH:-x86_64}"
CC="${COSMO_CC:-$ARCH-unknown-cosmo-cc}"
AR="${COSMO_AR:-$ARCH-unknown-cosmo-ar}"
OUTPUT="${1:-$root/build/cosmo-lua-$ARCH/lua.a}"
BUILD="${BUILD_DIR:-$(dirname "$OUTPUT")}"
LUA_VERSION="${LUA_VERSION:-5.4}"

# CORE_O + LIB_O from the version's src/Makefile, no interpreter, no test
# library. Lua 5.4.3 and Lua 5.5.0 happen to share the exact same object
# list, but the mapping is kept per version so a future divergence is a
# local edit rather than a silent miscompile.
case "$LUA_VERSION" in
  5.4)
    lua_src="${root}/cosmo/third_party/lua"
    sources="
lapi.c lcode.c lctype.c ldebug.c ldo.c ldump.c lfunc.c lgc.c llex.c lmem.c
lobject.c lopcodes.c lparser.c lstate.c lstring.c ltable.c ltm.c lundump.c
lvm.c lzio.c
lauxlib.c lbaselib.c lcorolib.c ldblib.c liolib.c lmathlib.c loadlib.c
loslib.c lstrlib.c ltablib.c lutf8lib.c linit.c
"
    ;;
  5.5)
    lua_src="${root}/cosmo/third_party/lua55"
    sources="
lapi.c lcode.c lctype.c ldebug.c ldo.c ldump.c lfunc.c lgc.c llex.c lmem.c
lobject.c lopcodes.c lparser.c lstate.c lstring.c ltable.c ltm.c lundump.c
lvm.c lzio.c
lauxlib.c lbaselib.c lcorolib.c ldblib.c liolib.c lmathlib.c loadlib.c
loslib.c lstrlib.c ltablib.c lutf8lib.c linit.c
"
    ;;
  *)
    echo "LUA_VERSION inconnue : $LUA_VERSION (attendu 5.4 ou 5.5)" >&2
    exit 1
    ;;
esac
LUA_SRC="${LUA_SRC:-$lua_src}"

# Prefer the toolchain that ships with $COSMO over anything already on PATH
# (a system /opt/cosmo may provide same-named wrappers with a different layout).
[ -x "$COSMO/bin/$CC" ] && CC="$COSMO/bin/$CC"
[ -x "$COSMO/bin/$AR" ] && AR="$COSMO/bin/$AR"
export PATH="$COSMO/bin:$PATH"
command -v "$CC" >/dev/null 2>&1 || { echo "$CC introuvable" >&2; exit 1; }
command -v "$AR" >/dev/null 2>&1 || { echo "$AR introuvable" >&2; exit 1; }
[ -d "$LUA_SRC" ] || { echo "sources Lua introuvables ($LUA_SRC)" >&2; exit 1; }

echo "Lua $LUA_VERSION from $LUA_SRC"
objdir="$BUILD/lua-obj-$LUA_VERSION-$ARCH"
mkdir -p "$objdir"
rm -f "$objdir"/*.o

# -U__COSMOCC__ / -D_COSMO_SOURCE match Cosmopolitan's own lua build (lua.mk
# invokes the raw cross GCC). The explicit -U_FORTIFY_SOURCE / LFS undefs
# guard against glibc-style fortify redirects (__fprintf_chk, fopen64,
# __longjmp_chk) that Cosmopolitan libc does not define; some host shells
# inject -D_FORTIFY_SOURCE, so we pin it off.
CFLAGS="-c -O2 -ffunction-sections -fdata-sections"
CFLAGS="$CFLAGS -U__COSMOCC__ -D_COSMO_SOURCE"
CFLAGS="$CFLAGS -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0 -U__USE_FILE_OFFSET64 -U_FILE_OFFSET_BITS"
CFLAGS="$CFLAGS -I$LUA_SRC"
export CC CFLAGS objdir LUA_SRC

compile_one() {
  name="$1"
  base="${name%.c}"
  "$CC" $CFLAGS -o "$objdir/$base.o" "$LUA_SRC/$name"
}
export -f compile_one

echo "[1/2] compiling Lua objects for $ARCH"
printf '%s\n' $sources | xargs -P "$(nproc)" -n1 bash -c 'compile_one "$1"' _

echo "[2/2] archiving $OUTPUT"
mkdir -p "$(dirname "$OUTPUT")"
rm -f "$OUTPUT"
( cd "$objdir" && "$AR" rc "$OUTPUT" ./*.o )
echo "done: $OUTPUT ($(stat -c %s "$OUTPUT") bytes)"
