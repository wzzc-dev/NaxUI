#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_linux_build
LIBCAIRO="$(naxui_resolve_library libcairo.so.2 NAXUI_LIBCAIRO)"
LIBX11_XCB="$(naxui_resolve_library libX11-xcb.so.1 NAXUI_LIBX11_XCB)"
SOURCE="${1:-$ROOT/examples/native_counter/native_counter.n}"
OUTPUT="${2:-$ROOT/native_counter}"
MULTIWINDOW_OUTPUT="${NAXUI_LINUX_MULTIWINDOW_OUTPUT:-$ROOT/build-linux/multiwindow}"

mkdir -p "$ROOT/native/lib" "$(dirname "$OUTPUT")" "$(dirname "$MULTIWINDOW_OUTPUT")"
GTK_CFLAGS="$(pkg-config --cflags gtk+-3.0 atk 2>/dev/null || true)"
GTK_LIBS="$(pkg-config --libs gtk+-3.0 atk 2>/dev/null || true)"
SHIM_DEFINES=()
A11Y_OBJ=()
LINK_GTK=""
if [[ -n "${GTK_CFLAGS}" && -n "${GTK_LIBS}" ]]; then
    read -r -a GTK_CFLAGS_ARR <<<"${GTK_CFLAGS}"
    SHIM_DEFINES=(-DNAXUI_GTK_A11Y)
    gcc -O2 -fPIC -DNAXUI_GTK_A11Y "${GTK_CFLAGS_ARR[@]}" \
        -c "$ROOT/native/atspi.c" -o "$ROOT/native/atspi.o"
    A11Y_OBJ=("$ROOT/native/atspi.o")
    LINK_GTK=" ${GTK_LIBS}"
fi
gcc -O2 -fPIC "${SHIM_DEFINES[@]}" -c "$ROOT/native/shim.c" -o "$ROOT/native/shim.o"
gcc -O2 -fPIC -c "$ROOT/native/gl.c" -o "$ROOT/native/gl.o"
gcc -O2 -fPIC -c "$ROOT/native/image.c" -o "$ROOT/native/image.o"
gcc -O2 -fPIC -c "$ROOT/native/text.c" -o "$ROOT/native/text.o"
gcc -O2 -fPIC -c "$ROOT/native/platform.c" -o "$ROOT/native/platform.o"
ar rcs "$ROOT/native/lib/libnaxui_native.a" "$ROOT/native/shim.o" \
    "$ROOT/native/gl.o" "$ROOT/native/image.o" "$ROOT/native/text.o" \
    "$ROOT/native/platform.o" \
    "${A11Y_OBJ[@]}"

cd "$ROOT"
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$SOURCE" -o "$OUTPUT" \
  --ld "$NAX_LD" \
  --ldflags "-lc -ldl -lm -lX11 -lxcb $LIBX11_XCB $LIBCAIRO${LINK_GTK} $ROOT/native/lib/libnaxui_native.a -dynamic-linker $NAX_DYNAMIC_LINKER"

echo "== link $(basename "$MULTIWINDOW_OUTPUT") =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$ROOT/examples/multiwindow/multiwindow.n" \
  -o "$MULTIWINDOW_OUTPUT" \
  --ld "$NAX_LD" \
  --ldflags "-lc -ldl -lm -lX11 -lxcb $LIBX11_XCB $LIBCAIRO${LINK_GTK} $ROOT/native/lib/libnaxui_native.a -dynamic-linker $NAX_DYNAMIC_LINKER"
