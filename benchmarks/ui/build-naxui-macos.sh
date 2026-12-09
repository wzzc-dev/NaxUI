#!/usr/bin/env bash
set -euo pipefail

ROOT="${NAXUI_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
OUTPUT="${1:?pass the output executable path}"
NATIVE_SOURCE="${2:-$ROOT/benchmarks/ui/naxui-frames.m}"
OBJ_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-ui-bench.XXXXXX")"
trap 'rm -rf "$OBJ_DIR"' EXIT

source "$ROOT/scripts/lib.sh"
naxui_init_macos_build

mkdir -p "$(dirname "$OUTPUT")"

xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra -Wno-unused-parameter \
    -I "$ROOT/benchmarks/ui" -c "$NATIVE_SOURCE" -o "$OBJ_DIR/macos.o"
xcrun clang -O2 -Wall -Wextra -c "$ROOT/native/glyph_atlas.c" \
    -o "$OBJ_DIR/glyph_atlas.o"
xcrun clang -O2 -Wall -Wextra -c "$ROOT/native/platform.c" \
    -o "$OBJ_DIR/platform.o"

LINK_FLAGS="$OBJ_DIR/macos.o $OBJ_DIR/glyph_atlas.o $OBJ_DIR/platform.o -framework Cocoa -framework Carbon -framework CoreText -framework ImageIO -framework Metal -framework QuartzCore -framework ServiceManagement -framework UserNotifications -lobjc"
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build --target darwin_arm64 \
	-o "$OUTPUT" --ldflags "$LINK_FLAGS" "$ROOT/benchmarks/ui/ui.n"
STRIPPED_OUTPUT="$OUTPUT.stripped"
if cp "$OUTPUT" "$STRIPPED_OUTPUT" && strip -x "$STRIPPED_OUTPUT" >/dev/null 2>&1; then
    mv "$STRIPPED_OUTPUT" "$OUTPUT"
else
    rm -f "$STRIPPED_OUTPUT"
    printf 'Apple strip could not process the Nax Mach-O output. The benchmark will use the release binary as linked.\n' >&2
fi

file "$OUTPUT"
stat -f 'NaxUI benchmark binary size %z bytes' "$OUTPUT"
