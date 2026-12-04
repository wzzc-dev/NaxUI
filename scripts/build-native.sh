#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_linux_build
LIBCAIRO="$(naxui_resolve_library libcairo.so.2 NAXUI_LIBCAIRO)"
LIBX11_XCB="$(naxui_resolve_library libX11-xcb.so.1 NAXUI_LIBX11_XCB)"
SOURCE="${1:-$ROOT/examples/native_counter/native_counter.n}"
OUTPUT="${2:-$ROOT/native_counter}"

mkdir -p "$ROOT/native/lib"
gcc -O2 -fPIC -c "$ROOT/native/shim.c" -o "$ROOT/native/shim.o"
gcc -O2 -fPIC -c "$ROOT/native/gl.c" -o "$ROOT/native/gl.o"
gcc -O2 -fPIC -c "$ROOT/native/text.c" -o "$ROOT/native/text.o"
gcc -O2 -fPIC -c "$ROOT/native/platform.c" -o "$ROOT/native/platform.o"
ar rcs "$ROOT/native/lib/libnaxui_native.a" "$ROOT/native/shim.o" "$ROOT/native/gl.o" "$ROOT/native/text.o" "$ROOT/native/platform.o"

cd "$ROOT"
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$SOURCE" -o "$OUTPUT" \
  --ld "$NAX_LD" \
  --ldflags "-lc -ldl -lm -lX11 -lxcb $LIBX11_XCB $LIBCAIRO $ROOT/native/lib/libnaxui_native.a -dynamic-linker $NAX_DYNAMIC_LINKER"
