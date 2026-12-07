#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/svg_smoke}"
if [[ "$BIN" != /* ]]; then
    BIN="$ROOT/$BIN"
fi
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/svg}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI SVG}"
SCREENSHOT="${NAXUI_SVG_SCREENSHOT:-$ROOT/docs/screenshots/readme/native-svg.png}"
GEOMETRY_LOG="${NAXUI_SVG_GEOMETRY_LOG:-$ROOT/build-macos/native-svg-geometry.log}"
RASTER_LOG="${NAXUI_SVG_RASTER_LOG:-$ROOT/build-macos/native-svg-raster.log}"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS SVG smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: SVG smoke binary not found at $BIN" >&2
    echo "       build examples/svg/svg.n with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
    exit 2
fi
for tool in screencapture sips xcrun python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS SVG smoke test" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR" "$(dirname "$SCREENSHOT")" "$(dirname "$GEOMETRY_LOG")" "$(dirname "$RASTER_LOG")"
CONTROL="$OUTDIR/controls.txt"
LOG="$OUTDIR/app.log"
WCTL="$OUTDIR/macos_window_ctl"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
: > "$CONTROL"
: > "$LOG"

echo "== compile Cocoa window probe =="
xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
    "$ROOT/tests/smoke/macos_window_ctl.m" \
    -framework Cocoa -framework CoreGraphics -o "$WCTL"

cleanup() {
    if [[ -n "${APP_PID:-}" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

fail() {
    echo "FAIL $*" >&2
    echo "---- app.log ----" >&2
    cat "$LOG" >&2
    exit 1
}

wait_log() {
    local pattern="$1"
    local timeout="${2:-15}"
    local limit=$((timeout * 10))
    for ((i = 0; i < limit; i += 1)); do
        if grep -Fq "$pattern" "$LOG"; then
            return 0
        fi
        if [[ -n "${APP_PID:-}" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
            fail "app exited while waiting for: $pattern"
        fi
        sleep 0.1
    done
    fail "timed out waiting for: $pattern"
}

echo "== launch real Cocoa SVG window =="
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_CONTROL_FILE="$CONTROL" "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!

wait_log "macOS window id=" 20
COCOA_WINDOW_ID="$(sed -n 's/.*cocoa-window=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
if [[ -z "$COCOA_WINDOW_ID" ]]; then
    fail "backend did not report a cocoa window id"
fi
wait_log "RENDER backend=" 20
RENDER_LINE="$(grep '^RENDER backend=' "$LOG" | tail -n 1)"
if [[ "$RENDER_LINE" != *"backend=metal first-frame=1"* &&
      "${NAXUI_SMOKE_ALLOW_COREGRAPHICS:-0}" != "1" ]]; then
    fail "no drawable first frame: $RENDER_LINE"
fi
if ! "$WCTL" activate "$APP_PID" >/dev/null; then
    fail "could not activate the SVG smoke application"
fi
WINDOW_LINE="$("$WCTL" find "$APP_PID" "$TITLE")"
if [[ "$WINDOW_LINE" != *"onscreen=1"* ]]; then
    fail "CGWindowList did not find an on-screen window: $WINDOW_LINE"
fi
echo "PASS render $RENDER_LINE"

printf 'state initial\n' >> "$CONTROL"
wait_log "SMOKE state label=initial" 20
STATE_LINE="$(grep -F 'SMOKE state label=initial' "$LOG" | tail -n 1)"

printf 'a11y initial\n' >> "$CONTROL"
wait_log "SMOKE a11y label=initial json=" 20
A11Y_JSON="$(sed -n 's/^SMOKE a11y label=initial json=//p' "$LOG" | tail -n 1)"
printf '%s\n' "$A11Y_JSON" > "$GEOMETRY_LOG"
"$PYTHON" - "$A11Y_JSON" <<'PY' >> "$GEOMETRY_LOG"
import json
import sys

root = json.loads(sys.argv[1])
images = []
targets = {"SVG hero composition", "Badge SVG", "Orbit SVG"}

def walk(node):
    if node.get("label") in targets:
        images.append({
            "role": node.get("role", ""),
            "label": node.get("label", ""),
            "x": node.get("x"),
            "y": node.get("y"),
            "w": node.get("w"),
            "h": node.get("h"),
        })
    for child in node.get("children", []):
        walk(child)

walk(root)
print("A11Y_IMAGE_COUNT=" + str(len(images)))
print("A11Y_RECTS=" + json.dumps(images, separators=(",", ":")))
if len(images) != 3 or any(not item["w"] or not item["h"] for item in images):
    raise SystemExit("missing positive SVG image geometry")
PY
if ! grep -q '^A11Y_IMAGE_COUNT=3$' "$GEOMETRY_LOG"; then
    fail "expected three role=img SVG nodes in the accessibility tree"
fi

screencapture -x -o -l "$COCOA_WINDOW_ID" "$SCREENSHOT"
if [[ "$(stat -f%z "$SCREENSHOT")" -lt 10000 ]]; then
    fail "Aqua screenshot is too small"
fi
if ! file "$SCREENSHOT" | grep -q 'PNG image data'; then
    fail "Aqua screenshot is not a PNG"
fi

BMP="$OUTDIR/native-svg-aqua.bmp"
sips -s format bmp "$SCREENSHOT" --out "$BMP" >/dev/null
"$PYTHON" "$STATS" "$BMP" > "$RASTER_LOG"
colors="$(awk -F= '/^colors=/{print $2}' "$RASTER_LOG")"
hash="$(awk -F= '/^sha256=/{print $2}' "$RASTER_LOG")"
if [[ -z "$colors" || "$colors" -lt 24 ]]; then
    fail "Aqua raster is visually flat: colors=${colors:-unknown}"
fi
cp "$SCREENSHOT" "$ROOT/build-macos/native-svg-aqua.png"
printf 'SOURCE=%s\nTITLE=%s\nSTATE=%s\n' "$SCREENSHOT" "$TITLE" "$STATE_LINE" >> "$RASTER_LOG"
echo "PASS Aqua screenshot $SCREENSHOT colors=$colors hash=$hash"
echo "PASS geometry log $GEOMETRY_LOG"
echo "PASS raster log $RASTER_LOG"
