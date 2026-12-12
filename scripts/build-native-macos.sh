#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_macos_build

WORKDIR="${NAXUI_PROJECT_DIR:-$ROOT}"
if [[ ! -d "$WORKDIR" ]]; then
    echo "error: NAXUI_PROJECT_DIR does not exist: $WORKDIR" >&2
    exit 2
fi
WORKDIR="$(cd "$WORKDIR" && pwd -P)"

SOURCE="${1:-$ROOT/examples/native_counter/native_counter.n}"
OUTPUT="${2:-$ROOT/build-macos/native_counter}"
case "$SOURCE" in
    /*) ;;
    *) SOURCE="$WORKDIR/$SOURCE" ;;
esac
case "$OUTPUT" in
    /*) ;;
    *) OUTPUT="$WORKDIR/$OUTPUT" ;;
esac

SMOKE_OUTPUT="${NAXUI_MACOS_SMOKE_OUTPUT:-$ROOT/build-macos/native_counter_smoke}"
SNAPSHOT_OUTPUT="${NAXUI_MACOS_SNAPSHOT_OUTPUT:-$ROOT/build-macos/macos_snapshot}"
PROTOCOL_OUTPUT="${NAXUI_MACOS_PROTOCOLS_OUTPUT:-$ROOT/build-macos/macos_protocols}"
OBJ_DIR="${NAXUI_MACOS_OBJ_DIR:-$ROOT/build-macos/obj}"
# NAXUI_BUILD_SUPPORT_BINARIES controls the per-target smoke driver;
# NAXUI_BUILD_SHARED_BINARIES controls the snapshot/protocol drivers that are
# shared by every target. CI turns the shared half off in jobs that only build
# examples, so they do not pay for binaries they never use.
BUILD_SUPPORT="${NAXUI_BUILD_SUPPORT_BINARIES:-1}"
BUILD_SHARED="${NAXUI_BUILD_SHARED_BINARIES:-1}"
COPY_RUN_BINARIES="${NAXUI_COPY_RUN_BINARIES:-1}"

mkdir -p "$OBJ_DIR" "$(dirname "$OUTPUT")"
if [[ "$BUILD_SUPPORT" == "1" ]]; then
    mkdir -p "$(dirname "$SMOKE_OUTPUT")"
fi
if [[ "$BUILD_SHARED" == "1" ]]; then
    mkdir -p "$(dirname "$SNAPSHOT_OUTPUT")" "$(dirname "$PROTOCOL_OUTPUT")"
fi

# The pinned Nax compiler has no incremental mode: every `nax build` recompiles
# the whole shared core. CI calls this script once per target, so the Cocoa
# objects and the shared snapshot/protocol binaries are compiled once per run
# and reused, and each call only pays for targets whose inputs moved.
naxui_compile_cocoa() {
    local obj="$1"
    local src="$2"
    shift 2
    if naxui_target_fresh "$obj" "$src"; then
        echo "reused $(basename "$obj") (up to date)"
        return 0
    fi
    echo "compiled $(basename "$obj")"
    xcrun clang "$@" -c "$src" -o "$obj"
}

naxui_link_macos() {
    local target="$1"
    local source="$2"
    local ldflags="$3"
    shift 3
    if naxui_target_fresh "$target" "$source" "$@"; then
        echo "reused $(basename "$target") (up to date)"
        return 0
    fi
    echo "== link $(basename "$target") =="
    NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build --target darwin_arm64 -o "$target" \
        --ldflags "$ldflags" "$source"
}

echo "== compile Cocoa backend =="
naxui_compile_cocoa "$OBJ_DIR/macos.o" "$ROOT/native/macos.m" \
    -fobjc-arc -fblocks -O2 -Wall -Wextra -Wno-unused-parameter
naxui_compile_cocoa "$OBJ_DIR/glyph_atlas.o" "$ROOT/native/glyph_atlas.c" \
    -O2 -Wall -Wextra
naxui_compile_cocoa "$OBJ_DIR/platform.o" "$ROOT/native/platform.c" \
    -O2 -Wall -Wextra
naxui_compile_cocoa "$OBJ_DIR/diagnostics.o" "$ROOT/native/diagnostics.c" \
    -O2 -Wall -Wextra

LINK_FLAGS="$OBJ_DIR/macos.o $OBJ_DIR/glyph_atlas.o $OBJ_DIR/platform.o $OBJ_DIR/diagnostics.o -framework Cocoa -framework Carbon -framework CoreText -framework ImageIO -framework Metal -framework QuartzCore -framework ServiceManagement -framework UserNotifications -lobjc"
SMOKE_LINK_FLAGS="$OBJ_DIR/macos_smoke.o $OBJ_DIR/glyph_atlas.o $OBJ_DIR/platform.o $OBJ_DIR/diagnostics.o -framework Cocoa -framework Carbon -framework CoreText -framework ImageIO -framework Metal -framework QuartzCore -framework ServiceManagement -framework UserNotifications -lobjc"
COCOA_OBJS=("$OBJ_DIR/macos.o" "$OBJ_DIR/glyph_atlas.o" "$OBJ_DIR/platform.o" "$OBJ_DIR/diagnostics.o")
SMOKE_OBJS=()
if [[ "$BUILD_SUPPORT" == "1" ]]; then
    naxui_compile_cocoa "$OBJ_DIR/macos_smoke.o" "$ROOT/native/macos.m" \
        -fobjc-arc -fblocks -O2 -Wall -Wextra -Wno-unused-parameter \
        -DNAXUI_MACOS_TEST_CONTROL
    SMOKE_OBJS=("$OBJ_DIR/macos_smoke.o" "$OBJ_DIR/glyph_atlas.o" "$OBJ_DIR/platform.o" "$OBJ_DIR/diagnostics.o")
fi

cd "$WORKDIR"
naxui_link_macos "$OUTPUT" "$SOURCE" "$LINK_FLAGS" \
    ${COCOA_OBJS[@]+"${COCOA_OBJS[@]}"}

if [[ "$BUILD_SUPPORT" == "1" ]]; then
    naxui_link_macos "$SMOKE_OUTPUT" "$SOURCE" "$SMOKE_LINK_FLAGS" \
        ${SMOKE_OBJS[@]+"${SMOKE_OBJS[@]}"}
fi

if [[ "$BUILD_SHARED" == "1" ]]; then
    naxui_link_macos "$SNAPSHOT_OUTPUT" \
        "$ROOT/tests/macos_snapshot/macos_snapshot.n" "$LINK_FLAGS" \
        ${COCOA_OBJS[@]+"${COCOA_OBJS[@]}"}

    naxui_link_macos "$PROTOCOL_OUTPUT" \
        "$ROOT/tests/macos_protocols/macos_protocols.n" "$LINK_FLAGS" \
        ${COCOA_OBJS[@]+"${COCOA_OBJS[@]}"}
fi

if [[ "$COPY_RUN_BINARIES" == "1" ]]; then
    mkdir -p "$ROOT/build-macos/run"
    cp "$OUTPUT" "$ROOT/build-macos/run/$(basename "$OUTPUT")"
    if [[ "$BUILD_SUPPORT" == "1" ]]; then
        cp "$SMOKE_OUTPUT" "$ROOT/build-macos/run/$(basename "$SMOKE_OUTPUT")"
    fi
    if [[ "$BUILD_SHARED" == "1" ]]; then
        cp "$PROTOCOL_OUTPUT" "$ROOT/build-macos/run/$(basename "$PROTOCOL_OUTPUT")"
    fi
fi

strings "$OUTPUT" | grep -F "macos-cocoa-metal-coregraphics" >/dev/null
strings "$OUTPUT" | grep -F "RENDER backend=metal first-frame=1" >/dev/null
file "$OUTPUT"
echo "ready $(basename "$OUTPUT") ($(stat -f%z "$OUTPUT") bytes)"
if [[ "$BUILD_SUPPORT" == "1" ]]; then
    file "$SMOKE_OUTPUT"
    echo "ready $(basename "$SMOKE_OUTPUT") ($(stat -f%z "$SMOKE_OUTPUT") bytes)"
fi
if [[ "$BUILD_SHARED" == "1" ]]; then
    file "$SNAPSHOT_OUTPUT" "$PROTOCOL_OUTPUT"
    echo "ready $(basename "$SNAPSHOT_OUTPUT") ($(stat -f%z "$SNAPSHOT_OUTPUT") bytes)"
    echo "ready $(basename "$PROTOCOL_OUTPUT") ($(stat -f%z "$PROTOCOL_OUTPUT") bytes)"
fi
