#!/usr/bin/env bash
# Build a "fat" dhtdns APE containing both an x86_64 and an aarch64 build,
# merged by apelink (see Cosmopolitan's README, "AMD64 + ARM64 fat APE").
#
# Usage: cosmo/build-fat.sh [OUTPUT]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

COSMO="${COSMO:-/opt/cosmo}"
OUTPUT="${1:-$root/dhtdns-fat.com}"
BUILD="${BUILD_DIR:-$root/build/cosmo-fat}"
APELINK="${APELINK:-$COSMO/bin/apelink}"

if ! command -v "$APELINK" >/dev/null 2>&1 && [ -x "$COSMO/bin/apelink" ]; then
  export PATH="$COSMO/bin:$PATH"
fi
command -v "$APELINK" >/dev/null 2>&1 || { echo "apelink introuvable ($APELINK)" >&2; exit 1; }

mkdir -p "$BUILD"

echo "[1/3] building x86_64 ELF"
COSMO="$COSMO" BUILD_DIR="$BUILD/x86_64" \
  bash "$root/cosmo/build.sh" "$BUILD/x86_64/dhtdns.com"
x86_elf="$BUILD/x86_64/dhtdns.com.dbg"

echo "[2/3] building aarch64 ELF + APE"
COSMO="$COSMO" BUILD_DIR="$BUILD/aarch64" \
  bash "$root/cosmo/build-aarch64.sh" "$BUILD/aarch64/dhtdns-aarch64.com"
aarch64_elf="$BUILD/aarch64/dhtdns-aarch64.elf"

echo "[3/3] merging into fat APE: $OUTPUT"
"$APELINK" -o "$OUTPUT" "$x86_elf" "$aarch64_elf"
echo "done: $OUTPUT ($(stat -c %s "$OUTPUT") bytes)"
