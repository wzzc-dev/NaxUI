#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_linux_build
LIBCAIRO="$(naxui_resolve_library libcairo.so.2 NAXUI_LIBCAIRO)"
SOURCE="${1:-$ROOT/examples/gpu_snapshot/gpu_snapshot.n}"
OUTPUT="${2:-$ROOT/gpu_snapshot}"

mkdir -p "$ROOT/gpu/lib"
gcc -O2 -fPIC -c "$ROOT/gpu/shim.c" -o "$ROOT/gpu/shim.o"
gcc -O2 -fPIC -c "$ROOT/native/image.c" -o "$ROOT/gpu/image.o"
gcc -O2 -fPIC -c "$ROOT/native/text.c" -o "$ROOT/gpu/text.o"
ar rcs "$ROOT/gpu/lib/libnaxui_gpu.a" "$ROOT/gpu/shim.o" "$ROOT/gpu/image.o" \
    "$ROOT/gpu/text.o"

cd "$ROOT"
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$SOURCE" -o "$OUTPUT" \
  --ld "$NAX_LD" \
  --ldflags "-lc -ldl -lm $LIBCAIRO $ROOT/gpu/lib/libnaxui_gpu.a -dynamic-linker $NAX_DYNAMIC_LINKER"
