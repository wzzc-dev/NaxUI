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
MONITOR_OUTPUT="${NAXUI_LINUX_MONITOR_OUTPUT:-$ROOT/build-linux/monitor_probe}"
BUILD_SUPPORT="${NAXUI_BUILD_SUPPORT_BINARIES:-1}"
NATIVE_DIR="${NAXUI_LINUX_NATIVE_DIR:-$ROOT/native/lib}"

mkdir -p "$NATIVE_DIR" "$(dirname "$OUTPUT")"
if [[ "$BUILD_SUPPORT" == "1" ]]; then
    mkdir -p "$(dirname "$MULTIWINDOW_OUTPUT")" \
        "$(dirname "$LIFECYCLE_OUTPUT")" \
        "$(dirname "$MARKDOWN_OUTPUT")" \
        "$(dirname "$MONITOR_OUTPUT")"
fi
GTK_CFLAGS="$(pkg-config --cflags gtk+-3.0 atk 2>/dev/null || true)"
GTK_LIBS="$(pkg-config --libs gtk+-3.0 atk 2>/dev/null || true)"
SHIM_DEFINES=()
A11Y_OBJ=()
LINK_GTK=""
# The pinned Nax compiler has no incremental mode: every `nax build` recompiles
# the whole shared core. CI runs this script several times per job (targets and
# smoke drivers), so unchanged inputs are reused instead of rebuilt; a changed
# NaxUI source or object still forces the dependent targets to relink.
naxui_compile_c() {
    local obj="$1"
    local src="$2"
    shift 2
    if naxui_target_fresh "$obj" "$src"; then
        echo "reused $(basename "$obj") (up to date)"
        return 0
    fi
    echo "compiled $(basename "$obj")"
    gcc "$@" -c "$src" -o "$obj"
}

if [[ -n "${GTK_CFLAGS}" && -n "${GTK_LIBS}" ]]; then
    read -r -a GTK_CFLAGS_ARR <<<"${GTK_CFLAGS}"
    SHIM_DEFINES=(-DNAXUI_GTK_A11Y)
    naxui_compile_c "$NATIVE_DIR/atspi.o" "$ROOT/native/atspi.c" \
        -O2 -fPIC -DNAXUI_GTK_A11Y ${GTK_CFLAGS_ARR[@]+"${GTK_CFLAGS_ARR[@]}"}
    A11Y_OBJ=("$NATIVE_DIR/atspi.o")
    LINK_GTK=" ${GTK_LIBS}"
fi
naxui_compile_c "$NATIVE_DIR/shim.o" "$ROOT/native/shim.c" \
    -O2 -fPIC ${SHIM_DEFINES[@]+"${SHIM_DEFINES[@]}"}
naxui_compile_c "$NATIVE_DIR/gl.o" "$ROOT/native/gl.c" -O2 -fPIC
naxui_compile_c "$NATIVE_DIR/image.o" "$ROOT/native/image.c" -O2 -fPIC
naxui_compile_c "$NATIVE_DIR/text.o" "$ROOT/native/text.c" -O2 -fPIC
naxui_compile_c "$NATIVE_DIR/platform.o" "$ROOT/native/platform.c" -O2 -fPIC
naxui_compile_c "$NATIVE_DIR/diagnostics.o" "$ROOT/native/diagnostics.c" \
    -O2 -fPIC

NATIVE_OBJS=("$NATIVE_DIR/shim.o" "$NATIVE_DIR/gl.o" "$NATIVE_DIR/image.o" \
    "$NATIVE_DIR/text.o" "$NATIVE_DIR/platform.o" "$NATIVE_DIR/diagnostics.o")
NATIVE_LIB="$NATIVE_DIR/libnaxui_native.a"
if ! naxui_target_fresh "$NATIVE_LIB" \
    ${NATIVE_OBJS[@]+"${NATIVE_OBJS[@]}"} ${A11Y_OBJ[@]+"${A11Y_OBJ[@]}"}; then
    ar rcs "$NATIVE_LIB" ${NATIVE_OBJS[@]+"${NATIVE_OBJS[@]}"} \
        ${A11Y_OBJ[@]+"${A11Y_OBJ[@]}"}
else
    echo "reused $(basename "$NATIVE_LIB") (up to date)"
fi

LINK_FLAGS_LINUX="-lc -ldl -lm -lX11 -lxcb $LIBX11_XCB $LIBCAIRO${LINK_GTK} $NATIVE_LIB -dynamic-linker $NAX_DYNAMIC_LINKER"

naxui_link_linux() {
    local target="$1"
    local source="$2"
    if naxui_target_fresh "$target" "$source" "$NATIVE_LIB"; then
        echo "reused $(basename "$target") (up to date)"
        return 0
    fi
    echo "== link $(basename "$target") =="
    NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$source" -o "$target" \
        --ld "$NAX_LD" --ldflags "$LINK_FLAGS_LINUX"
}

cd "$WORKDIR"
naxui_link_linux "$OUTPUT" "$SOURCE"

if [[ "$BUILD_SUPPORT" == "1" ]]; then
    naxui_link_linux "$MULTIWINDOW_OUTPUT" "$ROOT/examples/multiwindow/multiwindow.n"
    naxui_link_linux "$LIFECYCLE_OUTPUT" \
        "$ROOT/examples/desktop_lifecycle/desktop_lifecycle.n"
    naxui_link_linux "$MARKDOWN_OUTPUT" "$ROOT/examples/markdown/native.n"
    naxui_link_linux "$MONITOR_OUTPUT" "$ROOT/examples/monitor_probe/monitor_probe.n"
fi
