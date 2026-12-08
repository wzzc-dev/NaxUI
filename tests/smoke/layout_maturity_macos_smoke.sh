#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/layout_maturity_smoke}"
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/layout_maturity}"
EVIDENCE="${NAXUI_EVIDENCE_DIR:-$ROOT/docs/evidence/layout-maturity}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Layout Maturity}"
INITIAL_W=1080
INITIAL_H=760

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS layout maturity smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: smoke binary not found at $BIN" >&2
    echo "       build examples/layout_primitives with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
    exit 2
fi
for tool in screencapture sips xcrun python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS layout maturity smoke test" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR" "$EVIDENCE"
CONTROL="$OUTDIR/controls.txt"
LOG="$OUTDIR/app.log"
WCTL="$OUTDIR/macos_window_ctl"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
PIXELS="$ROOT/tests/smoke/macos_scroll_pixels.py"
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

LOG_MARK=0
mark_log() {
    LOG_MARK="$(wc -l < "$LOG" | tr -d ' ')"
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

wait_new_log() {
    local pattern="$1"
    local timeout="${2:-15}"
    local limit=$((timeout * 10))
    for ((i = 0; i < limit; i += 1)); do
        if awk -v start="$LOG_MARK" -v needle="$pattern" \
            'NR > start && index($0, needle) { found = 1 } END { exit !found }' \
            "$LOG"; then
            return 0
        fi
        if [[ -n "${APP_PID:-}" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
            fail "app exited while waiting for: $pattern"
        fi
        sleep 0.1
    done
    fail "timed out waiting for new log line: $pattern"
}

control() {
    printf '%s\n' "$*" >> "$CONTROL"
}

state_line() {
    sed -n "s/^SMOKE state label=$1 .*/&/p" "$LOG" | tail -n 1
}

state_field() {
    sed -n "s/.*$1=\\([^ ]*\\).*/\\1/p" <<<"$2"
}

a11y_json() {
    sed -n "s/^SMOKE a11y label=$1 json=//p" "$LOG" | tail -n 1
}

model_field() {
    local key="$1"
    local json="$2"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" field "$key"
}

path_bounds() {
    local path="$1"
    local json="$2"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" path "$path"
}

state_after() {
    local label="$1"
    mark_log
    control "state $label"
    wait_new_log "SMOKE state label=$label"
}

a11y_after() {
    local label="$1"
    mark_log
    control "a11y $label"
    wait_new_log "SMOKE a11y label=$label"
    a11y_json "$label"
}

click_at() {
    local x="$1"
    local y="$2"
    mark_log
    control "click $x $y"
    wait_new_log "SMOKE action=click x=$x y=$y"
    sleep 0.25
}

move_to() {
    local x="$1"
    local y="$2"
    mark_log
    control "move $x $y"
    wait_new_log "SMOKE action=move x=$x y=$y"
    sleep 0.5
}

press_key() {
    local name="$1"
    mark_log
    control "key $name"
    wait_new_log "SMOKE action=key name=$name"
    sleep 0.25
}

scroll_at() {
    local x="$1"
    local y="$2"
    local amount="$3"
    mark_log
    control "scroll $x $y $amount"
    wait_new_log "SMOKE action=scroll x=$x y=$y amount=$amount"
    sleep 0.3
}

scroll_x_at() {
    local x="$1"
    local y="$2"
    local amount="$3"
    mark_log
    control "scroll-x $x $y $amount"
    wait_new_log "SMOKE action=scroll-x x=$x y=$y amount=$amount"
    sleep 0.3
}

drag_thumb_x() {
    local x="$1"
    local from_x="$2"
    local to_x="$3"
    local y="$4"
    local capture_label="${5:-}"
    mark_log
    control "down $from_x $y"
    wait_new_log "SMOKE action=down x=$from_x y=$y"
    mark_log
    control "dragmove $to_x $y"
    wait_new_log "SMOKE action=dragmove x=$to_x y=$y"
    if [[ -n "$capture_label" ]]; then
        state_after "$capture_label"
        shot "$capture_label" >/dev/null
    fi
    mark_log
    control "up $to_x $y"
    wait_new_log "SMOKE action=up x=$to_x y=$y"
    sleep 0.3
}

shot() {
    local name="$1"
    local png="$OUTDIR/$name.png"
    local bmp="$OUTDIR/$name.bmp"
    local stats_file="$OUTDIR/$name.stats.txt"
    local bytes width height colors hash

    screencapture -x -o -l "$COCOA_ID" "$png"
    bytes="$(stat -f%z "$png")"
    if [[ "$bytes" -lt 10000 ]]; then
        fail "$name screenshot is too small: $bytes bytes"
    fi
    if ! file "$png" | grep -q 'PNG image data'; then
        fail "$name screenshot is not a PNG"
    fi
    width="$(sips -g pixelWidth "$png" | awk '/pixelWidth/{print $2}')"
    height="$(sips -g pixelHeight "$png" | awk '/pixelHeight/{print $2}')"
    sips -s format bmp "$png" --out "$bmp" >/dev/null
    "$PYTHON" "$STATS" "$bmp" > "$stats_file"
    colors="$(awk -F= '/^colors=/{print $2}' "$stats_file")"
    hash="$(awk -F= '/^sha256=/{print $2}' "$stats_file")"
    if [[ -z "$colors" || "$colors" -lt 20 ]]; then
        fail "$name screenshot is visually flat: colors=${colors:-unknown}"
    fi
    printf 'bytes=%s width=%s height=%s colors=%s hash=%s bmp=%s\n' \
        "$bytes" "$width" "$height" "$colors" "$hash" "$bmp"
}

state_after_move_change() {
    local x="$1"
    local y="$2"
    local label="$3"
    local previous_hash="$4"
    local attempt current current_hash
    for attempt in 1 2 3 4 5; do
        move_to "$x" "$y"
        current="${label}-${attempt}"
        state_after "$current"
        current_hash="$(state_field framehash "$(state_line "$current")")"
        if [[ "$current_hash" != "$previous_hash" ]]; then
            HOVER_ON_HASH="$current_hash"
            HOVER_ON_LABEL="$current"
            return 0
        fi
        sleep 0.3
    done
    fail "pointer move did not change the framebuffer after 5 attempts: $label"
}

assert_state_is() {
    local json="$1"
    local key="$2"
    local expected="$3"
    local actual
    actual="$(model_field "$key" "$json")"
    if [[ "$actual" != "$expected" ]]; then
        fail "state $key=$actual, expected $expected"
    fi
}

assert_state_between() {
    local json="$1"
    local key="$2"
    local minimum="$3"
    local maximum="$4"
    local actual
    actual="$(model_field "$key" "$json")"
    if ((actual < minimum || actual > maximum)); then
        fail "state $key=$actual, expected ${minimum}..${maximum}"
    fi
}

echo "== launch real Cocoa layout-maturity window =="
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_CONTROL_FILE="$CONTROL" "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!

wait_log "macOS window id=" 20
INTERNAL_ID="$(sed -n 's/.*macOS window id=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
COCOA_ID="$(sed -n 's/.*cocoa-window=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
if [[ -z "$INTERNAL_ID" || -z "$COCOA_ID" ]]; then
    fail "backend did not report a window id"
fi
wait_log "RENDER backend=metal first-frame=1" 20
RENDER_LINE="$(grep '^RENDER backend=' "$LOG" | tail -n 1)"
echo "PASS render $RENDER_LINE"
if ! "$WCTL" activate "$APP_PID" >/dev/null; then
    fail "could not activate the smoke application"
fi
WINDOW_LINE="$("$WCTL" find "$APP_PID" "$TITLE")"
WINDOW_FOUND="$(state_field window "$WINDOW_LINE")"
WINDOW_ONSCREEN="$(state_field onscreen "$WINDOW_LINE")"
if [[ "$WINDOW_FOUND" != "$COCOA_ID" || "$WINDOW_ONSCREEN" != "1" ]]; then
    fail "CGWindowList did not find the on-screen window: $WINDOW_LINE"
fi
echo "PASS window internal=$INTERNAL_ID cocoa=$COCOA_ID onscreen=1 $WINDOW_LINE"

state_after initial
INITIAL_STATE="$(state_line initial)"
CONTENT="$(state_field content "$INITIAL_STATE")"
CONTENT_W="${CONTENT%x*}"
CONTENT_H="${CONTENT#*x}"
SCALE="$(state_field scale "$INITIAL_STATE")"
INITIAL_RENDER="$(state_field render "$INITIAL_STATE")"
if [[ "$CONTENT_W" != "$INITIAL_W" || "$CONTENT_H" != "$INITIAL_H" ]]; then
    fail "initial content ${CONTENT}, expected ${INITIAL_W}x${INITIAL_H}"
fi
if [[ "$SCALE" -lt 1 ]]; then
    fail "invalid backing scale $SCALE"
fi
if [[ "$INITIAL_RENDER" != "metal" ]]; then
    fail "initial present backend '$INITIAL_RENDER', expected 'metal'"
fi
echo "PASS initial state $INITIAL_STATE"

INITIAL_JSON="$(a11y_after initial)"
assert_state_is "$INITIAL_JSON" z 0
assert_state_is "$INITIAL_JSON" x 0
assert_state_is "$INITIAL_JSON" y 0
INITIAL_SHOT="$(shot initial)"
INITIAL_BMP="$(state_field bmp "$INITIAL_SHOT")"
INITIAL_SHOT_H="$(state_field height "$INITIAL_SHOT")"
INITIAL_SHOT_W="$(state_field width "$INITIAL_SHOT")"
if [[ "$INITIAL_SHOT_W" != "$((CONTENT_W * SCALE))" ]]; then
    fail "initial screenshot width $INITIAL_SHOT_W, expected $((CONTENT_W * SCALE))"
fi
SHOT_Y_OFFSET=$((INITIAL_SHOT_H - CONTENT_H * SCALE))

read -r RED_X RED_Y RED_W RED_H <<<"$(path_bounds 0.3.0.2.1 "$INITIAL_JSON")"
read -r GREEN_X GREEN_Y GREEN_W GREEN_H <<<"$(path_bounds 0.3.0.2.2 "$INITIAL_JSON")"
read -r BLUE_X BLUE_Y BLUE_W BLUE_H <<<"$(path_bounds 0.3.0.2.3 "$INITIAL_JSON")"
if [[ "$RED_W" -le 0 || "$GREEN_W" -le 0 || "$BLUE_W" -le 0 ]]; then
    fail "z-index sample rectangles have empty bounds"
fi

ALL_Z_X=$((RED_X + RED_W / 2))
ALL_Z_Y=$((RED_Y + RED_H - 10))
BLUE_GREEN_X=$((BLUE_X + 20))
BLUE_GREEN_Y=$((RED_Y + RED_H + 10))
GREEN_ONLY_X=$((GREEN_X + 10))
GREEN_ONLY_Y=$((GREEN_Y + GREEN_H - 10))

click_at "$ALL_Z_X" "$ALL_Z_Y"
Z_ALL_JSON="$(a11y_after z-all)"
assert_state_is "$Z_ALL_JSON" z 5
click_at "$BLUE_GREEN_X" "$BLUE_GREEN_Y"
Z_BLUE_GREEN_JSON="$(a11y_after z-blue-green)"
assert_state_is "$Z_BLUE_GREEN_JSON" z 0
click_at "$GREEN_ONLY_X" "$GREEN_ONLY_Y"
Z_GREEN_JSON="$(a11y_after z-green)"
assert_state_is "$Z_GREEN_JSON" z -2
shot z-priority >/dev/null
echo "PASS z-index overlap hit priority: all=5 blue-over-green=0 green=-2"

read -r TL_CONT_X TL_CONT_Y TL_CONT_W TL_CONT_H <<<"$(path_bounds 0.4.0.1 "$INITIAL_JSON")"
read -r TL_CHILD_X TL_CHILD_Y TL_CHILD_W TL_CHILD_H <<<"$(path_bounds 0.4.0.1.1 "$INITIAL_JSON")"
read -r B_CONT_X B_CONT_Y B_CONT_W B_CONT_H <<<"$(path_bounds 0.4.1.1 "$INITIAL_JSON")"
read -r B_CHILD_X B_CHILD_Y B_CHILD_W B_CHILD_H <<<"$(path_bounds 0.4.1.1.1 "$INITIAL_JSON")"
read -r L_CONT_X L_CONT_Y L_CONT_W L_CONT_H <<<"$(path_bounds 0.4.2.1 "$INITIAL_JSON")"
read -r L_CHILD_X L_CHILD_Y L_CHILD_W L_CHILD_H <<<"$(path_bounds 0.4.2.1.0 "$INITIAL_JSON")"
read -r R_CONT_X R_CONT_Y R_CONT_W R_CONT_H <<<"$(path_bounds 0.4.3.1 "$INITIAL_JSON")"
read -r R_CHILD_X R_CHILD_Y R_CHILD_W R_CHILD_H <<<"$(path_bounds 0.4.3.1.1 "$INITIAL_JSON")"

if [[ "$TL_CHILD_X" != "$((TL_CONT_X + 8))" || "$TL_CHILD_Y" != "$((TL_CONT_Y + 8))" ]]; then
    fail "top-left sticky is not pinned at 8px: child=$TL_CHILD_X,$TL_CHILD_Y container=$TL_CONT_X,$TL_CONT_Y"
fi
if [[ "$((B_CHILD_Y + B_CHILD_H))" != "$((B_CONT_Y + B_CONT_H - 10))" ]]; then
    fail "bottom sticky is not clamped 10px above the container bottom"
fi
if [[ "$L_CHILD_X" != "$((L_CONT_X + 10))" ]]; then
    fail "left sticky is not pinned at 10px"
fi
if [[ "$((R_CHILD_X + R_CHILD_W))" != "$((R_CONT_X + R_CONT_W - 10))" ]]; then
    fail "right sticky is not clamped 10px before the container right"
fi
shot sticky-initial >/dev/null

scroll_at "$((TL_CONT_X + TL_CONT_W / 2))" "$((TL_CONT_Y + TL_CONT_H / 2))" 100
TL_NATURAL_JSON="$(a11y_after sticky-top-natural)"
read -r TL_NAT_X TL_NAT_Y TL_NAT_W TL_NAT_H <<<"$(path_bounds 0.4.0.1.1 "$TL_NATURAL_JSON")"
if [[ "$TL_NAT_Y" -le "$((TL_CONT_Y + 40))" ]]; then
    fail "top sticky stayed pinned before crossing its line: y=$TL_NAT_Y"
fi
scroll_at "$((TL_CONT_X + TL_CONT_W / 2 + 1))" "$((TL_CONT_Y + TL_CONT_H / 2))" -100
TL_PINNED_JSON="$(a11y_after sticky-top-pinned)"
read -r TL_PIN_X TL_PIN_Y TL_PIN_W TL_PIN_H <<<"$(path_bounds 0.4.0.1.1 "$TL_PINNED_JSON")"
if [[ "$TL_PIN_Y" != "$((TL_CONT_Y + 8))" ]]; then
    fail "top sticky did not pin after crossing its line: y=$TL_PIN_Y"
fi

scroll_x_at "$((L_CONT_X + L_CONT_W / 2))" "$((L_CONT_Y + L_CONT_H / 2))" 100
L_ZERO_JSON="$(a11y_after sticky-left-zero)"
read -r L_ZERO_X L_ZERO_Y L_ZERO_W L_ZERO_H <<<"$(path_bounds 0.4.2.1.0 "$L_ZERO_JSON")"
if [[ "$L_ZERO_X" != "$((L_CONT_X + 10))" ]]; then
    fail "left sticky left the sticky line at scroll zero: x=$L_ZERO_X"
fi
scroll_x_at "$((L_CONT_X + L_CONT_W / 2 + 1))" "$((L_CONT_Y + L_CONT_H / 2))" -100
L_PINNED_JSON="$(a11y_after sticky-left-pinned)"
read -r L_PIN_X L_PIN_Y L_PIN_W L_PIN_H <<<"$(path_bounds 0.4.2.1.0 "$L_PINNED_JSON")"
if [[ "$L_PIN_X" != "$((L_CONT_X + 10))" ]]; then
    fail "left sticky did not pin after crossing its line: x=$L_PIN_X"
fi

scroll_x_at "$((R_CONT_X + R_CONT_W / 2))" "$((R_CONT_Y + R_CONT_H / 2))" -1000
R_END_JSON="$(a11y_after sticky-right-end)"
read -r R_END_X R_END_Y R_END_W R_END_H <<<"$(path_bounds 0.4.3.1.1 "$R_END_JSON")"
if [[ "$R_END_X" -ge "$((R_CONT_X + R_CONT_W - 10 - R_CHILD_W))" ]]; then
    fail "right sticky did not release at the content end: x=$R_END_X"
fi
scroll_x_at "$((R_CONT_X + R_CONT_W / 2 + 1))" "$((R_CONT_Y + R_CONT_H / 2))" 1000
R_PINNED_JSON="$(a11y_after sticky-right-restored)"
read -r R_PIN_X R_PIN_Y R_PIN_W R_PIN_H <<<"$(path_bounds 0.4.3.1.1 "$R_PINNED_JSON")"
if [[ "$((R_PIN_X + R_PIN_W))" != "$((R_CONT_X + R_CONT_W - 10))" ]]; then
    fail "right sticky did not return to the pinned edge: x=$R_PIN_X"
fi

scroll_at "$((B_CONT_X + B_CONT_W / 2))" "$((B_CONT_Y + B_CONT_H / 2))" -1000
B_END_JSON="$(a11y_after sticky-bottom-end)"
read -r B_END_CONT_X B_END_CONT_Y B_END_CONT_W B_END_CONT_H <<<"$(path_bounds 0.4.1.1 "$B_END_JSON")"
read -r B_END_X B_END_Y B_END_W B_END_H <<<"$(path_bounds 0.4.1.1.1 "$B_END_JSON")"
if [[ "$((B_END_Y + B_END_H))" != "$((B_END_CONT_Y + B_END_CONT_H - 10))" ]]; then
    fail "bottom sticky left the bottom clamp at content end: y=$B_END_Y"
fi
shot sticky-crossed >/dev/null
echo "PASS four-edge sticky geometry, crossing, pinning, and end clamping"
scroll_at "$ALL_Z_X" "$ALL_Z_Y" 1000

read -r DUAL_X DUAL_Y DUAL_W DUAL_H <<<"$(path_bounds 0.3.1.2 "$INITIAL_JSON")"
read -r CONTENT_X CONTENT_Y CONTENT_W CONTENT_H <<<"$(path_bounds 0.3.1.2.0 "$INITIAL_JSON")"
read -r BUTTON_X BUTTON_Y BUTTON_W BUTTON_H <<<"$(path_bounds 0.3.1.2.0.0 "$INITIAL_JSON")"
if [[ "$DUAL_W" -lt 100 || "$DUAL_H" -lt 100 ||
      "$CONTENT_W" -le "$DUAL_W" || "$CONTENT_H" -le "$DUAL_H" ||
      "$BUTTON_W" -le 0 || "$BUTTON_H" -le 0 ]]; then
    fail "dual-axis scroll geometry is not scrollable"
fi

V_TRACK_X=$((DUAL_X + DUAL_W - 10))
V_TRACK_Y=$((DUAL_Y + 2))
V_TRACK_W=10
V_TRACK_H=$((DUAL_H - 4 - 10))
H_TRACK_X=$((DUAL_X + 2))
H_TRACK_Y=$((DUAL_Y + DUAL_H - 10))
H_TRACK_W=$((DUAL_W - 4 - 10))
H_TRACK_H=10
H_THUMB_W=$((H_TRACK_W * DUAL_W / CONTENT_W))
if [[ "$H_THUMB_W" -lt 20 ]]; then H_THUMB_W=20; fi
V_THUMB_H=$((V_TRACK_H * DUAL_H / CONTENT_H))
if [[ "$V_THUMB_H" -lt 20 ]]; then V_THUMB_H=20; fi

H_THUMB_SX=$(((H_TRACK_X + 100) * SCALE))
H_THUMB_SY=$((H_TRACK_Y * SCALE + SHOT_Y_OFFSET + (H_TRACK_H * SCALE) / 2))
H_TRACK_SX=$(((H_TRACK_X + H_TRACK_W - 20) * SCALE))
H_TRACK_SY=$((H_THUMB_SY))
V_THUMB_SX=$(((V_TRACK_X + V_TRACK_W / 2) * SCALE))
V_THUMB_SY=$(((V_TRACK_Y + 20) * SCALE + SHOT_Y_OFFSET))
V_TRACK_SX=$((V_THUMB_SX))
V_TRACK_SY=$(((V_TRACK_Y + V_TRACK_H - 20) * SCALE + SHOT_Y_OFFSET))

H_STRIP_COLORS="$("$PYTHON" "$PIXELS" colors "$INITIAL_BMP" \
    "$((H_TRACK_X * SCALE))" "$((H_TRACK_Y * SCALE + SHOT_Y_OFFSET))" \
    "$((H_TRACK_W * SCALE))" "$((H_TRACK_H * SCALE))")"
V_STRIP_COLORS="$("$PYTHON" "$PIXELS" colors "$INITIAL_BMP" \
    "$((V_TRACK_X * SCALE))" "$((V_TRACK_Y * SCALE + SHOT_Y_OFFSET))" \
    "$((V_TRACK_W * SCALE))" "$((V_TRACK_H * SCALE))")"
H_THUMB_RGB="$("$PYTHON" "$PIXELS" sample "$INITIAL_BMP" "$H_THUMB_SX" "$H_THUMB_SY")"
H_TRACK_RGB="$("$PYTHON" "$PIXELS" sample "$INITIAL_BMP" "$H_TRACK_SX" "$H_TRACK_SY")"
V_THUMB_RGB="$("$PYTHON" "$PIXELS" sample "$INITIAL_BMP" "$V_THUMB_SX" "$V_THUMB_SY")"
V_TRACK_RGB="$("$PYTHON" "$PIXELS" sample "$INITIAL_BMP" "$V_TRACK_SX" "$V_TRACK_SY")"
if [[ "$H_STRIP_COLORS" -lt 4 || "$V_STRIP_COLORS" -lt 4 ]]; then
    fail "dual scrollbar strips are visually flat: horizontal=$H_STRIP_COLORS vertical=$V_STRIP_COLORS"
fi
if [[ "$H_THUMB_RGB" == "$H_TRACK_RGB" ]]; then
    fail "horizontal scrollbar track and thumb share one color: $H_THUMB_RGB"
fi
if [[ "$V_THUMB_RGB" == "$V_TRACK_RGB" ]]; then
    fail "vertical scrollbar track and thumb share one color: $V_THUMB_RGB"
fi
echo "PASS dual scrollbar colors horizontal=$H_STRIP_COLORS/$H_THUMB_RGB/$H_TRACK_RGB vertical=$V_STRIP_COLORS/$V_THUMB_RGB/$V_TRACK_RGB"

move_to "$((DUAL_X + 300))" "$((DUAL_Y + 150))"
state_after hover-off-state
HOVER_OFF_HASH="$(state_field framehash "$(state_line hover-off-state)")"
HOVER_OFF_SHOT="$(shot hover-off)"
HOVER_OFF_BMP="$(state_field bmp "$HOVER_OFF_SHOT")"
state_after_move_change "$((H_TRACK_X + 100))" "$((H_TRACK_Y + 5))" \
    hover-on-state "$HOVER_OFF_HASH"
HOVER_SHOT="$(shot hover-on)"
HOVER_BMP="$(state_field bmp "$HOVER_SHOT")"
H_STRIP_SX=$((H_TRACK_X * SCALE))
H_STRIP_SY=$((H_TRACK_Y * SCALE + SHOT_Y_OFFSET))
H_STRIP_SW=$((H_TRACK_W * SCALE))
H_STRIP_SH=$((H_TRACK_H * SCALE))
HOVER_DIFF_COUNT="$("$PYTHON" "$PIXELS" diff-region "$HOVER_OFF_BMP" "$HOVER_BMP" \
    "$H_STRIP_SX" "$H_STRIP_SY" "$H_STRIP_SW" "$H_STRIP_SH")"
if [[ "$HOVER_DIFF_COUNT" -eq 0 ]]; then
    fail "horizontal scrollbar hover did not change the strip"
fi
echo "PASS horizontal scrollbar hover strip-diff=$HOVER_DIFF_COUNT"

drag_thumb_x "$((H_TRACK_X + 20))" "$((H_TRACK_X + H_THUMB_W + 20))" \
    "$((H_TRACK_X + H_TRACK_W - 10))" "$((H_TRACK_Y + 5))" drag-active
DRAG_JSON="$(a11y_after drag-x)"
assert_state_between "$DRAG_JSON" x 1 1000
DRAG_SHOT="$(shot after-horizontal-drag)"
DRAG_BMP="$(state_field bmp "$DRAG_SHOT")"
RELEASED_THUMB_RGB="$("$PYTHON" "$PIXELS" sample "$DRAG_BMP" "$H_TRACK_SX" "$H_TRACK_SY")"
ACTIVE_THUMB_RGB="$("$PYTHON" "$PIXELS" sample "$OUTDIR/drag-active.bmp" "$H_TRACK_SX" "$H_TRACK_SY")"
if [[ "$RELEASED_THUMB_RGB" == "$H_TRACK_RGB" ]]; then
    fail "horizontal thumb did not move to the track end after drag"
fi
if [[ "$ACTIVE_THUMB_RGB" == "$RELEASED_THUMB_RGB" ]]; then
    fail "horizontal thumb drag did not change the active color"
fi
echo "PASS horizontal thumb drag x=$(model_field x "$DRAG_JSON") active=$ACTIVE_THUMB_RGB released=$RELEASED_THUMB_RGB"

click_at "$((H_TRACK_X + 5))" "$((H_TRACK_Y + 5))"
PAGE_LEFT_JSON="$(a11y_after page-left)"
assert_state_is "$PAGE_LEFT_JSON" x 0
click_at "$((H_TRACK_X + H_TRACK_W - 5))" "$((H_TRACK_Y + 5))"
PAGE_RIGHT_JSON="$(a11y_after page-right)"
assert_state_between "$PAGE_RIGHT_JSON" x 400 420
click_at "$((V_TRACK_X + 5))" "$((V_TRACK_Y + V_TRACK_H - 5))"
PAGE_DOWN_JSON="$(a11y_after page-down)"
assert_state_between "$PAGE_DOWN_JSON" y 200 220
click_at "$((V_TRACK_X + 5))" "$((V_TRACK_Y + 5))"
PAGE_UP_JSON="$(a11y_after page-up)"
assert_state_is "$PAGE_UP_JSON" y 0
echo "PASS dual scrollbar track paging horizontal and vertical"

click_at "$((H_TRACK_X + 5))" "$((H_TRACK_Y + 5))"
assert_state_is "$(a11y_after reset-x)" x 0
scroll_x_at "$((DUAL_X + 100))" "$((DUAL_Y + 100))" -40
WHEEL_X_JSON="$(a11y_after wheel-x)"
assert_state_is "$WHEEL_X_JSON" x 40
assert_state_is "$WHEEL_X_JSON" y 0
scroll_at "$((DUAL_X + 101))" "$((DUAL_Y + 100))" -40
WHEEL_Y_JSON="$(a11y_after wheel-y)"
assert_state_is "$WHEEL_Y_JSON" x 40
assert_state_is "$WHEEL_Y_JSON" y 40
echo "PASS horizontal and vertical wheel deltas route independently"

click_at "$((H_TRACK_X + 5))" "$((H_TRACK_Y + 5))"
assert_state_is "$(a11y_after reset-x2)" x 0
click_at "$((V_TRACK_X + 5))" "$((V_TRACK_Y + 5))"
assert_state_is "$(a11y_after reset-y2)" y 0
click_at "$((BUTTON_X + BUTTON_W / 2))" "$((BUTTON_Y + BUTTON_H / 2))"
press_key right
KEY_RIGHT_JSON="$(a11y_after key-right)"
assert_state_is "$KEY_RIGHT_JSON" x 40
assert_state_is "$KEY_RIGHT_JSON" y 0
press_key down
KEY_DOWN_JSON="$(a11y_after key-down)"
assert_state_is "$KEY_DOWN_JSON" x 40
assert_state_is "$KEY_DOWN_JSON" y 40
press_key home
KEY_HOME_JSON="$(a11y_after key-home)"
assert_state_is "$KEY_HOME_JSON" x 40
assert_state_is "$KEY_HOME_JSON" y 0
press_key end
KEY_END_JSON="$(a11y_after key-end)"
assert_state_is "$KEY_END_JSON" x 40
assert_state_is "$KEY_END_JSON" y 270
press_key left
KEY_LEFT_JSON="$(a11y_after key-left)"
assert_state_is "$KEY_LEFT_JSON" x 0
assert_state_is "$KEY_LEFT_JSON" y 270
press_key up
KEY_UP_JSON="$(a11y_after key-up)"
assert_state_is "$KEY_UP_JSON" x 0
assert_state_is "$KEY_UP_JSON" y 230
echo "PASS keyboard Left/Right x routing, Up/Down y routing, Home/End vertical-first"

click_at "$((H_TRACK_X + 5))" "$((H_TRACK_Y + 5))"
click_at "$((V_TRACK_X + 5))" "$((V_TRACK_Y + 5))"
scroll_at "$ALL_Z_X" "$ALL_Z_Y" 1000
state_after final
shot final >/dev/null
echo "PASS native layout maturity screenshots: initial.png z-priority.png sticky-initial.png sticky-crossed.png hover.png after-horizontal-drag.png final.png"

mkdir -p "$ROOT/docs/screenshots/readme"
cp "$OUTDIR/initial.png" "$ROOT/docs/screenshots/readme/native-layout-maturity.png"
cp "$LOG" "$EVIDENCE/native-layout-maturity-smoke.log"
cp "$CONTROL" "$EVIDENCE/native-layout-maturity-controls.log"
cp "$OUTDIR/initial.stats.txt" "$EVIDENCE/native-layout-maturity-initial-pixels.txt"
cp "$OUTDIR/z-priority.png" "$EVIDENCE/native-layout-maturity-z-priority.png"
cp "$OUTDIR/sticky-crossed.png" "$EVIDENCE/native-layout-maturity-sticky.png"
cp "$OUTDIR/hover-on.png" "$EVIDENCE/native-layout-maturity-hover.png"
cp "$OUTDIR/after-horizontal-drag.png" "$EVIDENCE/native-layout-maturity-horizontal-drag.png"
cp "$OUTDIR/final.png" "$EVIDENCE/native-layout-maturity-final.png"
echo "PASS README screenshot docs/screenshots/readme/native-layout-maturity.png"
echo "PASS logs $EVIDENCE/native-layout-maturity-smoke.log"
