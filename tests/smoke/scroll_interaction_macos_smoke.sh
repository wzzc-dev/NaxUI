#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/scroll_interaction_smoke}"
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/scroll_interaction}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Scroll Interaction}"
INITIAL_W=860
INITIAL_H=700

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS scroll smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: smoke binary not found at $BIN" >&2
    echo "       build examples/scroll_interaction with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
    exit 2
fi
for tool in screencapture sips xcrun python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS scroll smoke test" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR"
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
    grep -F "SMOKE state label=$1" "$LOG" | tail -n 1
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

model_is() {
    local key="$1"
    local expected="$2"
    local json="$3"
    local actual
    actual="$(model_field "$key" "$json")"
    if [[ "$actual" != "$expected" ]]; then
        fail "model $key=$actual, expected $expected (json=$json)"
    fi
}

path_bounds() {
    local path="$1"
    local json="$2"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" path "$path"
}

state_after() {
    local label="$1"
    control "state $label"
    wait_log "SMOKE state label=$label"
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

a11y_after() {
    local label="$1"
    control "a11y $label"
    wait_log "SMOKE a11y label=$label"
    a11y_json "$label"
}

click_at() {
    local x="$1"
    local y="$2"
    control "click $x $y"
    wait_log "SMOKE action=click x=$x y=$y"
    sleep 0.2
}

move_to() {
    local x="$1"
    local y="$2"
    control "move $x $y"
    wait_log "SMOKE action=move x=$x y=$y"
    sleep 0.5
}

press_key() {
    local name="$1"
    control "key $name"
    wait_log "SMOKE action=key name=$name"
    sleep 0.2
}

drag_thumb() {
    local x="$1"
    local from_y="$2"
    local to_y="$3"
    local capture_label="${4:-}"
    control "down $x $from_y"
    wait_log "SMOKE action=down x=$x y=$from_y"
    control "dragmove $x $to_y"
    wait_log "SMOKE action=dragmove x=$x y=$to_y"
    if [[ -n "$capture_label" ]]; then
        state_after "$capture_label"
        shot "$capture_label" >/dev/null
    fi
    control "up $x $to_y"
    wait_log "SMOKE action=up x=$x y=$to_y"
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

echo "== launch real Cocoa scroll-interaction window =="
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
model_is inner 0 "$INITIAL_JSON"
model_is outer 0 "$INITIAL_JSON"
model_is tree 0 "$INITIAL_JSON"

read -r OUTER_X OUTER_Y OUTER_W OUTER_H <<<"$(path_bounds 0.3 "$INITIAL_JSON")"
read -r INNER_X INNER_Y INNER_W INNER_H <<<"$(path_bounds 0.3.0 "$INITIAL_JSON")"
read -r BUTTON_X BUTTON_Y BUTTON_W BUTTON_H <<<"$(path_bounds 0.3.0.0 "$INITIAL_JSON")"
if [[ "$OUTER_W" -lt 100 || "$OUTER_H" -lt 100 ||
      "$INNER_W" -lt 100 || "$INNER_H" -lt 50 ||
      "$BUTTON_W" -le 0 || "$BUTTON_H" -le 0 ]]; then
    fail "scroll containers or focus button have empty bounds"
fi

INITIAL_SHOT="$(shot initial)"
INITIAL_BMP="$(state_field bmp "$INITIAL_SHOT")"
INITIAL_SHOT_H="$(state_field height "$INITIAL_SHOT")"
INITIAL_SHOT_W="$(state_field width "$INITIAL_SHOT")"
if [[ "$INITIAL_SHOT_W" != "$((CONTENT_W * SCALE))" ]]; then
    fail "initial screenshot width $INITIAL_SHOT_W, expected $((CONTENT_W * SCALE))"
fi
SHOT_Y_OFFSET=$((INITIAL_SHOT_H - CONTENT_H * SCALE))

TRACK_X=$((OUTER_X + OUTER_W - 10))
TRACK_Y=$((OUTER_Y + 2))
TRACK_W=10
TRACK_H=$((OUTER_H - 4))
SX=$((TRACK_X * SCALE))
SY=$((TRACK_Y * SCALE + SHOT_Y_OFFSET))
SW=$((TRACK_W * SCALE))
SH=$((TRACK_H * SCALE))
THUMB_SX=$((SX + SW / 2))
THUMB_SY=$((SY + 10 * SCALE))
TRACK_SX=$((SX + SW / 2))
TRACK_SY=$((SY + SH - 20 * SCALE))

STRIP_COLORS="$("$PYTHON" "$PIXELS" colors "$INITIAL_BMP" "$SX" "$SY" "$SW" "$SH")"
THUMB_RGB="$("$PYTHON" "$PIXELS" sample "$INITIAL_BMP" "$THUMB_SX" "$THUMB_SY")"
TRACK_RGB="$("$PYTHON" "$PIXELS" sample "$INITIAL_BMP" "$TRACK_SX" "$TRACK_SY")"
if [[ "$STRIP_COLORS" -lt 4 ]]; then
    fail "outer scrollbar strip has only $STRIP_COLORS colors"
fi
if [[ "$THUMB_RGB" == "$TRACK_RGB" ]]; then
    fail "outer scrollbar track and thumb share one color: $THUMB_RGB"
fi
echo "PASS visible custom scrollbar colors=$STRIP_COLORS thumb=$THUMB_RGB track=$TRACK_RGB"

move_to "$((OUTER_X + OUTER_W - 30))" "$((OUTER_Y + 10))"
state_after hover-off-state
HOVER_OFF_HASH="$(state_field framehash "$(state_line hover-off-state)")"
HOVER_OFF_SHOT="$(shot hover-off)"
HOVER_OFF_BMP="$(state_field bmp "$HOVER_OFF_SHOT")"
state_after_move_change "$((TRACK_X + 5))" "$((TRACK_Y + 8))" \
    hover-on-state "$HOVER_OFF_HASH"
HOVER_SHOT="$(shot hover)"
HOVER_BMP="$(state_field bmp "$HOVER_SHOT")"
read -r DIFF_X0 DIFF_Y0 DIFF_X1 DIFF_Y1 DIFF_COUNT <<<"$(
    "$PYTHON" "$PIXELS" diff "$HOVER_OFF_BMP" "$HOVER_BMP"
)"
if [[ "$DIFF_COUNT" -eq 0 ]]; then
    fail "scrollbar hover did not change the framebuffer"
fi
if ((DIFF_X0 < SX - 2 || DIFF_X1 > SX + SW + 2 ||
     DIFF_Y0 < SY - 2 || DIFF_Y1 > SY + SH + 2)); then
    fail "scrollbar hover diff escaped the strip: $DIFF_X0,$DIFF_Y0,$DIFF_X1,$DIFF_Y1"
fi
echo "PASS scrollbar hover feedback diff=$DIFF_X0,$DIFF_Y0,$DIFF_X1,$DIFF_Y1 count=$DIFF_COUNT"

DRAG_X=$((TRACK_X + 5))
DRAG_FROM_Y=$((TRACK_Y + 10))
DRAG_TO_Y=$((TRACK_Y + TRACK_H - 10))
drag_thumb "$DRAG_X" "$DRAG_FROM_Y" "$DRAG_TO_Y" drag-active
state_after drag
DRAG_JSON="$(a11y_after drag)"
DRAG_LIMIT="$(model_field outer "$DRAG_JSON")"
if [[ "$DRAG_LIMIT" -le 0 ]]; then
    fail "thumb drag did not scroll the outer container: outer=$DRAG_LIMIT"
fi
model_is inner 0 "$DRAG_JSON"
DRAG_SHOT="$(shot after-drag)"
DRAG_BMP="$(state_field bmp "$DRAG_SHOT")"
DRAG_BOTTOM_RGB="$("$PYTHON" "$PIXELS" sample "$DRAG_BMP" "$TRACK_SX" "$TRACK_SY")"
DRAG_ACTIVE_BMP="$OUTDIR/drag-active.bmp"
DRAG_ACTIVE_RGB="$("$PYTHON" "$PIXELS" sample "$DRAG_ACTIVE_BMP" "$TRACK_SX" "$TRACK_SY")"
if [[ "$DRAG_BOTTOM_RGB" == "$TRACK_RGB" ]]; then
    fail "thumb did not move to the bottom of the track after drag"
fi
if [[ "$DRAG_ACTIVE_RGB" == "$DRAG_BOTTOM_RGB" ]]; then
    fail "thumb drag did not change the active-drag color"
fi
echo "PASS thumb drag outer=$DRAG_LIMIT active=$DRAG_ACTIVE_RGB released=$DRAG_BOTTOM_RGB"

click_at "$DRAG_X" "$((TRACK_Y + 6))"
state_after page-up
PAGE_UP_JSON="$(a11y_after page-up)"
model_is outer 0 "$PAGE_UP_JSON"
model_is inner 0 "$PAGE_UP_JSON"
echo "PASS track click pages up to the boundary"

read -r TREE_ROOT_X TREE_ROOT_Y TREE_ROOT_W TREE_ROOT_H <<<"$(
    path_bounds 0.3.3.0 "$PAGE_UP_JSON"
)"
click_at "$((TRACK_X + 5))" "$((TREE_ROOT_Y + 10))"
state_after strip-over-tree
STRIP_JSON="$(a11y_after strip-over-tree)"
STRIP_OUTER="$(model_field outer "$STRIP_JSON")"
model_is tree 0 "$STRIP_JSON"
if [[ "$STRIP_OUTER" -le 0 ]]; then
    fail "track click over tree content did not page the scroll container"
fi
click_at "$DRAG_X" "$((TRACK_Y + 6))"
state_after reset-top
RESET_JSON="$(a11y_after reset-top)"
model_is outer 0 "$RESET_JSON"
echo "PASS scrollbar consumes clicks that overlap content"

click_at "$((BUTTON_X + BUTTON_W / 2))" "$((BUTTON_Y + BUTTON_H / 2))"
press_key down
DOWN1="$(a11y_after down1)"
model_is inner 40 "$DOWN1"
model_is outer 0 "$DOWN1"
press_key down
DOWN2="$(a11y_after down2)"
model_is inner 80 "$DOWN2"
model_is outer 0 "$DOWN2"
press_key down
DOWN3="$(a11y_after down3)"
model_is inner 90 "$DOWN3"
model_is outer 30 "$DOWN3"
echo "PASS nested keyboard Down consumes inner then parent actual deltas"

press_key pageup
PU1="$(a11y_after pageup1)"
model_is inner 30 "$PU1"
model_is outer 30 "$PU1"
press_key pageup
PU2="$(a11y_after pageup2)"
model_is inner 0 "$PU2"
model_is outer 0 "$PU2"
press_key pageup
PU3="$(a11y_after pageup3)"
model_is inner 0 "$PU3"
model_is outer 0 "$PU3"
echo "PASS PageUp consumes inner then parent without duplicate delta"

press_key end
END1="$(a11y_after end1)"
model_is inner 90 "$END1"
model_is outer 0 "$END1"
press_key end
END2="$(a11y_after end2)"
model_is inner 90 "$END2"
model_is outer 195 "$END2"
ROOT_Y_BEFORE="$(printf '%s' "$END2" | "$PYTHON" -c 'import json,sys; print(json.load(sys.stdin)["y"])')"
press_key end
END3="$(a11y_after end3)"
model_is inner 90 "$END3"
model_is outer 195 "$END3"
ROOT_Y_AFTER="$(printf '%s' "$END3" | "$PYTHON" -c 'import json,sys; print(json.load(sys.stdin)["y"])')"
if [[ "$ROOT_Y_AFTER" -ge "$ROOT_Y_BEFORE" ]]; then
    fail "End did not fall back to the root: y $ROOT_Y_BEFORE -> $ROOT_Y_AFTER"
fi
echo "PASS End reaches nested bounds and falls back to root"

press_key home
a11y_after home1 >/dev/null
press_key home
a11y_after home2 >/dev/null
press_key home
HOME3="$(a11y_after home3)"
model_is inner 0 "$HOME3"
model_is outer 0 "$HOME3"
ROOT_Y_HOME="$(printf '%s' "$HOME3" | "$PYTHON" -c 'import json,sys; print(json.load(sys.stdin)["y"])')"
if [[ "$ROOT_Y_HOME" != "$ROOT_Y_BEFORE" ]]; then
    fail "Home did not restore the root: y $ROOT_Y_HOME, expected $ROOT_Y_BEFORE"
fi
echo "PASS Home unwinds inner, parent, then root"

press_key pagedown
PD1="$(a11y_after pagedown1)"
model_is inner 60 "$PD1"
model_is outer 0 "$PD1"
press_key pagedown
PD2="$(a11y_after pagedown2)"
model_is inner 90 "$PD2"
model_is outer 30 "$PD2"
echo "PASS PageDown consumes inner then parent actual deltas"

read -r INPUT_X INPUT_Y INPUT_W INPUT_H <<<"$(path_bounds 0.3.1 "$PD2")"
click_at "$((INPUT_X + INPUT_W / 2))" "$((INPUT_Y + INPUT_H / 2))"
press_key down
INPUT_DOWN="$(a11y_after input-down)"
model_is inner 90 "$INPUT_DOWN"
model_is outer 30 "$INPUT_DOWN"
echo "PASS text input keeps its keyboard handling"

read -r TREE_X TREE_Y TREE_W TREE_H <<<"$(path_bounds 0.3.3.0 "$INPUT_DOWN")"
click_at "$((TREE_X + TREE_W / 2))" "$((TREE_Y + TREE_H / 2))"
press_key down
TREE_DOWN="$(a11y_after tree-down)"
model_is inner 90 "$TREE_DOWN"
model_is outer 30 "$TREE_DOWN"
echo "PASS tree keeps its keyboard handling"

read -r SELECT_X SELECT_Y SELECT_W SELECT_H <<<"$(path_bounds 0.3.2 "$TREE_DOWN")"
click_at "$((SELECT_X + SELECT_W / 2))" "$((SELECT_Y + SELECT_H / 2))"
SELECT_SHOT="$(shot select-popup)"
press_key down
SELECT_DOWN="$(a11y_after select-down)"
model_is inner 90 "$SELECT_DOWN"
model_is outer 30 "$SELECT_DOWN"
press_key escape
echo "PASS select popup keeps its keyboard handling and does not scroll"

KEYBOARD_SHOT="$(shot keyboard)"
echo "PASS native scroll smoke screenshots: initial.png hover-off.png hover.png after-drag.png select-popup.png keyboard.png"

mkdir -p "$ROOT/docs/screenshots/readme"
cp "$OUTDIR/hover-off.png" "$ROOT/docs/screenshots/readme/native-scroll-interaction.png"
echo "PASS README screenshot docs/screenshots/readme/native-scroll-interaction.png"
echo "PASS logs $LOG"
