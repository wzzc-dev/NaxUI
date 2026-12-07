#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/overlays_smoke}"
if [[ "$BIN" != /* ]]; then
    BIN="$ROOT/$BIN"
fi
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/overlays}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Overlays}"
INITIAL_W=820
INITIAL_H=760
CLOCK_MS=100000

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: smoke binary not found at $BIN" >&2
    echo "       build examples/overlays with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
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
    sleep 0.3
}

press_key() {
    local name="$1"
    control "key $name"
    wait_log "SMOKE action=key name=$name"
    sleep 0.25
}

shot() {
    local name="$1"
    local png="$OUTDIR/$name.png"
    local bmp="$OUTDIR/$name.bmp"
    local stats_file="$OUTDIR/$name.stats.txt"
    local bytes width height colors hash

    screencapture -x -o -l "$WINDOW_ID" "$png"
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

echo "== launch real Cocoa overlay window =="
(
    cd "$OUTDIR"
    exec env \
        NAXUI_MACOS_CONTROL_FILE="$CONTROL" \
        NAXUI_OVERLAY_CLOCK_MS="$CLOCK_MS" \
        "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!

wait_log "macOS window id=" 20
WINDOW_ID="$(sed -n 's/.*macOS window id=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
if [[ -z "$WINDOW_ID" ]]; then
    fail "backend did not report a window id"
fi
wait_log "RENDER backend=" 20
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
if [[ "$WINDOW_FOUND" != "$WINDOW_ID" || "$WINDOW_ONSCREEN" != "1" ]]; then
    fail "CGWindowList did not find the on-screen window: $WINDOW_LINE"
fi
echo "PASS window id=$WINDOW_ID onscreen=1 $WINDOW_LINE"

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
model_is modal closed "$INITIAL_JSON"
model_is popover closed "$INITIAL_JSON"
model_is toast closed "$INITIAL_JSON"
model_is clock "$CLOCK_MS" "$INITIAL_JSON"

control "a11y-native initial"
wait_log "SMOKE a11y-native label=initial"
for pattern in \
    "root-role=AXGroup" \
    "label=Overlay lab dialog"; do
    if ! grep -Fq "$pattern" "$LOG"; then
        fail "native accessibility tree is missing: $pattern"
    fi
done
echo "PASS native accessibility root and dialog label"

read -r OPEN_X OPEN_Y OPEN_W OPEN_H <<<"$(bounds_of button 'Open dialog' "$INITIAL_JSON")"
read -r SHOW_X SHOW_Y SHOW_W SHOW_H <<<"$(bounds_of button 'Show toast' "$INITIAL_JSON")"
read -r MENU_X MENU_Y MENU_W MENU_H <<<"$(bounds_of button 'Open menu' "$INITIAL_JSON")"
read -r CLOCK_X CLOCK_Y CLOCK_W CLOCK_H <<<"$(bounds_of button 'Test clock +6s' "$INITIAL_JSON")"
for dimensions in \
    "$OPEN_W $OPEN_H" "$SHOW_W $SHOW_H" "$MENU_W $MENU_H" \
    "$CLOCK_W $CLOCK_H"; do
    set -- $dimensions
    if [[ "$1" -le 0 || "$2" -le 0 ]]; then
        fail "accessibility bounds are empty: $dimensions"
    fi
done

INITIAL_SHOT="$(shot initial)"
INITIAL_SHOT_W="$(state_field width "$INITIAL_SHOT")"
INITIAL_SHOT_H="$(state_field height "$INITIAL_SHOT")"
if [[ "$INITIAL_SHOT_W" -ne "$((CONTENT_W * SCALE))" ]]; then
    fail "initial screenshot width $INITIAL_SHOT_W, expected $((CONTENT_W * SCALE))"
fi
if [[ "$INITIAL_SHOT_H" -le "$((CONTENT_H * SCALE))" ]]; then
    fail "initial screenshot lacks window chrome: $INITIAL_SHOT_H"
fi
echo "PASS initial screenshot $INITIAL_SHOT"

click_at "$((OPEN_X + OPEN_W / 2))" "$((OPEN_Y + OPEN_H / 2))"
state_after after-modal-open
MODAL_OPEN_STATE="$(state_line after-modal-open)"
MODAL_OPEN_HASH="$(state_field framehash "$MODAL_OPEN_STATE")"
if [[ "$MODAL_OPEN_HASH" == "$INITIAL_HASH" ]]; then
    fail "modal open did not repaint"
fi
MODAL_JSON="$(a11y_after after-modal-open)"
model_is modal open "$MODAL_JSON"
if ! printf '%s' "$MODAL_JSON" | "$PYTHON" -c 'import json,sys
d=json.load(sys.stdin)
def walk(n):
    yield n
    for c in n["children"]:
        yield from walk(c)
nodes=list(walk(d))
assert any(n["role"]=="dialog" and n["label"]=="Overlay lab dialog" and n["expanded"] for n in nodes)'; then
    fail "open modal lacks an expanded dialog node"
fi
MODAL_OPEN_SHOT="$(shot after-modal-open)"
echo "PASS modal open framebuffer=$MODAL_OPEN_HASH shot=$MODAL_OPEN_SHOT"

press_key tab
press_key tab
press_key enter
state_after after-modal-tab-wrap
MODAL_WRAP_JSON="$(a11y_after after-modal-tab-wrap)"
model_is saved 1 "$MODAL_WRAP_JSON"
model_is modal closed "$MODAL_WRAP_JSON"
echo "PASS modal Tab wraps from Save through Cancel back to Save; Enter saved and closed"

press_key enter
state_after after-modal-restore
MODAL_RESTORE_JSON="$(a11y_after after-modal-restore)"
model_is modal open "$MODAL_RESTORE_JSON"
model_is saved 1 "$MODAL_RESTORE_JSON"
echo "PASS modal close restored focus to the opener; Enter reopened it"

press_key escape
state_after after-modal-escape
MODAL_ESCAPE_JSON="$(a11y_after after-modal-escape)"
model_is modal closed "$MODAL_ESCAPE_JSON"
echo "PASS Escape dismissed the modal"

click_at "$((OPEN_X + OPEN_W / 2))" "$((OPEN_Y + OPEN_H / 2))"
state_after before-modal-backdrop
click_at 8 8
state_after after-modal-backdrop
MODAL_BACKDROP_JSON="$(a11y_after after-modal-backdrop)"
model_is modal closed "$MODAL_BACKDROP_JSON"
echo "PASS backdrop click dismissed the modal without activating the underlay"

click_at "$((MENU_X + MENU_W / 2))" "$((MENU_Y + MENU_H / 2))"
state_after after-popover-open
POPOVER_OPEN_JSON="$(a11y_after after-popover-open)"
model_is popover open "$POPOVER_OPEN_JSON"
read -r ITEM_X ITEM_Y ITEM_W ITEM_H <<<"$(bounds_of button 'Duplicate item' "$POPOVER_OPEN_JSON")"
if [[ "$ITEM_W" -le 0 || "$ITEM_H" -le 0 ]]; then
    fail "open popover item has empty bounds"
fi
POPOVER_OPEN_SHOT="$(shot after-popover-open)"
echo "PASS popover anchored panel is open and hit-testable shot=$POPOVER_OPEN_SHOT"

click_at "$((ITEM_X + ITEM_W / 2))" "$((ITEM_Y + ITEM_H / 2))"
state_after after-popover-item
POPOVER_ITEM_JSON="$(a11y_after after-popover-item)"
model_is popover closed "$POPOVER_ITEM_JSON"
model_is duplicate 1 "$POPOVER_ITEM_JSON"
echo "PASS topmost popover item click dispatched its callback"

click_at "$((MENU_X + MENU_W / 2))" "$((MENU_Y + MENU_H / 2))"
state_after before-popover-escape
press_key escape
state_after after-popover-escape
model_is popover closed "$(a11y_after after-popover-escape)"
echo "PASS Escape dismissed the popover"

click_at "$((MENU_X + MENU_W / 2))" "$((MENU_Y + MENU_H / 2))"
state_after before-popover-outside
click_at 780 700
state_after after-popover-outside
model_is popover closed "$(a11y_after after-popover-outside)"

click_at "$((MENU_X + MENU_W / 2))" "$((MENU_Y + MENU_H / 2))"
state_after before-popover-toggle
click_at "$((MENU_X + MENU_W / 2))" "$((MENU_Y + MENU_H / 2))"
state_after after-popover-toggle
model_is popover closed "$(a11y_after after-popover-toggle)"
echo "PASS outside click and trigger toggle dismissed the popover"

click_at "$((SHOW_X + SHOW_W / 2))" "$((SHOW_Y + SHOW_H / 2))"
state_after after-toast-open
TOAST_OPEN_JSON="$(a11y_after after-toast-open)"
model_is toast open "$TOAST_OPEN_JSON"
model_is started "$CLOCK_MS" "$TOAST_OPEN_JSON"
read -r UNDO_X UNDO_Y UNDO_W UNDO_H <<<"$(bounds_of button Undo "$TOAST_OPEN_JSON")"
read -r DISMISS_X DISMISS_Y DISMISS_W DISMISS_H <<<"$(bounds_of button Dismiss "$TOAST_OPEN_JSON")"
read -r TOAST_X TOAST_Y TOAST_W TOAST_H <<<"$(bounds_of status 'Draft saved' "$TOAST_OPEN_JSON")"
for dimensions in \
    "$UNDO_W $UNDO_H" "$DISMISS_W $DISMISS_H" "$TOAST_W $TOAST_H"; do
    set -- $dimensions
    if [[ "$1" -le 0 || "$2" -le 0 ]]; then
        fail "toast accessibility bounds are empty: $dimensions"
    fi
done
TOAST_OPEN_SHOT="$(shot after-toast-open)"
echo "PASS toast stack paints action, dismiss, and status role shot=$TOAST_OPEN_SHOT"

click_at "$((UNDO_X + UNDO_W / 2))" "$((UNDO_Y + UNDO_H / 2))"
state_after after-toast-action
TOAST_ACTION_JSON="$(a11y_after after-toast-action)"
model_is toast-action 1 "$TOAST_ACTION_JSON"
model_is toast open "$TOAST_ACTION_JSON"
echo "PASS toast optional action stayed open and ran its callback"

click_at "$((DISMISS_X + DISMISS_W / 2))" "$((DISMISS_Y + DISMISS_H / 2))"
state_after after-toast-dismiss
model_is toast closed "$(a11y_after after-toast-dismiss)"
echo "PASS toast dismiss action closed the notification"

click_at "$((SHOW_X + SHOW_W / 2))" "$((SHOW_Y + SHOW_H / 2))"
state_after before-toast-timeout
click_at "$((CLOCK_X + CLOCK_W / 2))" "$((CLOCK_Y + CLOCK_H / 2))"
state_after after-toast-timeout
TOAST_TIMEOUT_JSON="$(a11y_after after-toast-timeout)"
model_is toast closed "$TOAST_TIMEOUT_JSON"
model_is clock 106000 "$TOAST_TIMEOUT_JSON"
echo "PASS deterministic clock expiration closed the toast"

click_at "$((SHOW_X + SHOW_W / 2))" "$((SHOW_Y + SHOW_H / 2))"
state_after before-popover-toast-shot
click_at "$((MENU_X + MENU_W / 2))" "$((MENU_Y + MENU_H / 2))"
state_after after-popover-toast-shot
TOAST_STACK_JSON="$(a11y_after after-popover-toast-shot)"
model_is toast open "$TOAST_STACK_JSON"
model_is popover open "$TOAST_STACK_JSON"
POPOVER_TOAST_SHOT="$(shot after-popover-toast)"
echo "PASS popover and toast stack share one painted overlay pass shot=$POPOVER_TOAST_SHOT"

INITIAL_PREFIX="$OUTDIR/initial"
MODAL_PREFIX="$OUTDIR/after-modal-open"
POPOVER_TOAST_PREFIX="$OUTDIR/after-popover-toast"
if [[ "$(awk -F= '/^sha256=/{print $2}' "$INITIAL_PREFIX.stats.txt")" == \
      "$(awk -F= '/^sha256=/{print $2}' "$MODAL_PREFIX.stats.txt")" ]]; then
    fail "modal screenshot did not differ from the initial window"
fi
if [[ "$(awk -F= '/^sha256=/{print $2}' "$INITIAL_PREFIX.stats.txt")" == \
      "$(awk -F= '/^sha256=/{print $2}' "$POPOVER_TOAST_PREFIX.stats.txt")" ]]; then
    fail "popover/toast screenshot did not differ from the initial window"
fi

control close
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
if "$WCTL" info "$WINDOW_ID" >/dev/null 2>&1; then
    fail "CGWindowList still reports the window after close"
fi
echo "PASS close event-loop exit=0 window-removed"

echo "SUMMARY PASS"
echo "macos-overlays-smoke artifact-dir=$OUTDIR"
echo "macos-overlays-smoke screenshots: initial.png after-modal-open.png after-popover-open.png after-toast-open.png after-popover-toast.png"
