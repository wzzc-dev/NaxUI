#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_RTL_TRANSFORM_SMOKE_BIN:-$ROOT/build-macos/rtl_transform_smoke}"
OUTDIR="${NAXUI_RTL_TRANSFORM_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/rtl_transform}"
TITLE="${NAXUI_RTL_TRANSFORM_SMOKE_TITLE:-NaxUI RTL Transform}"
CONTENT_W=1100
CONTENT_H=820

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: smoke binary not found at $BIN" >&2
    echo "       build examples/rtl_transform/rtl_transform.n with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
    exit 2
fi
for tool in screencapture osascript sips xcrun python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS smoke test" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR"
CONTROL="$OUTDIR/controls.txt"
LOG="$OUTDIR/app.log"
WCTL="$OUTDIR/macos_window_ctl"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
REGION="$ROOT/tests/smoke/macos_region_probe.py"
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
    echo "---- last app log lines ----" >&2
    tail -n 80 "$LOG" >&2 || true
    exit 1
}

control() {
    printf '%s\n' "$*" >> "$CONTROL"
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

state_line() {
    grep -F "SMOKE state label=$1 " "$LOG" | tail -n 1
}

state_field() {
    sed -n "s/.*$1=\\([^ ]*\\).*/\\1/p" <<<"$2"
}

a11y_json() {
    sed -n "s/^SMOKE a11y label=$1 json=//p" "$LOG" | tail -n 1
}

state_after() {
    local label="$1"
    control "state $label"
    wait_log "SMOKE state label=$label "
    state_line "$label"
}

a11y_after() {
    local label="$1"
    control "a11y $label"
    wait_log "SMOKE a11y label=$label json="
    local json
    json="$(a11y_json "$label")"
    if [[ -z "$json" ]]; then
        fail "accessibility snapshot $label is empty"
    fi
    printf '%s' "$json"
}

state_is() {
    local label="$1"
    local key="$2"
    local expected="$3"
    local actual
    actual="$(state_field "$key" "$(state_line "$label")")"
    if [[ "$actual" != "$expected" ]]; then
        fail "state $label $key=$actual, expected $expected"
    fi
}

model_value() {
    local json="$1"
    local key="$2"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" field "$key"
}

model_is() {
    local label="$1"
    local key="$2"
    local expected="$3"
    local json="$4"
    local actual
    actual="$(model_value "$json" "$key")"
    if [[ "$actual" != "$expected" ]]; then
        fail "state $label $key=$actual, expected $expected"
    fi
}

node_attr() {
    local label="$1"
    local key="$2"
    local json="$3"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" attr "$label" "$key"
}

attr_is() {
    local label="$1"
    local key="$2"
    local expected="$3"
    local json="$4"
    local actual
    actual="$(node_attr "$label" "$key" "$json")"
    if [[ "$actual" != "$expected" ]]; then
        fail "$label $key=$actual, expected $expected"
    fi
}

bounds_of() {
    local role="$1"
    local label="$2"
    local json="$3"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" bounds "$role" "$label"
}

expect_bounds() {
    local role="$1"
    local label="$2"
    local want_x="$3"
    local want_y="$4"
    local want_w="$5"
    local want_h="$6"
    local json="$7"
    local x y w h
    read -r x y w h <<<"$(bounds_of "$role" "$label" "$json")"
    if [[ "$x" != "$want_x" || "$y" != "$want_y" || "$w" != "$want_w" || "$h" != "$want_h" ]]; then
        fail "$label bounds=$x,$y ${w}x$h, expected $want_x,$want_y ${want_w}x$want_h"
    fi
}

focused_path() {
    printf '%s' "$1" | "$PYTHON" "$A11Y_QUERY" focused
}

require_focus() {
    local label="$1"
    local expected="$2"
    local json="$3"
    local path
    path="$(focused_path "$json")"
    if [[ "$path" != "$expected" ]]; then
        fail "$label focused path ${path:-<none>}, expected $expected"
    fi
}

require_no_focus() {
    local label="$1"
    local json="$2"
    local path
    path="$(focused_path "$json")"
    if [[ -n "$path" ]]; then
        fail "$label unexpectedly focused $path"
    fi
}

click_now() {
    local x="$1"
    local y="$2"
    control "click $x $y"
    wait_log "SMOKE action=click x=$x y=$y"
}

click_at() {
    click_now "$1" "$2"
    sleep 0.25
}

press_key() {
    local name="$1"
    control "key $name"
    wait_log "SMOKE action=key name=$name"
    sleep 0.2
}

shot() {
    local name="$1"
    local png="$OUTDIR/$name.png"
    local bmp="$OUTDIR/$name.bmp"
    local stats_file="$OUTDIR/$name.stats.txt"
    local bytes width height colors hash
    screencapture -x -o -l "$COCOA_WINDOW_ID" "$png"
    bytes="$(stat -f%z "$png")"
    if [[ "$bytes" -lt 10000 ]]; then
        fail "$name screenshot is too small: $bytes bytes"
    fi
    if ! file "$png" | grep -q 'PNG image data'; then
        fail "$name screenshot is not a PNG"
    fi
    width="$(sips -g pixelWidth "$png" | awk '/pixelWidth/{print $2}')"
    height="$(sips -g pixelHeight "$png" | awk '/pixelHeight/{print $2}')"
    if [[ -z "$width" || -z "$height" ]]; then
        fail "$name screenshot dimensions are unknown"
    fi
    sips -s format bmp "$png" --out "$bmp" >/dev/null
    "$PYTHON" "$STATS" "$bmp" > "$stats_file"
    colors="$(awk -F= '/^colors=/{print $2}' "$stats_file")"
    hash="$(awk -F= '/^sha256=/{print $2}' "$stats_file")"
    if [[ -z "$colors" || "$colors" -lt 20 ]]; then
        fail "$name screenshot is visually flat: colors=${colors:-unknown}"
    fi
    printf 'bytes=%s width=%s height=%s colors=%s hash=%s\n' \
        "$bytes" "$width" "$height" "$colors" "$hash"
}

crop_region() {
    local source="$1"
    local name="$2"
    local x="$3"
    local y="$4"
    local w="$5"
    local h="$6"
    local shot_h
    local offset_y
    local png="$OUTDIR/$name.crop.png"
    local bmp="$OUTDIR/$name.crop.bmp"
    shot_h="$(sips -g pixelHeight "$OUTDIR/$source.png" | awk '/pixelHeight/{print $2}')"
    offset_y=$((shot_h - CONTENT_H * SCALE + y * SCALE))
    sips -c "$((h * SCALE))" "$((w * SCALE))" \
        --cropOffset "$offset_y" "$((x * SCALE))" \
        "$OUTDIR/$source.png" --out "$png" >/dev/null
    sips -s format bmp "$png" --out "$bmp" >/dev/null
    printf '%s' "$bmp"
}

crop_hash() {
    local source="$1"
    local name="$2"
    local x="$3"
    local y="$4"
    local w="$5"
    local h="$6"
    local bmp
    bmp="$(crop_region "$source" "$name" "$x" "$y" "$w" "$h")"
    "$PYTHON" "$STATS" "$bmp" | awk -F= '/^sha256=/{print $2}'
}

crop_ink() {
    local source="$1"
    local name="$2"
    local x="$3"
    local y="$4"
    local w="$5"
    local h="$6"
    local bmp
    bmp="$(crop_region "$source" "$name" "$x" "$y" "$w" "$h")"
    "$PYTHON" "$REGION" "$bmp" ink
}

crop_rgb() {
    local source="$1"
    local name="$2"
    local x="$3"
    local y="$4"
    local w="$5"
    local h="$6"
    local px="$7"
    local py="$8"
    local bmp
    bmp="$(crop_region "$source" "$name" "$x" "$y" "$w" "$h")"
    "$PYTHON" "$REGION" "$bmp" rgb "$px" "$py"
}

require_ink_left() {
    local label="$1"
    local width="$2"
    local x0 y0 x1 y1 count
    read -r x0 y0 x1 y1 count <<<"$3"
    if [[ "$count" -lt 20 ]]; then
        fail "$label has too little visible text ink: count=$count"
    fi
    if [[ "$x0" -gt 16 ]]; then
        fail "$label ink=$x0,$y0-$x1,$y1 is not left-aligned in ${width}px"
    fi
}

require_ink_right() {
    local label="$1"
    local width="$2"
    local x0 y0 x1 y1 count
    local physical_width=$((width * SCALE))
    read -r x0 y0 x1 y1 count <<<"$3"
    if [[ "$count" -lt 20 ]]; then
        fail "$label has too little visible text ink: count=$count"
    fi
    if [[ "$x1" -lt $((physical_width - 16)) ]]; then
        fail "$label ink=$x0,$y0-$x1,$y1 is not right-aligned in ${width}px"
    fi
}

echo "== launch real Cocoa/Metal RTL transform window =="
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_CONTROL_FILE="$CONTROL" "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!

wait_log "macOS window id=" 20
WINDOW_ID="$(sed -n 's/.*macOS window id=\([0-9][0-9]*\).*/\1/p' "$LOG" | tail -n 1)"
if [[ -z "$WINDOW_ID" ]]; then
    fail "backend did not report a window id"
fi
COCOA_WINDOW_ID="$(sed -n 's/.*cocoa-window=\([0-9][0-9]*\).*/\1/p' "$LOG" | tail -n 1)"
if [[ -z "$COCOA_WINDOW_ID" ]]; then
    fail "backend did not report a cocoa window id"
fi
wait_log "RENDER backend=metal first-frame=1" 20
echo "PASS render $(grep '^RENDER backend=' "$LOG" | tail -n 1)"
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

INITIAL_STATE="$(state_after initial)"
CONTENT="$(state_field content "$INITIAL_STATE")"
ACTUAL_W="${CONTENT%x*}"
ACTUAL_H="${CONTENT#*x}"
SCALE="$(state_field scale "$INITIAL_STATE")"
if [[ "$ACTUAL_W" != "$CONTENT_W" || "$ACTUAL_H" != "$CONTENT_H" ]]; then
    fail "initial content ${CONTENT}, expected ${CONTENT_W}x${CONTENT_H}"
fi
if [[ "$SCALE" -lt 1 ]]; then
    fail "invalid backing scale $SCALE"
fi
echo "PASS initial state $INITIAL_STATE"

INITIAL_SHOT="$(shot initial)"
INITIAL_SHOT_W="$(state_field width "$INITIAL_SHOT")"
INITIAL_SHOT_H="$(state_field height "$INITIAL_SHOT")"
if [[ "$INITIAL_SHOT_W" != "$((CONTENT_W * SCALE))" ]]; then
    fail "initial screenshot width $INITIAL_SHOT_W, expected $((CONTENT_W * SCALE))"
fi
if [[ "$INITIAL_SHOT_H" -le "$((CONTENT_H * SCALE))" ]]; then
    fail "initial screenshot lacks window chrome: $INITIAL_SHOT_H"
fi
echo "PASS initial screenshot $INITIAL_SHOT"

control "a11y-native initial"
wait_log "SMOKE a11y-native label=initial"
for pattern in \
    "root-role=AXGroup" \
    "child0 role=AXStaticText label=NaxUI RTL + Transform" \
    "label=Transformed hit"; do
    if ! grep -Fq "$pattern" "$LOG"; then
        fail "native Cocoa accessibility tree is missing: $pattern"
    fi
done
echo "PASS native Cocoa accessibility tree exposes semantic controls"

INITIAL_JSON="$(a11y_after initial)"
model_is initial dir ltr "$INITIAL_JSON"
model_is initial hits 0 "$INITIAL_JSON"
model_is initial motion base "$INITIAL_JSON"
model_is initial toggles 0 "$INITIAL_JSON"
attr_is 'Transformed hit' role button "$INITIAL_JSON"
attr_is 'Transformed hit' actionable true "$INITIAL_JSON"
attr_is LTR focused false "$INITIAL_JSON"
attr_is RTL focused false "$INITIAL_JSON"
require_no_focus initial "$INITIAL_JSON"

expect_bounds group axis-row 68 281 460 40 "$INITIAL_JSON"
expect_bounds group axis-a 68 281 50 28 "$INITIAL_JSON"
expect_bounds group axis-b 128 281 60 28 "$INITIAL_JSON"
expect_bounds group axis-c 198 281 70 28 "$INITIAL_JSON"
expect_bounds grid mirror-grid 68 367 300 82 "$INITIAL_JSON"
expect_bounds group grid-a 68 367 54 24 "$INITIAL_JSON"
expect_bounds group grid-b 223 367 54 24 "$INITIAL_JSON"
expect_bounds group grid-c 68 401 54 24 "$INITIAL_JSON"
expect_bounds group inset-stage 68 533 300 76 "$INITIAL_JSON"
expect_bounds group inset-target 88 543 44 28 "$INITIAL_JSON"
expect_bounds group padding-box 68 621 300 42 "$INITIAL_JSON"
expect_bounds group padding-inner 92 621 260 10 "$INITIAL_JSON"
expect_bounds text text-start 68 747 420 19 "$INITIAL_JSON"
expect_bounds text text-end 108 778 420 19 "$INITIAL_JSON"
expect_bounds text text-forced-rtl 68 809 420 19 "$INITIAL_JSON"
expect_bounds group transform-row 584 281 460 92 "$INITIAL_JSON"
expect_bounds group transform-translate 618 297 72 52 "$INITIAL_JSON"
expect_bounds group transform-scale 658 268 108 78 "$INITIAL_JSON"
expect_bounds group transform-rotate 778 271 52 72 "$INITIAL_JSON"
expect_bounds button 'Transformed hit' 634 467 135 42 "$INITIAL_JSON"
expect_bounds group transition-target 584 629 180 54 "$INITIAL_JSON"
echo "PASS LTR logical row/grid/inset/padding/text/transform geometry"

read -r LTR_START_X LTR_START_Y LTR_START_W LTR_START_H <<<"$(bounds_of text text-start "$INITIAL_JSON")"
read -r LTR_END_X LTR_END_Y LTR_END_W LTR_END_H <<<"$(bounds_of text text-end "$INITIAL_JSON")"
read -r LTR_FORCED_X LTR_FORCED_Y LTR_FORCED_W LTR_FORCED_H <<<"$(bounds_of text text-forced-rtl "$INITIAL_JSON")"
require_ink_left 'LTR start text' "$LTR_START_W" \
    "$(crop_ink initial ltr-text-start "$LTR_START_X" "$LTR_START_Y" "$LTR_START_W" "$LTR_START_H")"
require_ink_right 'LTR end text' "$LTR_END_W" \
    "$(crop_ink initial ltr-text-end "$LTR_END_X" "$LTR_END_Y" "$LTR_END_W" "$LTR_END_H")"
require_ink_right 'LTR forced RTL text' "$LTR_FORCED_W" \
    "$(crop_ink initial ltr-text-forced "$LTR_FORCED_X" "$LTR_FORCED_Y" "$LTR_FORCED_W" "$LTR_FORCED_H")"
echo "PASS LTR start/end/forced-RTL text painted at the expected edges"

for expected_path in 0.2.0 0.2.1 0.2.2; do
    press_key tab
    state_after "tab-$expected_path"
    TAB_JSON="$(a11y_after "tab-$expected_path")"
    require_focus "tab-$expected_path" "$expected_path" "$TAB_JSON"
done
FINAL_TAB_JSON="$(a11y_after tab-final)"
attr_is LTR focused false "$FINAL_TAB_JSON"
attr_is RTL focused false "$FINAL_TAB_JSON"
attr_is 'Toggle transition' focused true "$FINAL_TAB_JSON"
TAB_SHOT="$(shot keyboard-focus)"
echo "PASS Tab order LTR -> RTL -> Toggle transition $TAB_SHOT"

read -r RTL_BUTTON_X RTL_BUTTON_Y RTL_BUTTON_W RTL_BUTTON_H <<<"$(bounds_of button RTL "$INITIAL_JSON")"
RTL_BUTTON_CX=$((RTL_BUTTON_X + RTL_BUTTON_W / 2))
RTL_BUTTON_CY=$((RTL_BUTTON_Y + RTL_BUTTON_H / 2))
if [[ "$RTL_BUTTON_CX" != "131" || "$RTL_BUTTON_CY" != "159" ]]; then
    fail "RTL button center=$RTL_BUTTON_CX,$RTL_BUTTON_CY, expected 131,159"
fi
click_at "$RTL_BUTTON_CX" "$RTL_BUTTON_CY"
state_after after-rtl
RTL_JSON="$(a11y_after after-rtl)"
model_is after-rtl dir rtl "$RTL_JSON"
model_is after-rtl hits 0 "$RTL_JSON"
model_is after-rtl motion base "$RTL_JSON"
require_focus after-rtl 0.2.1 "$RTL_JSON"
attr_is RTL focused true "$RTL_JSON"
attr_is 'Transformed hit' role button "$RTL_JSON"
attr_is 'Transformed hit' actionable true "$RTL_JSON"

expect_bounds group axis-row 572 281 460 40 "$RTL_JSON"
expect_bounds group axis-a 982 281 50 28 "$RTL_JSON"
expect_bounds group axis-b 912 281 60 28 "$RTL_JSON"
expect_bounds group axis-c 832 281 70 28 "$RTL_JSON"
expect_bounds grid mirror-grid 732 367 300 82 "$RTL_JSON"
expect_bounds group grid-a 978 367 54 24 "$RTL_JSON"
expect_bounds group grid-b 823 367 54 24 "$RTL_JSON"
expect_bounds group grid-c 978 401 54 24 "$RTL_JSON"
expect_bounds group inset-stage 732 533 300 76 "$RTL_JSON"
expect_bounds group inset-target 968 543 44 28 "$RTL_JSON"
expect_bounds group padding-box 732 621 300 42 "$RTL_JSON"
expect_bounds group padding-inner 748 621 260 10 "$RTL_JSON"
expect_bounds text text-start 612 747 420 19 "$RTL_JSON"
expect_bounds text text-end 572 778 420 19 "$RTL_JSON"
expect_bounds text text-forced-rtl 612 809 420 19 "$RTL_JSON"
expect_bounds group transform-row 56 281 460 92 "$RTL_JSON"
expect_bounds group transform-translate 478 297 72 52 "$RTL_JSON"
expect_bounds group transform-scale 334 268 108 78 "$RTL_JSON"
expect_bounds group transform-rotate 270 271 52 72 "$RTL_JSON"
expect_bounds button 'Transformed hit' 431 467 135 42 "$RTL_JSON"
expect_bounds group transition-target 336 629 180 54 "$RTL_JSON"
echo "PASS RTL mirrored row/grid/inset/padding/text/transform geometry"

RTL_SHOT="$(shot rtl)"
read -r RTL_START_X RTL_START_Y RTL_START_W RTL_START_H <<<"$(bounds_of text text-start "$RTL_JSON")"
read -r RTL_END_X RTL_END_Y RTL_END_W RTL_END_H <<<"$(bounds_of text text-end "$RTL_JSON")"
read -r RTL_FORCED_X RTL_FORCED_Y RTL_FORCED_W RTL_FORCED_H <<<"$(bounds_of text text-forced-rtl "$RTL_JSON")"
require_ink_right 'RTL start text' "$RTL_START_W" \
    "$(crop_ink rtl rtl-text-start "$RTL_START_X" "$RTL_START_Y" "$RTL_START_W" "$RTL_START_H")"
require_ink_left 'RTL end text' "$RTL_END_W" \
    "$(crop_ink rtl rtl-text-end "$RTL_END_X" "$RTL_END_Y" "$RTL_END_W" "$RTL_END_H")"
require_ink_right 'RTL forced RTL text' "$RTL_FORCED_W" \
    "$(crop_ink rtl rtl-text-forced "$RTL_FORCED_X" "$RTL_FORCED_Y" "$RTL_FORCED_W" "$RTL_FORCED_H")"
echo "PASS RTL start/end/forced-RTL text painted at the mirrored edges $RTL_SHOT"

control "a11y-native after-rtl"
wait_log "SMOKE a11y-native label=after-rtl"
if ! grep -Fq "label=Transformed hit" "$LOG"; then
    fail "Transformed hit label disappeared from native accessibility after RTL"
fi
echo "PASS native accessibility labels survive the direction change"

read -r HIT_X HIT_Y HIT_W HIT_H <<<"$(bounds_of button 'Transformed hit' "$RTL_JSON")"
HIT_CX=$((HIT_X + HIT_W / 2))
HIT_CY=$((HIT_Y + HIT_H / 2))
click_at "$HIT_CX" "$HIT_CY"
state_after after-transformed-hit
HIT_JSON="$(a11y_after after-transformed-hit)"
model_is after-transformed-hit hits 1 "$HIT_JSON"
require_focus transformed-hit 0.4.1.1.1.0 "$HIT_JSON"
attr_is 'Transformed hit' focused true "$HIT_JSON"
HIT_SHOT="$(shot transformed-hit)"
echo "PASS transformed hit center=$HIT_CX,$HIT_CY activates the focused button $HIT_SHOT"

OUTSIDE_X=$((HIT_X - 50 + 8))
OUTSIDE_Y="$HIT_CY"
click_at "$OUTSIDE_X" "$OUTSIDE_Y"
state_after after-layout-slot-miss
MISS_JSON="$(a11y_after after-layout-slot-miss)"
model_is after-layout-slot-miss hits 1 "$MISS_JSON"
echo "PASS click at $OUTSIDE_X,$OUTSIDE_Y inside the untransformed layout slot but outside the visual transform is fail-closed"

read -r BASE_TARGET_X BASE_TARGET_Y BASE_TARGET_W BASE_TARGET_H <<<"$(bounds_of group transition-target "$RTL_JSON")"
BASE_CROP="$(crop_hash rtl transition-base "$BASE_TARGET_X" "$BASE_TARGET_Y" "$BASE_TARGET_W" "$BASE_TARGET_H")"
read -r BASE_R BASE_G BASE_B <<<"$(crop_rgb rtl transition-base-rgb "$BASE_TARGET_X" "$BASE_TARGET_Y" "$BASE_TARGET_W" "$BASE_TARGET_H" 90 27)"
if [[ "$BASE_R" -le "$BASE_B" ]]; then
    fail "transition base crop center rgb=$BASE_R,$BASE_G,$BASE_B is not the red base target"
fi

read -r TOGGLE_X TOGGLE_Y TOGGLE_W TOGGLE_H <<<"$(bounds_of button 'Toggle transition' "$RTL_JSON")"
TOGGLE_CX=$((TOGGLE_X + TOGGLE_W / 2))
TOGGLE_CY=$((TOGGLE_Y + TOGGLE_H / 2))
click_now "$TOGGLE_CX" "$TOGGLE_CY"
sleep 0.35
state_after transition-terminal
TERMINAL_JSON="$(a11y_after transition-terminal)"
model_is transition-terminal motion target "$TERMINAL_JSON"
model_is transition-terminal toggles 1 "$TERMINAL_JSON"
expect_bounds group transition-target 408 629 180 54 "$TERMINAL_JSON"
TERMINAL_SHOT="$(shot transition-terminal)"
if [[ "$(awk -F= '/^sha256=/{print $2}' "$OUTDIR/rtl.stats.txt")" == \
      "$(awk -F= '/^sha256=/{print $2}' "$OUTDIR/transition-terminal.stats.txt")" ]]; then
    fail "transition did not repaint the real window"
fi
TERMINAL_CROP="$(crop_hash transition-terminal transition-terminal "$((BASE_TARGET_X + 72))" "$BASE_TARGET_Y" "$BASE_TARGET_W" "$BASE_TARGET_H")"
read -r TERM_R TERM_G TERM_B <<<"$(crop_rgb transition-terminal transition-terminal-rgb "$((BASE_TARGET_X + 72))" "$BASE_TARGET_Y" "$BASE_TARGET_W" "$BASE_TARGET_H" 90 27)"
if [[ "$TERMINAL_CROP" == "$BASE_CROP" ]]; then
    fail "transition terminal crop did not change"
fi
if [[ "$TERM_B" -le "$TERM_R" ]]; then
    fail "transition terminal crop center rgb=$TERM_R,$TERM_G,$TERM_B is not the blue target"
fi
sleep 0.3
state_after transition-stable
STABLE_SHOT="$(shot transition-stable)"
STABLE_CROP="$(crop_hash transition-stable transition-stable "$((BASE_TARGET_X + 72))" "$BASE_TARGET_Y" "$BASE_TARGET_W" "$BASE_TARGET_H")"
if [[ "$STABLE_CROP" != "$TERMINAL_CROP" ]]; then
    fail "transition terminal crop changed after settling: $TERMINAL_CROP -> $STABLE_CROP"
fi
echo "PASS explicit transition terminal motion=target target-x=$((BASE_TARGET_X + 72)) base=$BASE_CROP terminal=$TERMINAL_CROP stable=$STABLE_CROP $TERMINAL_SHOT"

control "reduce-motion 1"
wait_log "SMOKE action=reduce-motion value=1"
click_now "$TOGGLE_CX" "$TOGGLE_CY"
sleep 0.05
control "state reduced-motion-immediate"
wait_log "SMOKE state label=reduced-motion-immediate "
REDUCED_JSON="$(a11y_after reduced-motion-immediate)"
model_is reduced-motion-immediate motion base "$REDUCED_JSON"
model_is reduced-motion-immediate toggles 2 "$REDUCED_JSON"
expect_bounds group transition-target 336 629 180 54 "$REDUCED_JSON"
REDUCED_SHOT="$(shot reduced-motion)"
REDUCED_CROP="$(crop_hash reduced-motion reduced-motion "$BASE_TARGET_X" "$BASE_TARGET_Y" "$BASE_TARGET_W" "$BASE_TARGET_H")"
read -r RED_RED RED_GREEN RED_BLUE <<<"$(crop_rgb reduced-motion reduced-motion-rgb "$BASE_TARGET_X" "$BASE_TARGET_Y" "$BASE_TARGET_W" "$BASE_TARGET_H" 90 27)"
if [[ "$REDUCED_CROP" == "$TERMINAL_CROP" ]]; then
    fail "reduced motion did not return the target to its base crop"
fi
if [[ "$RED_RED" -le "$RED_BLUE" ]]; then
    fail "reduced-motion crop center rgb=$RED_RED,$RED_GREEN,$RED_BLUE is not the base target"
fi
echo "PASS reduced motion lands at motion=base without the 240ms terminal wait $REDUCED_SHOT"
control "reduce-motion 0"
wait_log "SMOKE action=reduce-motion value=0"

read -r LTR_X LTR_Y LTR_W LTR_H <<<"$(bounds_of button LTR "$REDUCED_JSON")"
LTR_CX=$((LTR_X + LTR_W / 2))
LTR_CY=$((LTR_Y + LTR_H / 2))
click_at "$LTR_CX" "$LTR_CY"
state_after restored-ltr
RESTORED_JSON="$(a11y_after restored-ltr)"
model_is restored-ltr dir ltr "$RESTORED_JSON"
model_is restored-ltr motion base "$RESTORED_JSON"
require_focus restored-ltr 0.2.0 "$RESTORED_JSON"
expect_bounds group axis-row 68 281 460 40 "$RESTORED_JSON"
expect_bounds group axis-a 68 281 50 28 "$RESTORED_JSON"
expect_bounds button 'Transformed hit' 634 467 135 42 "$RESTORED_JSON"
RESTORED_SHOT="$(shot restored-ltr)"
echo "PASS clicking LTR restores the original direction and geometry $RESTORED_SHOT"

mkdir -p "$ROOT/docs/screenshots/readme"
cp "$OUTDIR/initial.png" "$ROOT/docs/screenshots/readme/native-rtl-transform.png"
cp "$OUTDIR/rtl.png" "$ROOT/docs/screenshots/readme/native-rtl-transform-rtl.png"
cp "$OUTDIR/transformed-hit.png" "$ROOT/docs/screenshots/readme/native-rtl-transform-transformed-hit.png"
cp "$OUTDIR/transition-terminal.png" "$ROOT/docs/screenshots/readme/native-rtl-transform-transition.png"
cp "$OUTDIR/reduced-motion.png" "$ROOT/docs/screenshots/readme/native-rtl-transform-reduced-motion.png"
echo "PASS README screenshots under $ROOT/docs/screenshots/readme"

control "close"
wait_log "SMOKE action=close requested"
for ((i = 0; i < 50; i += 1)); do
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if kill -0 "$APP_PID" 2>/dev/null; then
    fail "close did not terminate the event loop"
fi
set +e
wait "$APP_PID"
APP_STATUS=$?
set -e
APP_PID=""
if [[ "$APP_STATUS" -ne 0 ]]; then
    fail "app exit status $APP_STATUS after close"
fi
if "$WCTL" info "$COCOA_WINDOW_ID" >/dev/null 2>&1; then
    fail "CGWindowList still reports the window after close"
fi
echo "PASS close event-loop exit=0 window-removed"

echo "SUMMARY PASS"
echo "macos-rtl-transform-smoke artifact-dir=$OUTDIR"
echo "macos-rtl-transform-smoke screenshots: initial.png rtl.png transformed-hit.png transition-terminal.png reduced-motion.png restored-ltr.png"
