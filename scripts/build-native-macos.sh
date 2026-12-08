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
BUILD_SUPPORT="${NAXUI_BUILD_SUPPORT_BINARIES:-1}"
COPY_RUN_BINARIES="${NAXUI_COPY_RUN_BINARIES:-1}"

mkdir -p "$OBJ_DIR" "$(dirname "$OUTPUT")"
if [[ "$BUILD_SUPPORT" == "1" ]]; then
    mkdir -p "$(dirname "$SMOKE_OUTPUT")" "$(dirname "$SNAPSHOT_OUTPUT")" \
        "$(dirname "$PROTOCOL_OUTPUT")"
fi

echo "== compile Cocoa backend =="
xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra -Wno-unused-parameter \
    -c "$ROOT/native/macos.m" -o "$OBJ_DIR/macos.o"
xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra -Wno-unused-parameter \
    -DNAXUI_MACOS_TEST_CONTROL \
    -c "$ROOT/native/macos.m" -o "$OBJ_DIR/macos_smoke.o"
xcrun clang -O2 -Wall -Wextra -c "$ROOT/native/glyph_atlas.c" \
    -o "$OBJ_DIR/glyph_atlas.o"
xcrun clang -O2 -Wall -Wextra -c "$ROOT/native/platform.c" \
    -o "$OBJ_DIR/platform.o"

LINK_FLAGS="$OBJ_DIR/macos.o $OBJ_DIR/glyph_atlas.o $OBJ_DIR/platform.o -framework Cocoa -framework Carbon -framework CoreText -framework ImageIO -framework Metal -framework QuartzCore -framework ServiceManagement -framework UserNotifications -lobjc"
SMOKE_LINK_FLAGS="$OBJ_DIR/macos_smoke.o $OBJ_DIR/glyph_atlas.o $OBJ_DIR/platform.o -framework Cocoa -framework Carbon -framework CoreText -framework ImageIO -framework Metal -framework QuartzCore -framework ServiceManagement -framework UserNotifications -lobjc"

cd "$WORKDIR"
echo "== link $(basename "$OUTPUT") =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build --target darwin_arm64 -o "$OUTPUT" \
    --ldflags "$LINK_FLAGS" "$SOURCE"

if [[ "$BUILD_SUPPORT" == "1" ]]; then
    echo "== link $(basename "$SMOKE_OUTPUT") =="
    NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build --target darwin_arm64 -o "$SMOKE_OUTPUT" \
        --ldflags "$SMOKE_LINK_FLAGS" "$SOURCE"

    echo "== link $(basename "$SNAPSHOT_OUTPUT") =="
    NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build --target darwin_arm64 -o "$SNAPSHOT_OUTPUT" \
        --ldflags "$LINK_FLAGS" "$ROOT/tests/macos_snapshot/macos_snapshot.n"

    echo "== link $(basename "$PROTOCOL_OUTPUT") =="
    NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build --target darwin_arm64 -o "$PROTOCOL_OUTPUT" \
        --ldflags "$LINK_FLAGS" "$ROOT/tests/macos_protocols/macos_protocols.n"

    if [[ "$COPY_RUN_BINARIES" == "1" ]]; then
        mkdir -p "$ROOT/build-macos/run"
        cp "$OUTPUT" "$ROOT/build-macos/run/$(basename "$OUTPUT")"
        cp "$SMOKE_OUTPUT" "$ROOT/build-macos/run/$(basename "$SMOKE_OUTPUT")"
        cp "$PROTOCOL_OUTPUT" "$ROOT/build-macos/run/$(basename "$PROTOCOL_OUTPUT")"
    fi

    file "$OUTPUT" "$SMOKE_OUTPUT" "$SNAPSHOT_OUTPUT" "$PROTOCOL_OUTPUT"
else
    file "$OUTPUT"
fi

strings "$OUTPUT" | grep -F "macos-cocoa-metal-coregraphics" >/dev/null
strings "$OUTPUT" | grep -F "RENDER backend=metal first-frame=1" >/dev/null
echo "built $(basename "$OUTPUT") ($(stat -f%z "$OUTPUT") bytes)"
if [[ "$BUILD_SUPPORT" == "1" ]]; then
    echo "built $(basename "$SMOKE_OUTPUT") ($(stat -f%z "$SMOKE_OUTPUT") bytes)"
    echo "built $(basename "$SNAPSHOT_OUTPUT") ($(stat -f%z "$SNAPSHOT_OUTPUT") bytes)"
    echo "built $(basename "$PROTOCOL_OUTPUT") ($(stat -f%z "$PROTOCOL_OUTPUT") bytes)"
fi
