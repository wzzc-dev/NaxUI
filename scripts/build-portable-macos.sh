#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_macos_build

SOURCE="${1:-$ROOT/examples/native_counter/native_counter.n}"
OUTPUT="${2:-$ROOT/build-macos/native_counter_portable}"
OBJ_DIR="$ROOT/build-macos/obj"

mkdir -p "$OBJ_DIR" "$(dirname "$OUTPUT")"
xcrun clang -O2 -Wall -Wextra -DNAXUI_PORTABLE -c "$ROOT/native/portable.c" \
    -o "$OBJ_DIR/portable.o"
xcrun clang -O2 -Wall -Wextra -DNAXUI_PORTABLE -c "$ROOT/native/platform.c" \
    -o "$OBJ_DIR/platform_portable.o"

cd "$ROOT"
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build --target darwin_arm64 -o "$OUTPUT" \
    --ldflags "$OBJ_DIR/portable.o $OBJ_DIR/platform_portable.o" "$SOURCE"

file "$OUTPUT"
echo "built $(basename "$OUTPUT") ($(stat -f%z "$OUTPUT") bytes)"
