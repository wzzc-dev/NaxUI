#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_linux_build
SOURCE="${1:-$ROOT/examples/native_counter/native_counter.n}"
OUTPUT="${2:-$ROOT/native_counter_portable}"

mkdir -p "$ROOT/native/lib"
gcc -O2 -fPIC -DNAXUI_PORTABLE -c "$ROOT/native/portable.c" -o "$ROOT/native/portable.o"
gcc -O2 -fPIC -DNAXUI_PORTABLE -c "$ROOT/native/platform.c" -o "$ROOT/native/platform.o"
ar rcs "$ROOT/native/lib/libnaxui_portable.a" "$ROOT/native/portable.o" "$ROOT/native/platform.o"

cd "$ROOT"
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$SOURCE" -o "$OUTPUT" \
  --ld "$NAX_LD" \
  --ldflags "-lc -lm $ROOT/native/lib/libnaxui_portable.a -dynamic-linker $NAX_DYNAMIC_LINKER"
