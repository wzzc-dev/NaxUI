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
INITIAL_H=900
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
AX_DUMP="$OUTDIR/macos_ax_dump"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
A11Y_QUERY="$ROOT/tests/smoke/macos_a11y_query.py"
PUBLIC_AX_QUERY="$ROOT/tests/smoke/macos_public_ax_query.py"
: > "$CONTROL"
: > "$LOG"

echo "== compile Cocoa window probe =="
xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
    "$ROOT/tests/smoke/macos_window_ctl.m" \
    -framework Cocoa -framework CoreGraphics -o "$WCTL"
xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
    "$ROOT/tests/smoke/macos_ax_dump.m" \
    -framework Foundation -framework ApplicationServices -o "$AX_DUMP"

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

focused_label() {
    local json="$1"
    printf '%s' "$json" | "$PYTHON" -c 'import json,sys
def walk(n):
    yield n
    for c in n.get("children", []):
        yield from walk(c)
d=json.load(sys.stdin)
for n in walk(d):
    if n.get("focused"):
        print(n.get("label", ""))
        break'
}

dump_public_ax() {
    local name="$1"
    "$AX_DUMP" "$APP_PID" "$TITLE" >"$OUTDIR/$name.json" \
        2>>"$OUTDIR/ax-dump.log" ||
        fail "public AX dump failed for $name"
    [[ -s "$OUTDIR/$name.json" ]] ||
        fail "public AX dump is empty for $name"
    "$PYTHON" "$PUBLIC_AX_QUERY" "$OUTDIR/$name.json" role-assert AXWindow - ||
        fail "public AX dump has no AXWindow for $name"
}

public_ax() {
    local dump="$1"
    shift
    "$PYTHON" "$PUBLIC_AX_QUERY" "$OUTDIR/$dump.json" "$@"
}

public_count_is() {
    local dump="$1"
    local role="$2"
    local label="$3"
    local expected="$4"
    local actual
    actual="$(public_ax "$dump" count "$role" "$label")"
    if [[ "$actual" != "$expected" ]]; then
        fail "public AX $role '$label' count=$actual, expected $expected in $dump"
    fi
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
WINDOW_ID="$(sed -n 's/.*cocoa-window=\([0-9][0-9]*\).*/\1/p' "$LOG" |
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
if ! grep -Fq "root-role=AXGroup" "$LOG"; then
    fail "native accessibility tree is missing root-role=AXGroup"
fi
if grep -Fq "label=Overlay lab dialog" "$LOG"; then
    fail "closed modal remained in the private native accessibility tree"
fi
dump_public_ax initial
public_ax initial role-assert AXButton "Open dialog"
public_count_is initial AXGroup "Overlay lab dialog" 0
public_count_is initial AXStaticText "Draft saved" 0
public_count_is initial AXGroup "Popover" 0
public_count_is initial AXGroup "Scrolled menu panel" 0
public_count_is initial AXGroup "Edge menu panel" 0
echo "PASS public AX initial tree omits closed modal, popover panels, and toast"

read -r OPEN_X OPEN_Y OPEN_W OPEN_H <<<"$(bounds_of button 'Open dialog' "$INITIAL_JSON")"
read -r SHOW_X SHOW_Y SHOW_W SHOW_H <<<"$(bounds_of button 'Show toast' "$INITIAL_JSON")"
read -r BURST_X BURST_Y BURST_W BURST_H <<<"$(bounds_of button 'Burst 4 toasts' "$INITIAL_JSON")"
read -r QUEUE_X QUEUE_Y QUEUE_W QUEUE_H <<<"$(bounds_of button 'Toggle queue' "$INITIAL_JSON")"
read -r MENU_X MENU_Y MENU_W MENU_H <<<"$(bounds_of button 'Open menu' "$INITIAL_JSON")"
read -r SCROLL_MENU_X SCROLL_MENU_Y SCROLL_MENU_W SCROLL_MENU_H <<<"$(bounds_of button 'Scrolled menu' "$INITIAL_JSON")"
read -r EDGE_X EDGE_Y EDGE_W EDGE_H <<<"$(bounds_of button 'Edge menu' "$INITIAL_JSON")"
read -r CLOCK_X CLOCK_Y CLOCK_W CLOCK_H <<<"$(bounds_of button 'Test clock +6s' "$INITIAL_JSON")"
for dimensions in \
    "$OPEN_W $OPEN_H" "$SHOW_W $SHOW_H" "$BURST_W $BURST_H" \
    "$QUEUE_W $QUEUE_H" "$MENU_W $MENU_H" \
    "$SCROLL_MENU_W $SCROLL_MENU_H" "$EDGE_W $EDGE_H" "$CLOCK_W $CLOCK_H"; do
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
dump_public_ax modal-open
public_ax modal-open role-assert AXGroup "Overlay lab dialog"
public_ax modal-open state-assert AXGroup "Overlay lab dialog" subrole AXDialog
public_ax modal-open state-bool-assert AXGroup "Overlay lab dialog" expanded true
public_ax modal-open role-assert AXButton "Save dialog"
public_ax modal-open role-assert AXButton "Cancel dialog"
public_ax modal-open focused-assert AXButton "Save dialog"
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
dump_public_ax modal-escape
public_count_is modal-escape AXGroup "Overlay lab dialog" 0
public_count_is modal-escape AXButton "Save dialog" 0
public_count_is modal-escape AXButton "Cancel dialog" 0
public_ax modal-escape focused-assert AXButton "Open dialog"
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
dump_public_ax popover-open
public_ax popover-open state-bool-assert AXButton "Open menu" expanded true
public_ax popover-open role-assert AXGroup "Popover"
public_ax popover-open state-assert AXGroup "Popover" subrole AXDialog
public_ax popover-open state-bool-assert AXGroup "Popover" expanded true
public_ax popover-open role-assert AXButton "Duplicate item"
public_ax popover-open role-assert AXButton "Close menu"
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
if [[ "$(focused_label "$POPOVER_ITEM_JSON")" != "Open menu" ]]; then
    fail "closing a popover item did not restore focus to its trigger"
fi
echo "PASS topmost popover item click dispatched its callback"

click_at "$((MENU_X + MENU_W / 2))" "$((MENU_Y + MENU_H / 2))"
state_after before-popover-escape
press_key escape
state_after after-popover-escape
model_is popover closed "$(a11y_after after-popover-escape)"
dump_public_ax popover-escape
public_count_is popover-escape AXGroup "Popover" 0
public_count_is popover-escape AXButton "Duplicate item" 0
public_ax popover-escape state-bool-assert AXButton "Open menu" expanded false
if [[ "$(focused_label "$(a11y_after popover-escape-focus)")" != "Open menu" ]]; then
    fail "Escape did not restore focus to the popover trigger"
fi
echo "PASS Escape dismissed the popover and restored trigger focus"

press_key enter
state_after after-popover-keyboard-open
POPOVER_KEYBOARD_JSON="$(a11y_after after-popover-keyboard-open)"
model_is popover open "$POPOVER_KEYBOARD_JSON"
if [[ "$(focused_label "$POPOVER_KEYBOARD_JSON")" != "Duplicate item" ]]; then
    fail "Enter on the popover trigger did not focus the first panel item"
fi
dump_public_ax popover-keyboard-open
public_ax popover-keyboard-open state-bool-assert AXButton "Open menu" expanded true
public_ax popover-keyboard-open role-assert AXGroup "Popover"
public_ax popover-keyboard-open state-assert AXGroup "Popover" subrole AXDialog
public_ax popover-keyboard-open role-assert AXButton "Duplicate item"
public_ax popover-keyboard-open focused-assert AXButton "Duplicate item"
echo "PASS Enter opened the popover and focused its first public AX panel item"

press_key escape
state_after after-popover-keyboard-escape
POPOVER_KEYBOARD_ESCAPE_JSON="$(a11y_after after-popover-keyboard-escape)"
model_is popover closed "$POPOVER_KEYBOARD_ESCAPE_JSON"
if [[ "$(focused_label "$POPOVER_KEYBOARD_ESCAPE_JSON")" != "Open menu" ]]; then
    fail "Escape from a keyboard-opened popover did not restore trigger focus"
fi
dump_public_ax popover-keyboard-escape
public_count_is popover-keyboard-escape AXGroup "Popover" 0
public_count_is popover-keyboard-escape AXButton "Duplicate item" 0
public_ax popover-keyboard-escape state-bool-assert AXButton "Open menu" expanded false
echo "PASS Escape closed the keyboard-opened popover and removed it from public AX"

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
dump_public_ax toast-open
public_ax toast-open role-assert AXStaticText "Draft saved"
public_ax toast-open role-assert AXButton Dismiss
TOAST_ANNOUNCE_OPEN="$(grep -Fc 'SMOKE announcement text=Draft saved' "$LOG")"
if [[ "$TOAST_ANNOUNCE_OPEN" != 1 ]]; then
    fail "toast opening posted $TOAST_ANNOUNCE_OPEN announcements, expected 1"
fi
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
TOAST_ANNOUNCE_REPAINT="$(grep -Fc 'SMOKE announcement text=Draft saved' "$LOG")"
if [[ "$TOAST_ANNOUNCE_REPAINT" != 1 ]]; then
    fail "toast repaint repeated its announcement: count=$TOAST_ANNOUNCE_REPAINT"
fi
echo "PASS toast optional action stayed open and ran its callback"

click_at "$((DISMISS_X + DISMISS_W / 2))" "$((DISMISS_Y + DISMISS_H / 2))"
state_after after-toast-dismiss
model_is toast closed "$(a11y_after after-toast-dismiss)"
dump_public_ax toast-dismiss
public_count_is toast-dismiss AXStaticText "Draft saved" 0
public_count_is toast-dismiss AXButton Dismiss 0
echo "PASS toast dismiss action closed the notification"

click_at "$((SHOW_X + SHOW_W / 2))" "$((SHOW_Y + SHOW_H / 2))"
state_after before-toast-timeout
click_at "$((CLOCK_X + CLOCK_W / 2))" "$((CLOCK_Y + CLOCK_H / 2))"
state_after after-toast-timeout
TOAST_TIMEOUT_JSON="$(a11y_after after-toast-timeout)"
model_is toast closed "$TOAST_TIMEOUT_JSON"
model_is clock 106000 "$TOAST_TIMEOUT_JSON"
dump_public_ax toast-timeout
public_count_is toast-timeout AXStaticText "Draft saved" 0
public_count_is toast-timeout AXButton Dismiss 0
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

press_key escape
read -r CLEAN_DISMISS_X CLEAN_DISMISS_Y CLEAN_DISMISS_W CLEAN_DISMISS_H <<<"$(bounds_of button Dismiss "$TOAST_STACK_JSON")"
click_at "$((CLEAN_DISMISS_X + CLEAN_DISMISS_W / 2))" "$((CLEAN_DISMISS_Y + CLEAN_DISMISS_H / 2))"
state_after after-overlay-cleanup
OVERLAY_CLEANUP_JSON="$(a11y_after after-overlay-cleanup)"
model_is popover closed "$OVERLAY_CLEANUP_JSON"
model_is toast closed "$OVERLAY_CLEANUP_JSON"
echo "PASS ordinary popover and toast were dismissed before edge/queue probes"

click_at "$((EDGE_X + EDGE_W / 2))" "$((EDGE_Y + EDGE_H / 2))"
state_after after-edge-popover
EDGE_OPEN_JSON="$(a11y_after after-edge-popover)"
model_is edge open "$EDGE_OPEN_JSON"
read -r EDGE_TRIGGER_X EDGE_TRIGGER_Y EDGE_TRIGGER_W EDGE_TRIGGER_H <<<"$(bounds_of button 'Edge menu' "$EDGE_OPEN_JSON")"
read -r EDGE_PANEL_X EDGE_PANEL_Y EDGE_PANEL_W EDGE_PANEL_H <<<"$(bounds_of dialog 'Edge menu panel' "$EDGE_OPEN_JSON")"
if [[ "$EDGE_PANEL_W" -le 0 || "$EDGE_PANEL_H" -le 0 ]]; then
    fail "edge popover panel has empty bounds"
fi
if [[ "$EDGE_PANEL_X" -lt 8 || "$EDGE_PANEL_Y" -lt 8 ||
      $((EDGE_PANEL_X + EDGE_PANEL_W)) -gt $((INITIAL_W - 8)) ||
      $((EDGE_PANEL_Y + EDGE_PANEL_H)) -gt $((INITIAL_H - 8)) ]]; then
    fail "edge popover escaped the 8px safe area: panel=$EDGE_PANEL_X,$EDGE_PANEL_Y,$EDGE_PANEL_W,$EDGE_PANEL_H"
fi
if [[ "$EDGE_PANEL_Y" -ge "$EDGE_TRIGGER_Y" ||
      $((EDGE_PANEL_Y + EDGE_PANEL_H)) -gt "$EDGE_TRIGGER_Y" ]]; then
    fail "edge popover did not flip above its trigger: panel=$EDGE_PANEL_X,$EDGE_PANEL_Y,$EDGE_PANEL_W,$EDGE_PANEL_H trigger=$EDGE_TRIGGER_X,$EDGE_TRIGGER_Y,$EDGE_TRIGGER_W,$EDGE_TRIGGER_H"
fi
if [[ "$EDGE_PANEL_X" -ge "$EDGE_TRIGGER_X" ]]; then
    fail "edge popover was not left-clamped: panel-x=$EDGE_PANEL_X trigger-x=$EDGE_TRIGGER_X"
fi
EDGE_SHOT="$(shot after-edge-popover)"
echo "PASS edge popover flips above and clamps inside viewport panel=$EDGE_PANEL_X,$EDGE_PANEL_Y,$EDGE_PANEL_W,$EDGE_PANEL_H shot=$EDGE_SHOT"

read -r EDGE_ITEM_X EDGE_ITEM_Y EDGE_ITEM_W EDGE_ITEM_H <<<"$(bounds_of button 'Duplicate edge item' "$EDGE_OPEN_JSON")"
click_at "$((EDGE_ITEM_X + EDGE_ITEM_W / 2))" "$((EDGE_ITEM_Y + EDGE_ITEM_H / 2))"
state_after after-edge-item
EDGE_ITEM_JSON="$(a11y_after after-edge-item)"
model_is edge closed "$EDGE_ITEM_JSON"
model_is duplicate 2 "$EDGE_ITEM_JSON"
echo "PASS flipped/clamped edge panel remained hit-testable"

state_after before-scroll-open
SCROLL_CURRENT_JSON="$(a11y_after before-scroll-open)"
read -r SCROLL_MENU_X SCROLL_MENU_Y SCROLL_MENU_W SCROLL_MENU_H <<<"$(bounds_of button 'Scrolled menu' "$SCROLL_CURRENT_JSON")"
click_at "$((SCROLL_MENU_X + SCROLL_MENU_W / 2))" "$((SCROLL_MENU_Y + SCROLL_MENU_H / 2))"
state_after after-scroll-open
SCROLL_OPEN_JSON="$(a11y_after after-scroll-open)"
read -r SCROLL_TRIGGER_X SCROLL_TRIGGER_Y SCROLL_TRIGGER_W SCROLL_TRIGGER_H <<<"$(bounds_of button 'Scrolled menu' "$SCROLL_OPEN_JSON")"
read -r SCROLL_PANEL_X SCROLL_PANEL_Y SCROLL_PANEL_W SCROLL_PANEL_H <<<"$(bounds_of dialog 'Scrolled menu panel' "$SCROLL_OPEN_JSON")"
read -r SCROLL_ITEM_X SCROLL_ITEM_Y SCROLL_ITEM_W SCROLL_ITEM_H <<<"$(bounds_of button 'Scrolled item' "$SCROLL_OPEN_JSON")"
if [[ "$SCROLL_PANEL_W" -le 0 || "$SCROLL_ITEM_W" -le 0 ]]; then
    fail "scrolled popover panel/item has empty bounds before scrolling"
fi
if [[ "$SCROLL_PANEL_Y" -le $((SCROLL_TRIGGER_Y + SCROLL_TRIGGER_H)) ]]; then
    fail "scrolled popover did not start below its trigger: panel-y=$SCROLL_PANEL_Y trigger-bottom=$((SCROLL_TRIGGER_Y + SCROLL_TRIGGER_H))"
fi

control "scroll 450 480 -40"
wait_log "SMOKE action=scroll x=450 y=480 amount=-40"
sleep 0.5
state_after after-scroll-40
SCROLL_40_JSON="$(a11y_after after-scroll-40)"
model_is scroll 40 "$SCROLL_40_JSON"
read -r SCROLL40_TRIGGER_X SCROLL40_TRIGGER_Y SCROLL40_TRIGGER_W SCROLL40_TRIGGER_H <<<"$(bounds_of button 'Scrolled menu' "$SCROLL_40_JSON")"
read -r SCROLL40_PANEL_X SCROLL40_PANEL_Y SCROLL40_PANEL_W SCROLL40_PANEL_H <<<"$(bounds_of dialog 'Scrolled menu panel' "$SCROLL_40_JSON")"
if [[ "$SCROLL40_TRIGGER_Y" -ne $((SCROLL_TRIGGER_Y - 40)) ]]; then
    fail "scrolled trigger moved to y=$SCROLL40_TRIGGER_Y, expected $((SCROLL_TRIGGER_Y - 40))"
fi
if [[ "$SCROLL40_PANEL_Y" -ne $((SCROLL_PANEL_Y - 40)) ]]; then
    fail "scrolled panel moved to y=$SCROLL40_PANEL_Y, expected $((SCROLL_PANEL_Y - 40))"
fi
SCROLL_SHOT="$(shot after-scroll-popover)"
echo "PASS scrolled popover follows trigger by 40px trigger-y=$SCROLL40_TRIGGER_Y panel-y=$SCROLL40_PANEL_Y shot=$SCROLL_SHOT"

control "scroll 450 480 -80"
wait_log "SMOKE action=scroll x=450 y=480 amount=-80"
sleep 0.5
state_after after-scroll-clipped
SCROLL_CLIPPED_JSON="$(a11y_after after-scroll-clipped)"
model_is scroll 120 "$SCROLL_CLIPPED_JSON"
read -r CLIPPED_ITEM_X CLIPPED_ITEM_Y CLIPPED_ITEM_W CLIPPED_ITEM_H <<<"$(bounds_of button 'Scrolled item' "$SCROLL_CLIPPED_JSON")"
read -r CLIPPED_PANEL_X CLIPPED_PANEL_Y CLIPPED_PANEL_W CLIPPED_PANEL_H <<<"$(bounds_of dialog 'Scrolled menu panel' "$SCROLL_CLIPPED_JSON")"
if [[ "$CLIPPED_ITEM_W" -ne 0 || "$CLIPPED_ITEM_H" -ne 0 ||
      "$CLIPPED_PANEL_W" -ne 0 || "$CLIPPED_PANEL_H" -ne 0 ]]; then
    fail "clipped trigger left a dangling scrolled popover: item=$CLIPPED_ITEM_X,$CLIPPED_ITEM_Y,$CLIPPED_ITEM_W,$CLIPPED_ITEM_H panel=$CLIPPED_PANEL_X,$CLIPPED_PANEL_Y,$CLIPPED_PANEL_W,$CLIPPED_PANEL_H"
fi
CLIPPED_SHOT="$(shot after-scroll-clipped)"
echo "PASS fully clipped trigger removed its popover panel shot=$CLIPPED_SHOT"
press_key escape

click_at "$((BURST_X + BURST_W / 2))" "$((BURST_Y + BURST_H / 2))"
state_after after-burst-replace
BURST_REPLACE_JSON="$(a11y_after after-burst-replace)"
model_is queue closed "$BURST_REPLACE_JSON"
model_is burst 3 "$BURST_REPLACE_JSON"
model_is burst-dismiss 1 "$BURST_REPLACE_JSON"
read -r REPLACE_A_X REPLACE_A_Y REPLACE_A_W REPLACE_A_H <<<"$(bounds_of status 'Burst A' "$BURST_REPLACE_JSON")"
read -r REPLACE_B_X REPLACE_B_Y REPLACE_B_W REPLACE_B_H <<<"$(bounds_of status 'Burst B' "$BURST_REPLACE_JSON")"
read -r REPLACE_C_X REPLACE_C_Y REPLACE_C_W REPLACE_C_H <<<"$(bounds_of alert 'Burst C' "$BURST_REPLACE_JSON")"
read -r REPLACE_D_X REPLACE_D_Y REPLACE_D_W REPLACE_D_H <<<"$(bounds_of alert 'Burst D' "$BURST_REPLACE_JSON")"
if [[ "$REPLACE_A_W" -ne 0 || "$REPLACE_A_H" -ne 0 ]]; then
    fail "replace-oldest left the oldest Burst A visible"
fi
for dimensions in \
    "$REPLACE_B_W $REPLACE_B_H" "$REPLACE_C_W $REPLACE_C_H" \
    "$REPLACE_D_W $REPLACE_D_H"; do
    set -- $dimensions
    if [[ "$1" -le 0 || "$2" -le 0 ]]; then
        fail "replace-oldest dropped a newer toast: $dimensions"
    fi
done
if [[ "$REPLACE_B_Y" -ge "$REPLACE_C_Y" || "$REPLACE_C_Y" -ge "$REPLACE_D_Y" ]]; then
    fail "replace-oldest toast order is not B,C,D: y=$REPLACE_B_Y,$REPLACE_C_Y,$REPLACE_D_Y"
fi
BURST_REPLACE_SHOT="$(shot after-burst-replace)"
echo "PASS replace-oldest dismissed A exactly once and kept B,C,D shot=$BURST_REPLACE_SHOT"

click_at "$((CLOCK_X + CLOCK_W / 2))" "$((CLOCK_Y + CLOCK_H / 2))"
state_after after-burst-clock
model_is clock 112000 "$(a11y_after after-burst-clock)"
click_at "$((QUEUE_X + QUEUE_W / 2))" "$((QUEUE_Y + QUEUE_H / 2))"
state_after after-queue-mode
QUEUE_MODE_JSON="$(a11y_after after-queue-mode)"
model_is queue open "$QUEUE_MODE_JSON"
model_is burst 3 "$QUEUE_MODE_JSON"

click_at "$((BURST_X + BURST_W / 2))" "$((BURST_Y + BURST_H / 2))"
state_after after-queue-burst
QUEUE_BURST_JSON="$(a11y_after after-queue-burst)"
model_is queue open "$QUEUE_BURST_JSON"
model_is burst 4 "$QUEUE_BURST_JSON"
model_is burst-dismiss 1 "$QUEUE_BURST_JSON"
model_is burst-b-remaining 1000 "$QUEUE_BURST_JSON"
read -r QUEUE_A_X QUEUE_A_Y QUEUE_A_W QUEUE_A_H <<<"$(bounds_of status 'Burst A' "$QUEUE_BURST_JSON")"
read -r QUEUE_B_X QUEUE_B_Y QUEUE_B_W QUEUE_B_H <<<"$(bounds_of status 'Burst B' "$QUEUE_BURST_JSON")"
read -r QUEUE_C_X QUEUE_C_Y QUEUE_C_W QUEUE_C_H <<<"$(bounds_of alert 'Burst C' "$QUEUE_BURST_JSON")"
read -r QUEUE_D_X QUEUE_D_Y QUEUE_D_W QUEUE_D_H <<<"$(bounds_of alert 'Burst D' "$QUEUE_BURST_JSON")"
if [[ "$QUEUE_A_W" -ne 0 || "$QUEUE_A_H" -ne 0 ]]; then
    fail "queue overflow exposed the newest Burst A instead of hiding it"
fi
for dimensions in \
    "$QUEUE_B_W $QUEUE_B_H" "$QUEUE_C_W $QUEUE_C_H" \
    "$QUEUE_D_W $QUEUE_D_H"; do
    set -- $dimensions
    if [[ "$1" -le 0 || "$2" -le 0 ]]; then
        fail "queue overflow hid an oldest toast: $dimensions"
    fi
done
QUEUE_BURST_SHOT="$(shot after-queue-burst)"
echo "PASS queue kept oldest B,C,D visible and hid newest A without dismissal shot=$QUEUE_BURST_SHOT"

control "move $((QUEUE_B_X + QUEUE_B_W / 2)) $((QUEUE_B_Y + QUEUE_B_H / 2))"
wait_log "SMOKE action=move x=$((QUEUE_B_X + QUEUE_B_W / 2)) y=$((QUEUE_B_Y + QUEUE_B_H / 2))"
sleep 0.5
state_after after-toast-hover
HOVER_JSON="$(a11y_after after-toast-hover)"
model_is burst 4 "$HOVER_JSON"
model_is burst-b-remaining 1000 "$HOVER_JSON"

click_at "$((CLOCK_X + CLOCK_W / 2))" "$((CLOCK_Y + CLOCK_H / 2))"
state_after after-toast-hover-clock
HOVER_CLOCK_JSON="$(a11y_after after-toast-hover-clock)"
model_is clock 118000 "$HOVER_CLOCK_JSON"
model_is burst 4 "$HOVER_CLOCK_JSON"
model_is burst-b-remaining 1000 "$HOVER_CLOCK_JSON"
HOVER_SHOT="$(shot after-toast-hover)"
echo "PASS hover paused Burst B at 1000ms while the shared clock advanced to 118000 shot=$HOVER_SHOT"

control leave
wait_log "SMOKE action=leave"
sleep 0.5
state_after after-hover-leave
HOVER_LEAVE_JSON="$(a11y_after after-hover-leave)"
model_is burst 4 "$HOVER_LEAVE_JSON"
model_is burst-b-remaining 1000 "$HOVER_LEAVE_JSON"

click_at "$((CLOCK_X + CLOCK_W / 2))" "$((CLOCK_Y + CLOCK_H / 2))"
state_after after-paused-expiry-1
PAUSED_EXPIRY_1_JSON="$(a11y_after after-paused-expiry-1)"
model_is clock 124000 "$PAUSED_EXPIRY_1_JSON"
model_is burst 1 "$PAUSED_EXPIRY_1_JSON"
model_is burst-dismiss 4 "$PAUSED_EXPIRY_1_JSON"

click_at "$((CLOCK_X + CLOCK_W / 2))" "$((CLOCK_Y + CLOCK_H / 2))"
state_after after-paused-expiry-2
PAUSED_EXPIRY_2_JSON="$(a11y_after after-paused-expiry-2)"
model_is clock 130000 "$PAUSED_EXPIRY_2_JSON"
model_is burst 0 "$PAUSED_EXPIRY_2_JSON"
model_is burst-dismiss 5 "$PAUSED_EXPIRY_2_JSON"

click_at "$((CLOCK_X + CLOCK_W / 2))" "$((CLOCK_Y + CLOCK_H / 2))"
state_after after-paused-expiry-idempotent
IDEMPOTENT_JSON="$(a11y_after after-paused-expiry-idempotent)"
model_is clock 136000 "$IDEMPOTENT_JSON"
model_is burst 0 "$IDEMPOTENT_JSON"
model_is burst-dismiss 5 "$IDEMPOTENT_JSON"
echo "PASS pause released from remaining time; expiry dismissed each toast once (5 total)"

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
echo "macos-overlays-smoke screenshots: initial.png after-modal-open.png after-popover-open.png after-toast-open.png after-popover-toast.png after-edge-popover.png after-scroll-popover.png after-scroll-clipped.png after-burst-replace.png after-queue-burst.png after-toast-hover.png"
