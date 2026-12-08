#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/controls_wave1_smoke}"
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/controls_wave1}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Controls Wave 1}"
INITIAL_W=820
INITIAL_H=920

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: smoke binary not found at $BIN" >&2
    echo "       build examples/controls_wave1 with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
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

model_value() {
    printf '%s' "$(a11y_json "$1")" |
        "$PYTHON" "$A11Y_QUERY" field "$2"
}

model_is() {
    local label="$1"
    local key="$2"
    local expected="$3"
    local actual
    actual="$(model_value "$label" "$key")"
    if [[ "$actual" != "$expected" ]]; then
        fail "state $label $key=$actual, expected $expected"
    fi
}

a11y_json() {
    sed -n "s/^SMOKE a11y label=$1 json=//p" "$LOG" | tail -n 1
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

focused_path() {
    local json="$1"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" focused
}

require_focus() {
    local label="$1"
    local json="$2"
    local path
    path="$(focused_path "$json")"
    if [[ -z "$path" ]]; then
        fail "$label did not receive keyboard focus"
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

bounds_of() {
    local role="$1"
    local label="$2"
    local json="$3"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" bounds "$role" "$label"
}

state_after() {
    local label="$1"
    control "state $label"
    control "a11y $label"
    wait_log "SMOKE state label=$label"
    wait_log "SMOKE a11y label=$label"
    state_line "$label"
}

a11y_after() {
    local label="$1"
    if ! grep -Fq "SMOKE a11y label=$label " "$LOG"; then
        control "a11y $label"
        wait_log "SMOKE a11y label=$label"
    fi
    local json
    json="$(a11y_json "$label")"
    if [[ -z "$json" ]]; then
        fail "accessibility snapshot $label is empty"
    fi
    printf '%s' "$json"
}

click_at() {
    local x="$1"
    local y="$2"
    control "click $x $y"
    wait_log "SMOKE action=click x=$x y=$y"
    sleep 0.25
}

move_to() {
    local x="$1"
    local y="$2"
    control "move $x $y"
    wait_log "SMOKE action=move x=$x y=$y"
    sleep 0.25
}

leave_window() {
    control "leave"
    wait_log "SMOKE action=leave window-id="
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

crop_hash() {
    local name="$1"
    local x="$2"
    local y="$3"
    local w="$4"
    local h="$5"
    local shot_h
    local offset_y
    local crop="$OUTDIR/$name.crop.png"
    local bmp="$OUTDIR/$name.crop.bmp"
    shot_h="$(sips -g pixelHeight "$OUTDIR/$name.png" | awk '/pixelHeight/{print $2}')"
    offset_y=$((shot_h - CONTENT_H * SCALE + y * SCALE))
    sips -c "$((h * SCALE))" "$((w * SCALE))" \
        --cropOffset "$offset_y" "$((x * SCALE))" \
        "$OUTDIR/$name.png" --out "$crop" >/dev/null
    sips -s format bmp "$crop" --out "$bmp" >/dev/null
    "$PYTHON" "$STATS" "$bmp" | awk -F= '/^sha256=/{print $2}'
}

echo "== launch real Cocoa controls-wave1 window =="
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
CONTENT_W="${CONTENT%x*}"
CONTENT_H="${CONTENT#*x}"
SCALE="$(state_field scale "$INITIAL_STATE")"
INITIAL_HASH="$(state_field framehash "$INITIAL_STATE")"
if [[ "$CONTENT_W" != "$INITIAL_W" || "$CONTENT_H" != "$INITIAL_H" ]]; then
    fail "initial content ${CONTENT}, expected ${INITIAL_W}x${INITIAL_H}"
fi
if [[ "$SCALE" -lt 1 ]]; then
    fail "invalid backing scale $SCALE"
fi
model_is initial accordion 0
model_is initial segment 0
model_is initial stepper 4
model_is initial rating 3
model_is initial breadcrumb -1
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
    "child0 role=AXStaticText label=NaxUI Controls Wave 1" \
    "child3 role=AXGroup"; do
    if ! grep -Fq "$pattern" "$LOG"; then
        fail "native Cocoa accessibility tree is missing: $pattern"
    fi
done
echo "PASS native Cocoa accessibility root exposes the shared control tree"

INITIAL_JSON="$(a11y_after initial)"
attr_is Account role button "$INITIAL_JSON"
attr_is Account expanded true "$INITIAL_JSON"
attr_is Billing expanded false "$INITIAL_JSON"
attr_is Security expanded false "$INITIAL_JSON"
attr_is 'Wave 1' role link "$INITIAL_JSON"
attr_is 'Wave 1' selected true "$INITIAL_JSON"
attr_is 'Wave 1' actionable false "$INITIAL_JSON"
attr_is Period role radiogroup "$INITIAL_JSON"
attr_is Day checked true "$INITIAL_JSON"
attr_is Week enabled false "$INITIAL_JSON"
attr_is Quantity role spinbutton "$INITIAL_JSON"
attr_is Quantity value 4 "$INITIAL_JSON"
attr_is Quantity min 0 "$INITIAL_JSON"
attr_is Quantity max 10 "$INITIAL_JSON"
attr_is Quality role slider "$INITIAL_JSON"
attr_is Quality value 3 "$INITIAL_JSON"
attr_is Quality min 1 "$INITIAL_JSON"
attr_is Quality max 5 "$INITIAL_JSON"
attr_is 'Wave one user' role img "$INITIAL_JSON"
attr_is 'Busy builder' hint 'Status: busy' "$INITIAL_JSON"
attr_is '99+' role status "$INITIAL_JSON"
attr_is presentation role presentation "$INITIAL_JSON"
attr_is presentation actionable false "$INITIAL_JSON"
require_no_focus initial "$INITIAL_JSON"
echo "PASS initial native accessibility roles values and disabled state"

read -r BILLING_X BILLING_Y BILLING_W BILLING_H <<<"$(bounds_of button Billing "$INITIAL_JSON")"
for dims in "$BILLING_W $BILLING_H"; do
    set -- $dims
    if [[ "$1" -le 0 || "$2" -le 0 ]]; then
        fail "accordion header bounds are empty: $dims"
    fi
done
click_at "$((BILLING_X + BILLING_W / 2))" "$((BILLING_Y + BILLING_H / 2))"
state_after after-accordion-click
model_is after-accordion-click accordion 1
ACCORDION_JSON="$(a11y_after after-accordion-click)"
attr_is Account expanded false "$ACCORDION_JSON"
attr_is Billing expanded true "$ACCORDION_JSON"
attr_is Billing focused true "$ACCORDION_JSON"
require_focus Billing "$ACCORDION_JSON"
ACCORDION_CLICK_SHOT="$(shot after-accordion-click)"
echo "PASS accordion click Billing expands one item $ACCORDION_CLICK_SHOT"

press_key up
state_after after-accordion-up
model_is after-accordion-up accordion 1
ACC_UP_JSON="$(a11y_after after-accordion-up)"
attr_is Account focused true "$ACC_UP_JSON"
press_key enter
state_after after-accordion-enter
model_is after-accordion-enter accordion 0
ACC_ENTER_JSON="$(a11y_after after-accordion-enter)"
attr_is Account expanded true "$ACC_ENTER_JSON"
press_key end
state_after after-accordion-end
ACC_END_JSON="$(a11y_after after-accordion-end)"
attr_is Security focused true "$ACC_END_JSON"
press_key space
state_after after-accordion-space
model_is after-accordion-space accordion 2
ACC_SPACE_JSON="$(a11y_after after-accordion-space)"
attr_is Security expanded true "$ACC_SPACE_JSON"
press_key space
state_after after-accordion-close
model_is after-accordion-close accordion -1
ACC_CLOSE_JSON="$(a11y_after after-accordion-close)"
attr_is Security expanded false "$ACC_CLOSE_JSON"
press_key home
state_after after-accordion-home
ACC_HOME_JSON="$(a11y_after after-accordion-home)"
attr_is Account focused true "$ACC_HOME_JSON"
press_key down
state_after after-accordion-down
ACC_DOWN_JSON="$(a11y_after after-accordion-down)"
attr_is Billing focused true "$ACC_DOWN_JSON"
press_key down
state_after after-accordion-down2
ACC_DOWN2_JSON="$(a11y_after after-accordion-down2)"
attr_is Security focused true "$ACC_DOWN2_JSON"
press_key enter
state_after after-accordion-final
model_is after-accordion-final accordion 2
ACCORDION_KEYS_SHOT="$(shot after-accordion-keys)"
echo "PASS accordion Up/Enter/End/Space/Home/Down keyboard paths $ACCORDION_KEYS_SHOT"

BREADCRUMB_JSON="$(a11y_after before-breadcrumb)"
read -r CONTROLS_X CONTROLS_Y CONTROLS_W CONTROLS_H <<<"$(bounds_of link Controls "$BREADCRUMB_JSON")"
read -r CURRENT_X CURRENT_Y CURRENT_W CURRENT_H <<<"$(bounds_of link 'Wave 1' "$BREADCRUMB_JSON")"
click_at "$((CONTROLS_X + CONTROLS_W / 2))" "$((CONTROLS_Y + CONTROLS_H / 2))"
state_after after-breadcrumb-controls
model_is after-breadcrumb-controls breadcrumb 1
BC_CONTROLS_JSON="$(a11y_after after-breadcrumb-controls)"
attr_is Controls focused true "$BC_CONTROLS_JSON"
click_at "$((CURRENT_X + CURRENT_W / 2))" "$((CURRENT_Y + CURRENT_H / 2))"
state_after after-breadcrumb-current
model_is after-breadcrumb-current breadcrumb 1
BC_CURRENT_JSON="$(a11y_after after-breadcrumb-current)"
attr_is 'Wave 1' selected true "$BC_CURRENT_JSON"
attr_is 'Wave 1' actionable false "$BC_CURRENT_JSON"
require_no_focus current-breadcrumb "$BC_CURRENT_JSON"
BREADCRUMB_SHOT="$(shot after-breadcrumb)"
echo "PASS breadcrumb link clicks, current item stays non-clickable and accessible $BREADCRUMB_SHOT"

SEGMENT_JSON="$(a11y_after before-segmented)"
read -r DAY_X DAY_Y DAY_W DAY_H <<<"$(bounds_of radio Day "$SEGMENT_JSON")"
read -r WEEK_X WEEK_Y WEEK_W WEEK_H <<<"$(bounds_of radio Week "$SEGMENT_JSON")"
read -r MONTH_X MONTH_Y MONTH_W MONTH_H <<<"$(bounds_of radio Month "$SEGMENT_JSON")"
click_at "$((MONTH_X + MONTH_W / 2))" "$((MONTH_Y + MONTH_H / 2))"
state_after after-segment-click
model_is after-segment-click segment 2
SEGMENT_CLICK_JSON="$(a11y_after after-segment-click)"
attr_is Month checked true "$SEGMENT_CLICK_JSON"
attr_is Month focused true "$SEGMENT_CLICK_JSON"
press_key right
state_after after-segment-right
model_is after-segment-right segment 0
SEGMENT_RIGHT_JSON="$(a11y_after after-segment-right)"
attr_is Day checked true "$SEGMENT_RIGHT_JSON"
attr_is Day focused true "$SEGMENT_RIGHT_JSON"
press_key left
state_after after-segment-left
model_is after-segment-left segment 2
press_key end
state_after after-segment-end
model_is after-segment-end segment 2
press_key home
state_after after-segment-home
model_is after-segment-home segment 0
press_key space
state_after after-segment-space
model_is after-segment-space segment 0
press_key right
state_after after-segment-skip-week
model_is after-segment-skip-week segment 2
SEGMENT_SKIP_JSON="$(a11y_after after-segment-skip-week)"
attr_is Month checked true "$SEGMENT_SKIP_JSON"
click_at "$((WEEK_X + WEEK_W / 2))" "$((WEEK_Y + WEEK_H / 2))"
state_after after-segment-disabled
model_is after-segment-disabled segment 2
SEGMENT_DISABLED_JSON="$(a11y_after after-segment-disabled)"
attr_is Week enabled false "$SEGMENT_DISABLED_JSON"
press_key left
state_after after-segment-disabled-left
model_is after-segment-disabled-left segment 2
click_at "$((DAY_X + DAY_W / 2))" "$((DAY_Y + DAY_H / 2))"
state_after after-segment-day
model_is after-segment-day segment 0
press_key enter
state_after after-segment-enter
model_is after-segment-enter segment 0
SEGMENT_SHOT="$(shot after-segment)"
echo "PASS segmented click roving arrows Home End Space Enter and disabled skip $SEGMENT_SHOT"

STEPPER_JSON="$(a11y_after before-stepper)"
read -r STEP_X STEP_Y STEP_W STEP_H <<<"$(bounds_of spinbutton Quantity "$STEPPER_JSON")"
read -r MINUS_X MINUS_Y MINUS_W MINUS_H <<<"$(bounds_of button Decrease "$STEPPER_JSON")"
read -r PLUS_X PLUS_Y PLUS_W PLUS_H <<<"$(bounds_of button Increase "$STEPPER_JSON")"
if [[ "$MINUS_W" -lt 24 || "$MINUS_H" -lt 24 || "$PLUS_W" -lt 24 || "$PLUS_H" -lt 24 ]]; then
    fail "stepper button hit targets are below 24x24"
fi
click_at "$((STEP_X + STEP_W / 2))" "$((STEP_Y + STEP_H / 2))"
state_after after-stepper-focus
STEPPER_FOCUS_JSON="$(a11y_after after-stepper-focus)"
attr_is Quantity focused true "$STEPPER_FOCUS_JSON"
press_key home
state_after after-stepper-home
model_is after-stepper-home stepper 0
STEP_HOME_JSON="$(a11y_after after-stepper-home)"
attr_is Quantity value 0 "$STEP_HOME_JSON"
attr_is Decrease enabled false "$STEP_HOME_JSON"
attr_is Increase enabled true "$STEP_HOME_JSON"
click_at "$((MINUS_X + MINUS_W / 2))" "$((MINUS_Y + MINUS_H / 2))"
state_after after-stepper-min-click
model_is after-stepper-min-click stepper 0
click_at "$((STEP_X + STEP_W / 2))" "$((STEP_Y + STEP_H / 2))"
state_after after-stepper-refocus-min
press_key end
state_after after-stepper-end
model_is after-stepper-end stepper 10
STEP_END_JSON="$(a11y_after after-stepper-end)"
attr_is Quantity value 10 "$STEP_END_JSON"
attr_is Increase enabled false "$STEP_END_JSON"
attr_is Decrease enabled true "$STEP_END_JSON"
click_at "$((PLUS_X + PLUS_W / 2))" "$((PLUS_Y + PLUS_H / 2))"
state_after after-stepper-max-click
model_is after-stepper-max-click stepper 10
click_at "$((STEP_X + STEP_W / 2))" "$((STEP_Y + STEP_H / 2))"
state_after after-stepper-refocus-max
press_key pageup
state_after after-stepper-pageup
model_is after-stepper-pageup stepper 10
press_key pagedown
state_after after-stepper-pagedown
model_is after-stepper-pagedown stepper 0
press_key up
state_after after-stepper-up
model_is after-stepper-up stepper 2
press_key down
state_after after-stepper-down
model_is after-stepper-down stepper 0
press_key end
state_after after-stepper-final
model_is after-stepper-final stepper 10
STEPPER_SHOT="$(shot after-stepper)"
echo "PASS stepper boundaries disabled 28x28 targets and keyboard quantization $STEPPER_SHOT"

RATING_JSON="$(a11y_after before-rating)"
read -r RATING_X RATING_Y RATING_W RATING_H <<<"$(bounds_of slider Quality "$RATING_JSON")"
RATING_BEFORE_HASH="$(state_field framehash "$(state_line before-rating)")"
RATING_BEFORE_SHOT="$(shot rating-before-hover)"
RATING_BEFORE_CROP="$(crop_hash rating-before-hover "$RATING_X" "$RATING_Y" "$RATING_W" "$RATING_H")"
move_to "$((RATING_X + 4 * 26 + 12))" "$((RATING_Y + RATING_H / 2))"
state_after after-rating-hover
model_is after-rating-hover rating 3
RATING_HOVER_HASH="$(state_field framehash "$(state_line after-rating-hover)")"
if [[ "$RATING_HOVER_HASH" == "$RATING_BEFORE_HASH" ]]; then
    fail "rating hover did not repaint"
fi
RATING_HOVER_SHOT="$(shot rating-hover)"
RATING_HOVER_CROP="$(crop_hash rating-hover "$RATING_X" "$RATING_Y" "$RATING_W" "$RATING_H")"
if [[ "$RATING_HOVER_CROP" == "$RATING_BEFORE_CROP" ]]; then
    fail "rating hover preview did not change the rating region"
fi
leave_window
state_after after-rating-leave
model_is after-rating-leave rating 3
RATING_RESTORE_SHOT="$(shot rating-restore)"
RATING_RESTORE_CROP="$(crop_hash rating-restore "$RATING_X" "$RATING_Y" "$RATING_W" "$RATING_H")"
if [[ "$RATING_RESTORE_CROP" != "$RATING_BEFORE_CROP" ]]; then
    fail "rating preview did not restore after pointer leave"
fi
echo "PASS rating hover preview and restore before=$RATING_BEFORE_CROP hover=$RATING_HOVER_CROP restored=$RATING_RESTORE_CROP"

click_at "$((RATING_X + 4 * 26 + 12))" "$((RATING_Y + RATING_H / 2))"
state_after after-rating-click
model_is after-rating-click rating 5
RATING_CLICK_JSON="$(a11y_after after-rating-click)"
attr_is Quality value 5 "$RATING_CLICK_JSON"
attr_is Quality focused true "$RATING_CLICK_JSON"
press_key home
state_after after-rating-home
model_is after-rating-home rating 1
press_key right
state_after after-rating-right
model_is after-rating-right rating 2
press_key up
state_after after-rating-up
model_is after-rating-up rating 3
press_key left
state_after after-rating-left
model_is after-rating-left rating 2
press_key down
state_after after-rating-down
model_is after-rating-down rating 1
press_key end
state_after after-rating-end
model_is after-rating-end rating 5
RATING_SHOT="$(shot after-rating)"
echo "PASS rating click and Home/Right/Up/Left/Down/End keyboard bounds $RATING_SHOT"

NONINTERACTIVE_JSON="$(a11y_after before-noninteractive)"
read -r AVATAR_X AVATAR_Y AVATAR_W AVATAR_H <<<"$(bounds_of img 'Wave one user' "$NONINTERACTIVE_JSON")"
read -r BADGE_X BADGE_Y BADGE_W BADGE_H <<<"$(bounds_of status '99+' "$NONINTERACTIVE_JSON")"
read -r SKELETON_X SKELETON_Y SKELETON_W SKELETON_H <<<"$(bounds_of presentation presentation "$NONINTERACTIVE_JSON")"
click_at "$((AVATAR_X + AVATAR_W / 2))" "$((AVATAR_Y + AVATAR_H / 2))"
state_after after-avatar-click
AVATAR_JSON="$(a11y_after after-avatar-click)"
require_no_focus avatar "$AVATAR_JSON"
model_is after-avatar-click accordion 2
model_is after-avatar-click segment 0
model_is after-avatar-click stepper 10
model_is after-avatar-click rating 5
model_is after-avatar-click breadcrumb 1
click_at "$((BADGE_X + BADGE_W / 2))" "$((BADGE_Y + BADGE_H / 2))"
state_after after-badge-click
BADGE_JSON="$(a11y_after after-badge-click)"
require_no_focus badge "$BADGE_JSON"
model_is after-badge-click accordion 2
model_is after-badge-click segment 0
model_is after-badge-click stepper 10
model_is after-badge-click rating 5
model_is after-badge-click breadcrumb 1
click_at "$((SKELETON_X + SKELETON_W / 2))" "$((SKELETON_Y + SKELETON_H / 2))"
state_after after-skeleton-click
SKELETON_JSON="$(a11y_after after-skeleton-click)"
require_no_focus skeleton "$SKELETON_JSON"
model_is after-skeleton-click accordion 2
model_is after-skeleton-click segment 0
model_is after-skeleton-click stepper 10
model_is after-skeleton-click rating 5
model_is after-skeleton-click breadcrumb 1
press_key tab
state_after after-skeleton-tab
SKELETON_TAB_JSON="$(a11y_after after-skeleton-tab)"
attr_is Account focused true "$SKELETON_TAB_JSON"
NONINTERACTIVE_SHOT="$(shot after-skeleton-tab)"
echo "PASS avatar badge and skeleton are not focusable and skeleton does not steal focus $NONINTERACTIVE_SHOT"

if [[ "$(awk -F= '/^sha256=/{print $2}' "$OUTDIR/initial.stats.txt")" == \
      "$(awk -F= '/^sha256=/{print $2}' "$OUTDIR/after-rating.stats.txt")" ]]; then
    fail "control interactions did not change the real window screenshot"
fi

mkdir -p "$ROOT/docs/screenshots/readme"
cp "$OUTDIR/initial.png" "$ROOT/docs/screenshots/readme/native-controls-wave1.png"
echo "PASS README screenshot $ROOT/docs/screenshots/readme/native-controls-wave1.png"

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
echo "macos-controls-wave1-smoke artifact-dir=$OUTDIR"
echo "macos-controls-wave1-smoke screenshots: initial.png after-accordion-click.png after-accordion-keys.png after-breadcrumb.png after-segment.png after-stepper.png rating-before-hover.png rating-hover.png rating-restore.png after-rating.png after-skeleton-tab.png"
