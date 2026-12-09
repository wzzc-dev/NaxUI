#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_linux_build

WORKDIR="${NAXUI_PROJECT_DIR:-$ROOT}"
if [[ ! -d "$WORKDIR" ]]; then
    echo "error: NAXUI_PROJECT_DIR does not exist: $WORKDIR" >&2
    exit 2
fi
WORKDIR="$(cd "$WORKDIR" && pwd -P)"

LIBCAIRO="$(naxui_resolve_library libcairo.so.2 NAXUI_LIBCAIRO)"
LIBX11_XCB="$(naxui_resolve_library libX11-xcb.so.1 NAXUI_LIBX11_XCB)"
SOURCE="${1:-$ROOT/examples/native_counter/native_counter.n}"
OUTPUT="${2:-$ROOT/native_counter}"
case "$SOURCE" in
    /*) ;;
    *) SOURCE="$WORKDIR/$SOURCE" ;;
esac
case "$OUTPUT" in
    /*) ;;
    *) OUTPUT="$WORKDIR/$OUTPUT" ;;
esac

MULTIWINDOW_OUTPUT="${NAXUI_LINUX_MULTIWINDOW_OUTPUT:-$ROOT/build-linux/multiwindow}"
LIFECYCLE_OUTPUT="${NAXUI_LINUX_LIFECYCLE_OUTPUT:-$ROOT/build-linux/desktop_lifecycle}"
MARKDOWN_OUTPUT="${NAXUI_LINUX_MARKDOWN_OUTPUT:-$ROOT/build-linux/markdown}"
BUILD_SUPPORT="${NAXUI_BUILD_SUPPORT_BINARIES:-1}"
NATIVE_DIR="${NAXUI_LINUX_NATIVE_DIR:-$ROOT/native/lib}"

mkdir -p "$NATIVE_DIR" "$(dirname "$OUTPUT")"
if [[ "$BUILD_SUPPORT" == "1" ]]; then
    mkdir -p "$(dirname "$MULTIWINDOW_OUTPUT")" \
        "$(dirname "$LIFECYCLE_OUTPUT")" \
        "$(dirname "$MARKDOWN_OUTPUT")"
fi
GTK_CFLAGS="$(pkg-config --cflags gtk+-3.0 atk 2>/dev/null || true)"
GTK_LIBS="$(pkg-config --libs gtk+-3.0 atk 2>/dev/null || true)"
SHIM_DEFINES=()
A11Y_OBJ=()
LINK_GTK=""
if [[ -n "${GTK_CFLAGS}" && -n "${GTK_LIBS}" ]]; then
    read -r -a GTK_CFLAGS_ARR <<<"${GTK_CFLAGS}"
    SHIM_DEFINES=(-DNAXUI_GTK_A11Y)
    gcc -O2 -fPIC -DNAXUI_GTK_A11Y ${GTK_CFLAGS_ARR[@]+"${GTK_CFLAGS_ARR[@]}"} \
        -c "$ROOT/native/atspi.c" -o "$NATIVE_DIR/atspi.o"
    A11Y_OBJ=("$NATIVE_DIR/atspi.o")
    LINK_GTK=" ${GTK_LIBS}"
fi
gcc -O2 -fPIC ${SHIM_DEFINES[@]+"${SHIM_DEFINES[@]}"} \
    -c "$ROOT/native/shim.c" -o "$NATIVE_DIR/shim.o"
gcc -O2 -fPIC -c "$ROOT/native/gl.c" -o "$NATIVE_DIR/gl.o"
gcc -O2 -fPIC -c "$ROOT/native/image.c" -o "$NATIVE_DIR/image.o"
gcc -O2 -fPIC -c "$ROOT/native/text.c" -o "$NATIVE_DIR/text.o"
gcc -O2 -fPIC -c "$ROOT/native/platform.c" -o "$NATIVE_DIR/platform.o"
ar rcs "$NATIVE_DIR/libnaxui_native.a" "$NATIVE_DIR/shim.o" \
    "$NATIVE_DIR/gl.o" "$NATIVE_DIR/image.o" "$NATIVE_DIR/text.o" \
    "$NATIVE_DIR/platform.o" \
    ${A11Y_OBJ[@]+"${A11Y_OBJ[@]}"}

cd "$WORKDIR"
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$SOURCE" -o "$OUTPUT" \
  --ld "$NAX_LD" \
  --ldflags "-lc -ldl -lm -lX11 -lxcb $LIBX11_XCB $LIBCAIRO${LINK_GTK} $NATIVE_DIR/libnaxui_native.a -dynamic-linker $NAX_DYNAMIC_LINKER"

if [[ "$BUILD_SUPPORT" == "1" ]]; then
    echo "== link $(basename "$MULTIWINDOW_OUTPUT") =="
    NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$ROOT/examples/multiwindow/multiwindow.n" \
      -o "$MULTIWINDOW_OUTPUT" \
      --ld "$NAX_LD" \
      --ldflags "-lc -ldl -lm -lX11 -lxcb $LIBX11_XCB $LIBCAIRO${LINK_GTK} $NATIVE_DIR/libnaxui_native.a -dynamic-linker $NAX_DYNAMIC_LINKER"
    echo "== link $(basename "$LIFECYCLE_OUTPUT") =="
    NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$ROOT/examples/desktop_lifecycle/desktop_lifecycle.n" \
      -o "$LIFECYCLE_OUTPUT" \
      --ld "$NAX_LD" \
      --ldflags "-lc -ldl -lm -lX11 -lxcb $LIBX11_XCB $LIBCAIRO${LINK_GTK} $NATIVE_DIR/libnaxui_native.a -dynamic-linker $NAX_DYNAMIC_LINKER"
    echo "== link $(basename "$MARKDOWN_OUTPUT") =="
    NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$ROOT/examples/markdown/native.n" \
      -o "$MARKDOWN_OUTPUT" \
      --ld "$NAX_LD" \
      --ldflags "-lc -ldl -lm -lX11 -lxcb $LIBX11_XCB $LIBCAIRO${LINK_GTK} $NATIVE_DIR/libnaxui_native.a -dynamic-linker $NAX_DYNAMIC_LINKER"
fi
