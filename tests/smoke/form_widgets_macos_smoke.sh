#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/form_widgets_smoke}"
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/form_widgets}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Form Widgets}"
INITIAL_W=720
INITIAL_H=920

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: smoke binary not found at $BIN" >&2
    echo "       build examples/form_widgets with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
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

bounds_of() {
    local role="$1"
    local label="$2"
    local json="$3"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" bounds "$role" "$label"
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

state_after() {
    local label="$1"
    control "state $label"
    wait_log "SMOKE state label=$label"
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
    sleep 0.25
}

press_key() {
    local name="$1"
    control "key $name"
    wait_log "SMOKE action=key name=$name"
    sleep 0.2
}

type_text() {
    local text="$1"
    control "type $text"
    wait_log "SMOKE action=type text=$text"
    sleep 0.25
}

drag_to() {
    local x1="$1"
    local y1="$2"
    local x2="$3"
    local y2="$4"
    control "drag $x1 $y1 $x2 $y2"
    wait_log "SMOKE action=drag x1=$x1 y1=$y1 x2=$x2 y2=$y2"
    sleep 0.35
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

echo "== launch real Cocoa form-widget window =="
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_CONTROL_FILE="$CONTROL" "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!

wait_log "macOS window id=" 20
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
if [[ "${NAXUI_SMOKE_ALLOW_COREGRAPHICS:-0}" == "1" ]]; then
    wait_log "RENDER backend=" 20
else
    wait_log "RENDER backend=metal first-frame=1" 20
fi
RENDER_LINE="$(grep '^RENDER backend=' "$LOG" | tail -n 1)"
if [[ "$RENDER_LINE" == *"backend=metal first-frame=1"* ]]; then
    RENDER_EXPECTED="metal"
elif [[ "${NAXUI_SMOKE_ALLOW_COREGRAPHICS:-0}" == "1" &&
        "$RENDER_LINE" == *"backend=coregraphics"* ]]; then
    RENDER_EXPECTED="coregraphics"
else
    fail "Metal did not present a drawable first frame: $RENDER_LINE"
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

state_after initial
INITIAL_STATE="$(state_line initial)"
CONTENT="$(state_field content "$INITIAL_STATE")"
CONTENT_W="${CONTENT%x*}"
CONTENT_H="${CONTENT#*x}"
SCALE="$(state_field scale "$INITIAL_STATE")"
INITIAL_HASH="$(state_field framehash "$INITIAL_STATE")"
INITIAL_RENDER="$(state_field render "$INITIAL_STATE")"
if [[ "$CONTENT_W" != "$INITIAL_W" || "$CONTENT_H" != "$INITIAL_H" ]]; then
    fail "initial content ${CONTENT}, expected ${INITIAL_W}x${INITIAL_H}"
fi
if [[ "$SCALE" -lt 1 ]]; then
    fail "invalid backing scale $SCALE"
fi
if [[ "$INITIAL_RENDER" != "$RENDER_EXPECTED" ]]; then
    fail "initial present backend '$INITIAL_RENDER', expected '$RENDER_EXPECTED'"
fi
echo "PASS initial state $INITIAL_STATE"

INITIAL_JSON="$(a11y_after initial)"
model_is radio 0 "$INITIAL_JSON"
model_is switch off "$INITIAL_JSON"
model_is slider 40 "$INITIAL_JSON"
model_is select Apple "$INITIAL_JSON"
model_is tree 1 "$INITIAL_JSON"
model_is open open "$INITIAL_JSON"

control "a11y-native initial"
wait_log "SMOKE a11y-native label=initial"
for pattern in \
    "root-role=AXGroup" \
    "role=AXRadioGroup label=Plan" \
    "role=AXCheckBox label=Notifications" \
    "role=AXSlider label=Volume" \
    "role=AXComboBox label=Fruit" \
    "role=AXOutline label=Files"; do
    if ! grep -Fq "$pattern" "$LOG"; then
        fail "native accessibility tree is missing: $pattern"
    fi
done
if ! printf '%s' "$INITIAL_JSON" |
        "$PYTHON" -c 'import json,sys
d=json.load(sys.stdin)
def walk(n):
    yield n
    for c in n["children"]:
        yield from walk(c)
nodes=list(walk(d))
assert any(n["role"]=="radio" and n["label"]=="Alpha" and n["checked"] for n in nodes)
assert any(n["role"]=="tree" and n["label"]=="Files" for n in nodes)
assert any(n["role"]=="treeitem" and n["label"]=="Root" and n["expanded"] for n in nodes)
assert any(n["role"]=="treeitem" and n["label"]=="Leaf A" and n["selected"] for n in nodes)
assert any(n["role"]=="treeitem" and n["label"]=="Disabled leaf" and not n["enabled"] for n in nodes)'; then
    fail "initial a11y JSON lacks radio/tree roles or states"
fi
echo "PASS native accessibility roles and states"

read -r RADIO_X RADIO_Y RADIO_W RADIO_H <<<"$(bounds_of radio Bravo "$INITIAL_JSON")"
read -r SWITCH_X SWITCH_Y SWITCH_W SWITCH_H <<<"$(bounds_of switch Notifications "$INITIAL_JSON")"
read -r SLIDER_X SLIDER_Y SLIDER_W SLIDER_H <<<"$(bounds_of slider Volume "$INITIAL_JSON")"
read -r SELECT_X SELECT_Y SELECT_W SELECT_H <<<"$(bounds_of combobox Fruit "$INITIAL_JSON")"
read -r SEARCH_X SEARCH_Y SEARCH_W SEARCH_H <<<"$(bounds_of combobox 'Search fruit' "$INITIAL_JSON")"
read -r MULTI_X MULTI_Y MULTI_W MULTI_H <<<"$(bounds_of combobox 'Fruit picks' "$INITIAL_JSON")"
read -r ROOT_X ROOT_Y ROOT_W ROOT_H <<<"$(bounds_of treeitem Root "$INITIAL_JSON")"
read -r LEAF_B_X LEAF_B_Y LEAF_B_W LEAF_B_H <<<"$(bounds_of treeitem 'Leaf B' "$INITIAL_JSON")"
for dimensions in \
    "$RADIO_W $RADIO_H" "$SWITCH_W $SWITCH_H" "$SLIDER_W $SLIDER_H" \
    "$SELECT_W $SELECT_H" "$SEARCH_W $SEARCH_H" "$MULTI_W $MULTI_H" \
    "$ROOT_W $ROOT_H" "$LEAF_B_W $LEAF_B_H"; do
    set -- $dimensions
    if [[ "$1" -le 0 || "$2" -le 0 ]]; then
        fail "accessibility bounds are empty: $dimensions"
    fi
done

INITIAL_SHOT="$(shot initial)"
INITIAL_SHOT_W="$(state_field width "$INITIAL_SHOT")"
INITIAL_SHOT_H="$(state_field height "$INITIAL_SHOT")"
INITIAL_SHOT_HASH="$(state_field hash "$INITIAL_SHOT")"
if [[ "$INITIAL_SHOT_W" != "$((CONTENT_W * SCALE))" ]]; then
    fail "initial screenshot width $INITIAL_SHOT_W, expected $((CONTENT_W * SCALE))"
fi
if [[ "$INITIAL_SHOT_H" -le "$((CONTENT_H * SCALE))" ]]; then
    fail "initial screenshot lacks window chrome: $INITIAL_SHOT_H"
fi
echo "PASS initial screenshot $INITIAL_SHOT"

click_at "$((RADIO_X + RADIO_W / 2))" "$((RADIO_Y + RADIO_H / 2))"
state_after after-radio
RADIO_STATE="$(state_line after-radio)"
RADIO_HASH="$(state_field framehash "$RADIO_STATE")"
if [[ "$RADIO_HASH" == "$INITIAL_HASH" ]]; then
    fail "radio click did not repaint"
fi
RADIO_JSON="$(a11y_after after-radio)"
model_is radio 1 "$RADIO_JSON"
model_is switch off "$RADIO_JSON"
RADIO_SHOT="$(shot after-radio)"
echo "PASS radio click radio=1 framebuffer=$RADIO_HASH shot=$RADIO_SHOT"

press_key down
state_after after-radio-down
model_is radio 2 "$(a11y_after after-radio-down)"
press_key right
state_after after-radio-right
model_is radio 0 "$(a11y_after after-radio-right)"
press_key up
state_after after-radio-up
model_is radio 2 "$(a11y_after after-radio-up)"
press_key left
state_after after-radio-left
model_is radio 1 "$(a11y_after after-radio-left)"
press_key end
state_after after-radio-end
RADIO_END_JSON="$(a11y_after after-radio-end)"
model_is radio 2 "$RADIO_END_JSON"
RADIO_KEYS_SHOT="$(shot after-radio-keys)"
press_key home
state_after after-radio-home
model_is radio 0 "$(a11y_after after-radio-home)"
press_key space
state_after after-radio-space
model_is radio 0 "$(a11y_after after-radio-space)"
echo "PASS radio roving Down/Right/Up/Left/End/Home/Space skips disabled Delta shot=$RADIO_KEYS_SHOT"

click_at "$((SWITCH_X + SWITCH_W / 2))" "$((SWITCH_Y + SWITCH_H / 2))"
state_after after-switch
SWITCH_STATE="$(state_line after-switch)"
SWITCH_HASH="$(state_field framehash "$SWITCH_STATE")"
if [[ "$SWITCH_HASH" == "$RADIO_HASH" ]]; then
    fail "switch click did not repaint"
fi
SWITCH_JSON="$(a11y_after after-switch)"
model_is switch on "$SWITCH_JSON"
SWITCH_SHOT="$(shot after-switch)"
echo "PASS switch click switch=on framebuffer=$SWITCH_HASH shot=$SWITCH_SHOT"

press_key space
state_after after-switch-space
SWITCH_SPACE_JSON="$(a11y_after after-switch-space)"
model_is switch off "$SWITCH_SPACE_JSON"
press_key enter
state_after after-switch-enter
SWITCH_ENTER_JSON="$(a11y_after after-switch-enter)"
model_is switch on "$SWITCH_ENTER_JSON"
echo "PASS switch keyboard Space/Enter toggles"

SLIDER_Y_MID=$((SLIDER_Y + SLIDER_H / 2))
drag_to "$((SLIDER_X + 10))" "$SLIDER_Y_MID" \
    "$((SLIDER_X + SLIDER_W - 20))" "$SLIDER_Y_MID"
state_after after-slider-drag
SLIDER_STATE="$(state_line after-slider-drag)"
SLIDER_HASH="$(state_field framehash "$SLIDER_STATE")"
if [[ "$SLIDER_HASH" == "$SWITCH_HASH" ]]; then
    fail "slider drag did not repaint"
fi
SLIDER_JSON="$(a11y_after after-slider-drag)"
SLIDER_VALUE="$(model_field slider "$SLIDER_JSON")"
if [[ "$SLIDER_VALUE" -le 40 || "$SLIDER_VALUE" -gt 100 ]]; then
    fail "slider drag value $SLIDER_VALUE, expected >40 and <=100"
fi
if ((SLIDER_VALUE % 5 != 0)); then
    fail "slider drag value $SLIDER_VALUE is not quantized to step 5"
fi
SLIDER_SHOT="$(shot after-slider-drag)"
echo "PASS slider drag value=$SLIDER_VALUE framebuffer=$SLIDER_HASH shot=$SLIDER_SHOT"

press_key home
state_after after-slider-home
model_is slider 0 "$(a11y_after after-slider-home)"
press_key right
state_after after-slider-right
model_is slider 5 "$(a11y_after after-slider-right)"
press_key left
state_after after-slider-left
model_is slider 0 "$(a11y_after after-slider-left)"
press_key end
state_after after-slider-end
model_is slider 100 "$(a11y_after after-slider-end)"
press_key pageup
state_after after-slider-pageup
model_is slider 75 "$(a11y_after after-slider-pageup)"
press_key pagedown
state_after after-slider-pagedown
SLIDER_KEYS_JSON="$(a11y_after after-slider-pagedown)"
model_is slider 100 "$SLIDER_KEYS_JSON"
SLIDER_KEYS_SHOT="$(shot after-slider-keys)"
echo "PASS slider keys Home/arrow/End/PageUp/PageDown shot=$SLIDER_KEYS_SHOT"

click_at "$((SELECT_X + SELECT_W / 2))" "$((SELECT_Y + SELECT_H / 2))"
state_after after-select-open
SELECT_OPEN_STATE="$(state_line after-select-open)"
SELECT_OPEN_HASH="$(state_field framehash "$SELECT_OPEN_STATE")"
if [[ "$SELECT_OPEN_HASH" == "$(state_field framehash "$(state_line after-slider-pagedown)")" ]]; then
    fail "select did not paint an expanded option list"
fi
SELECT_OPEN_SHOT="$(shot after-select-open)"
echo "PASS select popup painted framebuffer=$SELECT_OPEN_HASH shot=$SELECT_OPEN_SHOT"

SELECT_OPTION_Y=$((SELECT_Y + SELECT_H + 2 + 4 + 30 + 15))
click_at "$((SELECT_X + SELECT_W / 2))" "$SELECT_OPTION_Y"
state_after after-select
SELECT_JSON="$(a11y_after after-select)"
model_is select Banana "$SELECT_JSON"
SELECT_SHOT="$(shot after-select)"
echo "PASS select click Banana shot=$SELECT_SHOT"

click_at "$((SELECT_X + SELECT_W / 2))" "$((SELECT_Y + SELECT_H / 2))"
state_after after-select-key-open
press_key down
state_after after-select-key-down
press_key enter
state_after after-select-key
SELECT_KEY_JSON="$(a11y_after after-select-key)"
model_is select Cherry "$SELECT_KEY_JSON"
echo "PASS select keyboard Down/Enter selects Cherry"

click_at "$((SEARCH_X + SEARCH_W / 2))" "$((SEARCH_Y + SEARCH_H / 2))"
state_after after-search-open
SEARCH_OPEN_HASH="$(state_field framehash "$(state_line after-search-open)")"
SEARCH_OPEN_SHOT="$(shot after-search-open)"
type_text AP
state_after after-search-filter
SEARCH_FILTER_HASH="$(state_field framehash "$(state_line after-search-filter)")"
if [[ "$SEARCH_FILTER_HASH" == "$SEARCH_OPEN_HASH" ]]; then
    fail "search query did not repaint the filtered popup"
fi
SEARCH_FILTER_SHOT="$(shot after-search-filter)"
press_key down
state_after after-search-down
press_key enter
state_after after-search-select
SEARCH_SELECT_JSON="$(a11y_after after-search-select)"
model_is search Apricot "$SEARCH_SELECT_JSON"
SEARCH_SELECT_SHOT="$(shot after-search-select)"
echo "PASS searchable select filters AP, Down/Enter selects original index 3 shot=$SEARCH_FILTER_SHOT"

click_at "$((SEARCH_X + SEARCH_W / 2))" "$((SEARCH_Y + SEARCH_H / 2))"
state_after after-search-no-match-open
type_text zz
state_after after-search-no-match
SEARCH_NO_MATCH_HASH="$(state_field framehash "$(state_line after-search-no-match)")"
if [[ "$SEARCH_NO_MATCH_HASH" == "$SEARCH_FILTER_HASH" ]]; then
    fail "no-match search query did not repaint the popup"
fi
SEARCH_NO_MATCH_SHOT="$(shot after-search-no-match)"
model_is search Apricot "$(a11y_after after-search-no-match)"
press_key backspace
state_after after-search-backspace-one
press_key backspace
state_after after-search-backspace
SEARCH_BACKSPACE_HASH="$(state_field framehash "$(state_line after-search-backspace)")"
if [[ "$SEARCH_BACKSPACE_HASH" == "$SEARCH_NO_MATCH_HASH" ]]; then
    fail "Backspace did not repaint the search popup"
fi
SEARCH_BACKSPACE_SHOT="$(shot after-search-backspace)"
press_key escape
state_after after-search-cancel
model_is search Apricot "$(a11y_after after-search-cancel)"
echo "PASS searchable no-match state and Backspace shot=$SEARCH_NO_MATCH_SHOT backspace=$SEARCH_BACKSPACE_SHOT"

click_at "$((MULTI_X + MULTI_W / 2))" "$((MULTI_Y + MULTI_H / 2))"
state_after after-multi-open
MULTI_OPEN_SHOT="$(shot after-multi-open)"
MULTI_ROW=$((MULTI_Y + MULTI_H + 2 + 4))
click_at "$((MULTI_X + MULTI_W / 2))" "$((MULTI_ROW + 30 + 15))"
state_after after-multi-toggle-on
model_is multi 0,1,2 "$(a11y_after after-multi-toggle-on)"
click_at "$((MULTI_X + MULTI_W / 2))" "$((MULTI_ROW + 30 + 15))"
state_after after-multi-toggle-off
MULTI_TOGGLE_JSON="$(a11y_after after-multi-toggle-off)"
model_is multi 0,2 "$MULTI_TOGGLE_JSON"
press_key space
state_after after-multi-space
model_is multi 0,1,2 "$(a11y_after after-multi-space)"
MULTI_TOGGLE_SHOT="$(shot after-multi-toggle)"
press_key enter
state_after after-multi-confirm
model_is multi 0,1,2 "$(a11y_after after-multi-confirm)"
click_at "$((MULTI_X + MULTI_W / 2))" "$((MULTI_Y + MULTI_H / 2))"
state_after after-multi-reopen
MULTI_REOPEN_JSON="$(a11y_after after-multi-reopen)"
model_is multi 0,1,2 "$MULTI_REOPEN_JSON"
MULTI_REOPEN_HASH="$(state_field framehash "$(state_line after-multi-reopen)")"
if [[ "$MULTI_REOPEN_HASH" == "$(state_field framehash "$(state_line after-multi-confirm)")" ]]; then
    fail "reopened multi popup did not repaint"
fi
MULTI_REOPEN_SHOT="$(shot after-multi-reopen)"
press_key escape
state_after after-multi-close
model_is multi 0,1,2 "$(a11y_after after-multi-close)"
echo "PASS multi click/Space toggle, sorted state, Enter close, reopen preserved shot=$MULTI_TOGGLE_SHOT reopen=$MULTI_REOPEN_SHOT"

click_at "$((LEAF_B_X + LEAF_B_W / 2))" "$((LEAF_B_Y + LEAF_B_H / 2))"
state_after after-tree-select
TREE_JSON="$(a11y_after after-tree-select)"
model_is tree 2 "$TREE_JSON"
TREE_SHOT="$(shot after-tree-select)"
echo "PASS tree click selects Leaf B shot=$TREE_SHOT"

press_key up
state_after after-tree-up
press_key enter
state_after after-tree-enter
model_is tree 1 "$(a11y_after after-tree-enter)"
echo "PASS tree Up/Enter selects Leaf A"

click_at "$((ROOT_X + ROOT_W / 2))" "$((ROOT_Y + ROOT_H / 2))"
state_after after-tree-root
model_is tree 0 "$(a11y_after after-tree-root)"
press_key down
state_after after-tree-down
press_key enter
state_after after-tree-down-enter
model_is tree 1 "$(a11y_after after-tree-down-enter)"
echo "PASS tree Down/Enter selects first visible child"

press_key left
state_after after-tree-left
press_key left
state_after after-tree-collapse
TREE_COLLAPSED_JSON="$(a11y_after after-tree-collapse)"
model_is open closed "$TREE_COLLAPSED_JSON"
TREE_COLLAPSED_SHOT="$(shot after-tree-collapse)"
echo "PASS tree Left collapses root shot=$TREE_COLLAPSED_SHOT"

press_key right
state_after after-tree-expanded
TREE_EXPANDED_JSON="$(a11y_after after-tree-expanded)"
model_is open open "$TREE_EXPANDED_JSON"
read -r DISABLED_X DISABLED_Y DISABLED_W DISABLED_H <<<"$(bounds_of treeitem 'Disabled leaf' "$TREE_EXPANDED_JSON")"
click_at "$((DISABLED_X + DISABLED_W / 2))" "$((DISABLED_Y + DISABLED_H / 2))"
state_after after-tree-disabled
TREE_DISABLED_JSON="$(a11y_after after-tree-disabled)"
model_is tree 1 "$TREE_DISABLED_JSON"
TREE_EXPANDED_SHOT="$(shot after-tree-expanded)"
echo "PASS tree Right expands and disabled row fails closed shot=$TREE_EXPANDED_SHOT"

INITIAL_PREFIX="${OUTDIR}/initial"
LATEST_PREFIX="${OUTDIR}/after-tree-expanded"
if [[ "$(awk -F= '/^sha256=/{print $2}' "${INITIAL_PREFIX}.stats.txt")" == "$(awk -F= '/^sha256=/{print $2}' "${LATEST_PREFIX}.stats.txt")" ]]; then
    fail "form interactions did not change the real window screenshot"
fi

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
echo "macos-form-smoke artifact-dir=$OUTDIR"
echo "macos-form-smoke screenshots: initial.png after-radio.png after-radio-keys.png after-switch.png after-slider-drag.png after-slider-keys.png after-select-open.png after-select.png after-search-open.png after-search-filter.png after-search-select.png after-search-no-match.png after-search-backspace.png after-multi-open.png after-multi-toggle.png after-multi-reopen.png after-tree-select.png after-tree-collapse.png after-tree-expanded.png"
