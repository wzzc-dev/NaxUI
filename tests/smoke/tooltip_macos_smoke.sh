#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/tooltip_smoke}"
if [[ "$BIN" != /* ]]; then
    BIN="$ROOT/$BIN"
fi
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/tooltip}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Tooltip}"
SCREENSHOT="${NAXUI_TOOLTIP_SCREENSHOT:-$ROOT/docs/screenshots/readme/native-tooltip.png}"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS tooltip smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: tooltip smoke binary not found at $BIN" >&2
    echo "       build examples/tooltip/native.n with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
    exit 2
fi
for tool in screencapture sips xcrun python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS tooltip smoke test" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR" "$(dirname "$SCREENSHOT")"
CONTROL="$OUTDIR/controls.txt"
LOG="$OUTDIR/app.log"
WCTL="$OUTDIR/macos_window_ctl"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
A11Y_QUERY="$ROOT/tests/smoke/macos_a11y_query.py"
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

log_count() {
    grep -Fc "$1" "$LOG" 2>/dev/null || true
}

wait_log_count() {
    local pattern="$1"
    local expected="$2"
    local timeout="${3:-15}"
    local limit=$((timeout * 10))
    for ((i = 0; i < limit; i += 1)); do
        if [[ "$(log_count "$pattern")" -ge "$expected" ]]; then
            return 0
        fi
        if [[ -n "${APP_PID:-}" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
            fail "app exited while waiting for: $pattern"
        fi
        sleep 0.1
    done
    fail "timed out waiting for: $pattern (count < $expected)"
}

CONTROL_SEQ=0
control() {
    CONTROL_SEQ=$((CONTROL_SEQ + 1))
    printf '%s\n' "$*" >> "$CONTROL"
    wait_log_count "SMOKE action=" "$CONTROL_SEQ"
}

state_line() {
    grep -F "SMOKE state label=$1" "$LOG" | tail -n 1
}

state_field() {
    sed -n "s/.*$1=\\([^ ]*\\).*/\\1/p" <<<"$2"
}

bounds_of() {
    local role="$1"
    local label="$2"
    printf '%s' "$A11Y_JSON" | "$PYTHON" "$A11Y_QUERY" bounds "$role" "$label"
}

field_of() {
    sed -n "s/.* $1=\\([^ ]*\\).*/\\1/p" <<<"$2"
}

shot_stats() {
    local png="$1"
    local tag="$2"
    local bmp="$OUTDIR/$tag.bmp"
    local stats_file="$OUTDIR/$tag.stats.txt"
    local bytes width height colors hash

    bytes="$(stat -f%z "$png")"
    if [[ "$bytes" -lt 10000 ]]; then
        fail "$tag screenshot is too small: $bytes bytes"
    fi
    if ! file "$png" | grep -q 'PNG image data'; then
        fail "$tag screenshot is not a PNG"
    fi
    width="$(sips -g pixelWidth "$png" | awk '/pixelWidth/{print $2}')"
    height="$(sips -g pixelHeight "$png" | awk '/pixelHeight/{print $2}')"
    if [[ -z "$width" || -z "$height" ]]; then
        fail "$tag screenshot dimensions are unknown"
    fi
    sips -s format bmp "$png" --out "$bmp" >/dev/null
    "$PYTHON" "$STATS" "$bmp" > "$stats_file"
    colors="$(awk -F= '/^colors=/{print $2}' "$stats_file")"
    hash="$(awk -F= '/^sha256=/{print $2}' "$stats_file")"
    if [[ -z "$colors" || "$colors" -lt 20 ]]; then
        fail "$tag screenshot is visually flat: colors=${colors:-unknown}"
    fi
    printf 'bytes=%s width=%s height=%s colors=%s hash=%s\n' \
        "$bytes" "$width" "$height" "$colors" "$hash"
}

echo "== launch real Cocoa window =="
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_CONTROL_FILE="$CONTROL" "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!

wait_log_count "macOS window id=" 1 20
WINDOW_ID="$(sed -n 's/.*macOS window id=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
if [[ -z "$WINDOW_ID" ]]; then
    fail "backend did not report a window id"
fi
COCOA_WINDOW_ID="$(sed -n 's/.*cocoa-window=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
if [[ -z "$COCOA_WINDOW_ID" ]]; then
    fail "backend did not report a cocoa window id"
fi
wait_log_count "RENDER backend=" 1 20
RENDER_LINE="$(grep '^RENDER backend=' "$LOG" | tail -n 1)"
if [[ "$RENDER_LINE" == *"backend=metal first-frame=1"* ]]; then
    RENDER_EXPECTED="metal"
elif [[ "${NAXUI_SMOKE_ALLOW_COREGRAPHICS:-0}" == "1" &&
        "$RENDER_LINE" == *"backend=coregraphics"* ]]; then
    RENDER_EXPECTED="coregraphics"
else
    fail "no drawable first frame: $RENDER_LINE"
fi
echo "PASS render $RENDER_LINE"
if ! "$WCTL" activate "$APP_PID" >/dev/null; then
    fail "could not activate the smoke application"
fi

WINDOW_LINE="$("$WCTL" find "$APP_PID" "$TITLE")"
WINDOW_FOUND="$(state_field window "$WINDOW_LINE")"
WINDOW_ONSCREEN="$(state_field onscreen "$WINDOW_LINE")"
if [[ "$WINDOW_FOUND" != "$COCOA_WINDOW_ID" || "$WINDOW_ONSCREEN" != "1" ]]; then
    fail "CGWindowList did not find the on-screen window: $WINDOW_LINE"
fi
echo "PASS window id=$WINDOW_ID cocoa-window=$COCOA_WINDOW_ID onscreen=1 $WINDOW_LINE"

printf 'state initial\n' >> "$CONTROL"
wait_log_count "SMOKE state label=initial" 1
INITIAL_STATE="$(state_line initial)"
CONTENT_SIZE="$(state_field content "$INITIAL_STATE")"
CONTENT_W="${CONTENT_SIZE%x*}"
CONTENT_H="${CONTENT_SIZE#*x}"
SCALE="$(state_field scale "$INITIAL_STATE")"
INITIAL_RENDER="$(state_field render "$INITIAL_STATE")"
if [[ "$CONTENT_W" != "660" || "$CONTENT_H" != "560" ]]; then
    fail "initial content ${CONTENT_SIZE}, expected 660x560"
fi
if [[ "$SCALE" -lt 1 ]]; then
    fail "invalid backing scale $SCALE"
fi
if [[ "$INITIAL_RENDER" != "$RENDER_EXPECTED" ]]; then
    fail "initial present backend '$INITIAL_RENDER', expected '$RENDER_EXPECTED'"
fi
echo "PASS initial state $INITIAL_STATE"

printf 'a11y initial\n' >> "$CONTROL"
wait_log_count "SMOKE a11y label=initial json=" 1
A11Y_JSON="$(sed -n 's/^SMOKE a11y label=initial json=//p' "$LOG" | tail -n 1)"

read -r BUTTON_X BUTTON_Y BUTTON_W BUTTON_H <<<"$(bounds_of button 'Hover for tooltip')"
read -r INPUT_X INPUT_Y INPUT_W INPUT_H <<<"$(bounds_of textbox 'Name')"
read -r CLIPPED_X CLIPPED_Y CLIPPED_W CLIPPED_H <<<"$(bounds_of button 'Clipped row')"
read -r EDGE_X EDGE_Y EDGE_W EDGE_H <<<"$(bounds_of button 'Viewport edge trigger')"
for dimensions in \
    "$BUTTON_W $BUTTON_H" "$INPUT_W $INPUT_H" \
    "$CLIPPED_W $CLIPPED_H" "$EDGE_W $EDGE_H"; do
    set -- $dimensions
    if [[ "$1" -le 0 || "$2" -le 0 ]]; then
        fail "accessibility bounds are empty: $dimensions"
    fi
done
BUTTON_CX=$((BUTTON_X + BUTTON_W / 2))
BUTTON_CY=$((BUTTON_Y + BUTTON_H / 2))
INPUT_CX=$((INPUT_X + INPUT_W / 2))
INPUT_CY=$((INPUT_Y + INPUT_H / 2))
CLIPPED_CX=$((CLIPPED_X + CLIPPED_W / 2))
CLIPPED_CY=$((CLIPPED_Y + CLIPPED_H / 2))
EDGE_CX=$((EDGE_X + EDGE_W / 2))
EDGE_CY=$((EDGE_Y + EDGE_H / 2))

screencapture -x -o -l "$COCOA_WINDOW_ID" "$OUTDIR/initial.png"
INITIAL_SHOT="$(shot_stats "$OUTDIR/initial.png" initial)"
INITIAL_SHOT_W="$(state_field width "$INITIAL_SHOT")"
INITIAL_SHOT_H="$(state_field height "$INITIAL_SHOT")"
INITIAL_SHOT_HASH="$(state_field hash "$INITIAL_SHOT")"
if [[ "$INITIAL_SHOT_W" != "$((CONTENT_W * SCALE))" ]]; then
    fail "initial screenshot width $INITIAL_SHOT_W, expected $((CONTENT_W * SCALE))"
fi
if [[ "$INITIAL_SHOT_H" -le "$((CONTENT_H * SCALE))" ]]; then
    fail "initial screenshot lacks window chrome: $INITIAL_SHOT_H"
fi
echo "PASS real window screenshot $INITIAL_SHOT"

control "move $BUTTON_CX $BUTTON_CY"
wait_log_count "[NaxUI] tooltip event=show path=0.0.2.1.0" 1
GEOMETRY_BELOW="$(grep '^\[NaxUI\] tooltip geometry path=0.0.2.1.0' "$LOG" |
    tail -n 1)"
if [[ "$GEOMETRY_BELOW" != *"placement=below"* ]]; then
    fail "button tooltip did not render below the trigger: $GEOMETRY_BELOW"
fi
echo "PASS button tooltip $GEOMETRY_BELOW"

screencapture -x -o -l "$COCOA_WINDOW_ID" "$SCREENSHOT"
FINAL_SHOT="$(shot_stats "$SCREENSHOT" native-tooltip)"
FINAL_SHOT_W="$(state_field width "$FINAL_SHOT")"
FINAL_SHOT_H="$(state_field height "$FINAL_SHOT")"
FINAL_SHOT_HASH="$(state_field hash "$FINAL_SHOT")"
if [[ "$FINAL_SHOT_W" != "$INITIAL_SHOT_W" || "$FINAL_SHOT_H" != "$INITIAL_SHOT_H" ]]; then
    fail "tooltip screenshot dimensions changed: $FINAL_SHOT"
fi
if [[ "$FINAL_SHOT_HASH" == "$INITIAL_SHOT_HASH" ]]; then
    fail "tooltip screenshot did not change after hover"
fi
echo "PASS native tooltip screenshot $SCREENSHOT $FINAL_SHOT"

control "leave"
wait_log_count "[NaxUI] tooltip event=hide path=0.0.2.1.0" 1
echo "PASS pointer leave hid the tooltip"

control "move $CLIPPED_CX $CLIPPED_CY"
sleep 0.8
if [[ "$(log_count "[NaxUI] tooltip event=show path=0.0.3.2.0")" != "0" ]]; then
    fail "fully clipped trigger showed a tooltip"
fi
echo "PASS fully clipped trigger stayed hidden"

control "move $INPUT_CX $INPUT_CY"
wait_log_count "[NaxUI] tooltip event=show path=0.0.2.1.1" 1
control "scroll $INPUT_CX $INPUT_CY 40"
wait_log_count "[NaxUI] tooltip event=hide path=0.0.2.1.1" 1
echo "PASS scroll hid the input tooltip"

control "move $EDGE_CX $EDGE_CY"
wait_log_count "[NaxUI] tooltip event=show path=0.1.0.1" 1
GEOMETRY_ABOVE="$(grep '^\[NaxUI\] tooltip geometry path=0.1.0.1' "$LOG" |
    tail -n 1)"
if [[ "$GEOMETRY_ABOVE" != *"placement=above"* ]]; then
    fail "edge tooltip did not flip above: $GEOMETRY_ABOVE"
fi
TIP_X="$(field_of x "$GEOMETRY_ABOVE")"
TIP_Y="$(field_of y "$GEOMETRY_ABOVE")"
TIP_W="$(field_of w "$GEOMETRY_ABOVE")"
TIP_H="$(field_of h "$GEOMETRY_ABOVE")"
TIP_VIEWPORT="$(field_of viewport "$GEOMETRY_ABOVE")"
TIP_VW="${TIP_VIEWPORT%x*}"
TIP_VH="${TIP_VIEWPORT#*x}"
if [[ "$TIP_X" -lt 8 || $((TIP_X + TIP_W)) -gt $((TIP_VW - 8)) ]]; then
    fail "edge tooltip is not horizontally clamped: $GEOMETRY_ABOVE"
fi
if [[ "$TIP_Y" -lt 8 || $((TIP_Y + TIP_H)) -gt $((TIP_VH - 8)) ]]; then
    fail "edge tooltip is outside the viewport: $GEOMETRY_ABOVE"
fi
if [[ $((TIP_Y + TIP_H)) -gt "$EDGE_Y" ]]; then
    fail "edge tooltip overlaps the trigger instead of flipping above: $GEOMETRY_ABOVE"
fi
echo "PASS edge tooltip $GEOMETRY_ABOVE"

control "click $EDGE_CX $EDGE_CY"
wait_log_count "[NaxUI] tooltip event=hide path=0.1.0.1" 1
echo "PASS pointer down hid the edge tooltip"

control "click 300 270"
control "key tab"
wait_log_count "[NaxUI] tooltip event=show path=0.0.2.1.0" 2
echo "PASS keyboard focus showed the button tooltip"
control "blur"
wait_log_count "[NaxUI] tooltip event=hide path=0.0.2.1.0" 2
echo "PASS window blur hid the keyboard tooltip"

grep -E '^\[NaxUI\] tooltip (event|geometry)=' "$LOG" \
    > "$OUTDIR/tooltip-lifecycle.log"
echo "PASS real Cocoa tooltip smoke"
echo "screenshot=$SCREENSHOT"
echo "lifecycle=$OUTDIR/tooltip-lifecycle.log"
