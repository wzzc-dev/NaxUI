#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_WINDOW_STATE_SMOKE_BIN:-$ROOT/build-macos/window_state_probe_smoke}"
OUTDIR="${NAXUI_WINDOW_STATE_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/window_state}"
TITLE="${NAXUI_WINDOW_STATE_SMOKE_TITLE:-NaxUI Window State Probe}"
CONTENT_W=420
CONTENT_H=360

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS window-state smoke must run on macOS" >&2
    exit 2
fi
if [[ "$(launchctl managername 2>/dev/null || true)" != "Aqua" ]]; then
    echo "error: window-state smoke requires a logged-in Aqua session" >&2
    exit 2
fi
if ! pgrep -x WindowServer >/dev/null 2>&1; then
    echo "error: WindowServer is not running" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: smoke binary not found at $BIN" >&2
    echo "       build examples/window_state_probe with NAXUI_MACOS_SMOKE_OUTPUT=$BIN first" >&2
    exit 2
fi
for tool in screencapture sips xcrun python3 stat file launchctl pgrep; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS window-state smoke" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR"
CONTROL="$OUTDIR/controls.txt"
LOG="$OUTDIR/app.log"
ACTIONS="$OUTDIR/actions.log"
KEYLOG="$OUTDIR/keyinject.log"
WCTL="$OUTDIR/macos_window_ctl"
KEYINJECT="$OUTDIR/macos_key_inject"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
: >"$CONTROL"
: >"$LOG"
: >"$ACTIONS"
: >"$KEYLOG"
APP_PID=""
LAST_INFO=""
LAST_PROBE_LINE=""
LAST_SHOT_NAME=""
LAST_SHOT_W=0
LAST_SHOT_H=0
LAST_SHOT_COLORS=0
LAST_SHOT_HASH=""
ACTION_N=0

cleanup() {
    if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

fail() {
    echo "FAIL $*" >&2
    echo "---- app.log (tail) ----" >&2
    tail -n 120 "$LOG" >&2 || true
    echo "---- actions.log ----" >&2
    cat "$ACTIONS" >&2 || true
    echo "---- keyinject.log ----" >&2
    cat "$KEYLOG" >&2 || true
    exit 1
}

precondition() {
    echo "error: $*" >&2
    exit 2
}

field() {
    local key="$1"
    local text="$2"
    local token
    for token in $text; do
        case "$token" in
            "$key"=*)
                printf '%s' "${token#*=}"
                return 0
                ;;
        esac
    done
    return 1
}

control() {
    printf '%s\n' "$*" >>"$CONTROL"
}

log_action() {
    printf '%s\n' "$*" | tee -a "$ACTIONS"
}

wait_log() {
    local pattern="$1"
    local timeout="${2:-15}"
    local limit=$((timeout * 10))
    local i
    for ((i = 0; i < limit; i += 1)); do
        if grep -Fq "$pattern" "$LOG"; then
            return 0
        fi
        if [[ -n "$APP_PID" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
            fail "app exited while waiting for: $pattern"
        fi
        sleep 0.1
    done
    fail "timed out waiting for: $pattern"
}

wait_log_after() {
    local mark="$1"
    local pattern="$2"
    local timeout="${3:-15}"
    local limit=$((timeout * 10))
    local i
    for ((i = 0; i < limit; i += 1)); do
        if sed -n "$((mark + 1)),\$p" "$LOG" | grep -Fq "$pattern"; then
            return 0
        fi
        if [[ -n "$APP_PID" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
            fail "app exited while waiting after line $mark for: $pattern"
        fi
        sleep 0.1
    done
    fail "timed out waiting after line $mark for: $pattern"
}

log_mark() {
    wc -l <"$LOG" | tr -d ' '
}

key_inject() {
    assert_frontmost
    local output
    if ! output="$("$KEYINJECT" "$@" 2>&1)"; then
        printf '%s\n' "$output" | tee -a "$KEYLOG" >&2
        fail "HID key injection failed: $*"
    fi
    printf '%s\n' "$output" | tee -a "$KEYLOG"
}

assert_frontmost() {
    local line actual
    if ! line="$("$WCTL" frontmost 2>&1)"; then
        fail "could not query the macOS frontmost application: $line"
    fi
    actual="$(field frontmost "$line")"
    if [[ "$actual" != "$APP_PID" ]]; then
        fail "window-state probe is not frontmost: ${line} (expected pid $APP_PID)"
    fi
}

assert_probe() {
    local line="$1"
    local key="$2"
    local expected="$3"
    local actual
    actual="$(field "$key" "$line")"
    if [[ "$actual" != "$expected" ]]; then
        fail "probe $key=$actual, expected $expected in: $line"
    fi
}

assert_int_near() {
    local actual="$1"
    local expected="$2"
    local tolerance="$3"
    local label="$4"
    if [[ ! "$actual" =~ ^-?[0-9]+$ ]]; then
        fail "$label is not an integer: '$actual'"
    fi
    if (( actual < expected - tolerance || actual > expected + tolerance )); then
        fail "$label=$actual, expected $expected +/-$tolerance"
    fi
}

probe_mark() {
    printf '%s' "$(log_mark)"
}

window_info() {
    if ! LAST_INFO="$("$WCTL" info "$COCOA_WINDOW" 2>&1)"; then
        fail "CGWindowList could not read window $COCOA_WINDOW: $LAST_INFO"
    fi
}

info_field() {
    field "$1" "$LAST_INFO"
}

assert_bounds_near() {
    local bounds="$1"
    local want_x="$2"
    local want_y="$3"
    local want_w="$4"
    local want_h="$5"
    local tolerance="$6"
    local label="$7"
    local x y w h
    IFS=',' read -r x y w h <<<"$bounds"
    assert_int_near "$x" "$want_x" "$tolerance" "$label x"
    assert_int_near "$y" "$want_y" "$tolerance" "$label y"
    assert_int_near "$w" "$want_w" "$tolerance" "$label width"
    assert_int_near "$h" "$want_h" "$tolerance" "$label height"
}

wait_bounds() {
    local want_x="$1"
    local want_y="$2"
    local want_w="$3"
    local want_h="$4"
    local tolerance="$5"
    local timeout="$6"
    local label="$7"
    local limit=$((timeout * 10))
    local i x y w h bounds
    for ((i = 0; i < limit; i += 1)); do
        window_info
        # macOS ships bash 3.2: an IFS=, prefix on read leaks into the command
        # substitution, so the helper would no longer split on whitespace.
        # Resolve bounds first, then split it.
        bounds="$(info_field bounds)"
        IFS=',' read -r x y w h <<<"$bounds"
        if (( x >= want_x - tolerance && x <= want_x + tolerance &&
              y >= want_y - tolerance && y <= want_y + tolerance &&
              w >= want_w - tolerance && w <= want_w + tolerance &&
              h >= want_h - tolerance && h <= want_h + tolerance )); then
            return 0
        fi
        sleep 0.1
    done
    fail "$label bounds did not settle to $want_x,$want_y ${want_w}x$want_h +/-$tolerance; last=$LAST_INFO"
}

wait_onscreen() {
    local expected="$1"
    local timeout="$2"
    local label="$3"
    local limit=$((timeout * 10))
    local i onscreen
    for ((i = 0; i < limit; i += 1)); do
        window_info
        onscreen="$(info_field onscreen)"
        if [[ "$onscreen" == "$expected" ]]; then
            return 0
        fi
        sleep 0.1
    done
    fail "$label onscreen did not become $expected; last=$LAST_INFO"
}

shot_window() {
    assert_frontmost
    local name="$1"
    local png="$OUTDIR/$name.png"
    local bmp="$OUTDIR/$name.bmp"
    local stats_file="$OUTDIR/$name.stats.txt"
    local bytes width height colors hash
    if ! screencapture -x -o -l "$COCOA_WINDOW" "$png"; then
        fail "$name screencapture failed"
    fi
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
    "$PYTHON" "$STATS" "$bmp" >"$stats_file"
    colors="$(awk -F= '/^colors=/{print $2}' "$stats_file")"
    hash="$(awk -F= '/^sha256=/{print $2}' "$stats_file")"
    if [[ -z "$colors" || "$colors" -lt 20 ]]; then
        fail "$name screenshot is visually flat: colors=${colors:-unknown}"
    fi
    LAST_SHOT_NAME="$name"
    LAST_SHOT_W="$width"
    LAST_SHOT_H="$height"
    LAST_SHOT_COLORS="$colors"
    LAST_SHOT_HASH="$hash"
    printf 'shot=%s bytes=%s width=%s height=%s colors=%s hash=%s\n' \
        "$name" "$bytes" "$width" "$height" "$colors" "$hash"
}

desktop_shot() {
    local name="$1"
    local png="$OUTDIR/$name.png"
    local bmp="$OUTDIR/$name.bmp"
    local stats_file="$OUTDIR/$name.stats.txt"
    local bytes width height colors hash
    if ! screencapture -x "$png"; then
        fail "$name desktop screencapture failed"
    fi
    bytes="$(stat -f%z "$png")"
    if [[ "$bytes" -lt 10000 ]]; then
        fail "$name desktop screenshot is too small: $bytes bytes"
    fi
    width="$(sips -g pixelWidth "$png" | awk '/pixelWidth/{print $2}')"
    height="$(sips -g pixelHeight "$png" | awk '/pixelHeight/{print $2}')"
    if [[ -z "$width" || -z "$height" ]]; then
        fail "$name desktop dimensions are unknown"
    fi
    sips -s format bmp "$png" --out "$bmp" >/dev/null
    "$PYTHON" "$STATS" "$bmp" >"$stats_file"
    colors="$(awk -F= '/^colors=/{print $2}' "$stats_file")"
    hash="$(awk -F= '/^sha256=/{print $2}' "$stats_file")"
    if [[ -z "$colors" || "$colors" -lt 20 ]]; then
        fail "$name desktop is visually flat: colors=${colors:-unknown}"
    fi
    LAST_SHOT_NAME="$name"
    LAST_SHOT_W="$width"
    LAST_SHOT_H="$height"
    LAST_SHOT_COLORS="$colors"
    LAST_SHOT_HASH="$hash"
    printf 'shot=%s bytes=%s width=%s height=%s colors=%s hash=%s\n' \
        "$name" "$bytes" "$width" "$height" "$colors" "$hash"
}

send_action() {
    local keycode="$1"
    local action="$2"
    local settle="$3"
    local shot_kind="$4"
    local mark line name
    ACTION_N=$((ACTION_N + 1))
    "$WCTL" activate "$APP_PID" >/dev/null ||
        fail "could not activate the window-state probe before $action"
    assert_frontmost
    sleep 0.15
    mark="$(probe_mark)"
    key_inject key "$keycode"
    wait_log_after "$mark" "window-state-probe action=$action " 20
    line="$(grep -F "window-state-probe action=$action " "$LOG" | tail -n 1)"
    sleep "$settle"
    LAST_PROBE_LINE="$line"
    window_info
    printf -v name '%02d-%s' "$ACTION_N" "$action"
    case "$shot_kind" in
        window) shot_window "$name" ;;
        desktop) desktop_shot "$name" ;;
        none) ;;
        *) fail "unknown shot kind $shot_kind" ;;
    esac
    log_action "$name probe=$line info=$LAST_INFO shot=$LAST_SHOT_NAME"
}

report_state() {
    send_action 123 report-left 0.5 window
    printf '%s\n' "$LAST_PROBE_LINE"
}

echo "== compile key injector and Cocoa window probe =="
xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
    "$ROOT/tests/smoke/macos_key_inject.m" \
    -framework ApplicationServices -framework CoreGraphics \
    -o "$KEYINJECT" || precondition "could not build macos_key_inject"
xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
    "$ROOT/tests/smoke/macos_window_ctl.m" \
    -framework Cocoa -framework CoreGraphics -o "$WCTL" ||
    precondition "could not build macos_window_ctl"

if ! CHECK_OUTPUT="$("$KEYINJECT" check 2>&1)"; then
    printf '%s\n' "$CHECK_OUTPUT" | tee -a "$KEYLOG" >&2
    precondition "Accessibility or Screen Recording permission is missing; grant both to the terminal/host process"
fi
printf '%s\n' "$CHECK_OUTPUT" | tee -a "$KEYLOG"

echo "== launch real Cocoa window-state probe =="
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_CONTROL_FILE="$CONTROL" "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!

wait_log "macOS window id=" 20
wait_log "RENDER backend=metal first-frame=1" 20
WINDOW_LINE="$(grep '^\[NaxUI\] macOS window id=' "$LOG" | tail -n 1)"
WINDOW_ID="$(sed -n -E 's/.*window[ -]id=([0-9][0-9]*).*/\1/p' <<<"$WINDOW_LINE")"
COCOA_WINDOW="$(sed -n 's/.*cocoa-window=\([0-9][0-9]*\).*/\1/p' <<<"$WINDOW_LINE")"
SCALE="$(field scale "$WINDOW_LINE")"
CONTENT="$(field content "$WINDOW_LINE")"
if [[ -z "$WINDOW_ID" || -z "$COCOA_WINDOW" || -z "$SCALE" ]]; then
    fail "backend did not report window-id/cocoa-window/scale: $WINDOW_LINE"
fi
if [[ "$CONTENT" != "${CONTENT_W}x${CONTENT_H}" ]]; then
    fail "backend content=$CONTENT, expected ${CONTENT_W}x${CONTENT_H}"
fi
if [[ "$SCALE" -lt 1 ]]; then
    fail "backend scale=$SCALE"
fi
if ! "$WCTL" activate "$APP_PID" >"$OUTDIR/activate.txt"; then
    fail "could not activate the window-state probe"
fi
assert_frontmost
sleep 0.6
CG_LINE="$("$WCTL" find "$APP_PID" "$TITLE")"
CG_WINDOW="$(field window "$CG_LINE")"
CG_ONSCREEN="$(field onscreen "$CG_LINE")"
CG_INITIAL_BOUNDS="$(field bounds "$CG_LINE")"
if [[ "$CG_WINDOW" != "$COCOA_WINDOW" || "$CG_ONSCREEN" != "1" ]]; then
    fail "CGWindowList does not report the on-screen Cocoa window: $CG_LINE"
fi
IFS=',' read -r INITIAL_X INITIAL_Y INITIAL_W INITIAL_H <<<"$CG_INITIAL_BOUNDS"
assert_int_near "$INITIAL_X" 120 10 "initial CG x"
assert_int_near "$INITIAL_Y" 90 10 "initial CG y"
assert_int_near "$INITIAL_W" "$CONTENT_W" 6 "initial CG width"
if (( INITIAL_H < CONTENT_H )); then
    fail "initial CG height $INITIAL_H is smaller than content $CONTENT_H"
fi
SCREEN_LINE="$("$WCTL" screen)"
SCREEN_FRAME="$(field frame "$SCREEN_LINE")"
SCREEN_VISIBLE="$(field visible "$SCREEN_LINE")"
SCREEN_SCALE="$(field scale "$SCREEN_LINE")"
if [[ -z "$SCREEN_FRAME" || -z "$SCREEN_VISIBLE" || -z "$SCREEN_SCALE" ]]; then
    fail "screen helper returned incomplete geometry: $SCREEN_LINE"
fi
IFS=',' read -r FRAME_X FRAME_Y FRAME_W FRAME_H <<<"$SCREEN_FRAME"
IFS=',' read -r WORK_X WORK_Y WORK_W WORK_H <<<"$SCREEN_VISIBLE"
echo "PASS window id=$WINDOW_ID cocoa=$COCOA_WINDOW onscreen=1 bounds=$CG_INITIAL_BOUNDS"
echo "PASS primary screen frame=$SCREEN_FRAME visible=$SCREEN_VISIBLE scale=$SCREEN_SCALE"
shot_window initial
log_action "initial bounds=$CG_INITIAL_BOUNDS screen=$SCREEN_LINE shot=$LAST_SHOT_NAME"
if (( LAST_SHOT_H <= CONTENT_H * SCALE )); then
    fail "initial screenshot height $LAST_SHOT_H lacks window chrome (content=$((CONTENT_H * SCALE)))"
fi
INITIAL_SHOT_H="$LAST_SHOT_H"

key_inject key 48
sleep 0.4
send_action 123 report-left 0.4 window
assert_probe "$LAST_PROBE_LINE" result ok
assert_probe "$LAST_PROBE_LINE" detail none
assert_probe "$LAST_PROBE_LINE" mode 0
assert_probe "$LAST_PROBE_LINE" mode_name restored
assert_probe "$LAST_PROBE_LINE" borderless 0
assert_probe "$LAST_PROBE_LINE" known 1
assert_probe "$LAST_PROBE_LINE" x 120
assert_probe "$LAST_PROBE_LINE" y 90
assert_probe "$LAST_PROBE_LINE" width 420
assert_probe "$LAST_PROBE_LINE" height 360
echo "PASS initial probe $LAST_PROBE_LINE"

send_action 124 maximize 1.8 window
assert_probe "$LAST_PROBE_LINE" result ok
assert_probe "$LAST_PROBE_LINE" detail none
assert_probe "$LAST_PROBE_LINE" mode 1
assert_probe "$LAST_PROBE_LINE" mode_name maximized
wait_bounds "$WORK_X" "$WORK_Y" "$WORK_W" "$WORK_H" 10 15 "maximized"
window_info
assert_bounds_near "$(info_field bounds)" "$WORK_X" "$WORK_Y" "$WORK_W" "$WORK_H" 10 "maximized"
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 1
assert_bounds_near "$(info_field bounds)" "$WORK_X" "$WORK_Y" "$WORK_W" "$WORK_H" 10 "maximized report"
echo "PASS maximize mode=1 work-area bounds"

send_action 115 restore 1.2 window
assert_probe "$LAST_PROBE_LINE" result ok
assert_probe "$LAST_PROBE_LINE" detail none
assert_probe "$LAST_PROBE_LINE" mode 0
assert_probe "$LAST_PROBE_LINE" mode_name restored
assert_probe "$LAST_PROBE_LINE" x 120
assert_probe "$LAST_PROBE_LINE" y 90
assert_probe "$LAST_PROBE_LINE" width 420
assert_probe "$LAST_PROBE_LINE" height 360
wait_bounds "$INITIAL_X" "$INITIAL_Y" "$INITIAL_W" "$INITIAL_H" 6 12 "restored"
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 0
echo "PASS restore mode=0 initial bounds"

send_action 119 fullscreen 2.5 window
assert_probe "$LAST_PROBE_LINE" result ok
assert_probe "$LAST_PROBE_LINE" detail none
wait_bounds "$FRAME_X" "$FRAME_Y" "$FRAME_W" "$FRAME_H" 10 20 "fullscreen"
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 3
assert_probe "$REPORT_LINE" mode_name fullscreen
window_info
assert_bounds_near "$(info_field bounds)" "$FRAME_X" "$FRAME_Y" "$FRAME_W" "$FRAME_H" 10 "fullscreen report"
echo "PASS fullscreen mode=3 screen bounds"

send_action 125 move 0.5 window
assert_probe "$LAST_PROBE_LINE" result unsupported
assert_probe "$LAST_PROBE_LINE" detail fullscreen-move-conflict
assert_probe "$LAST_PROBE_LINE" mode 3
window_info
assert_bounds_near "$(info_field bounds)" "$FRAME_X" "$FRAME_Y" "$FRAME_W" "$FRAME_H" 10 "fullscreen move conflict"
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 3
echo "PASS fullscreen move conflict stayed fullscreen"

send_action 116 borderless-on 0.5 window
assert_probe "$LAST_PROBE_LINE" result unsupported
assert_probe "$LAST_PROBE_LINE" detail fullscreen-borderless-conflict
assert_probe "$LAST_PROBE_LINE" mode 3
assert_probe "$LAST_PROBE_LINE" borderless 0
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 3
assert_probe "$REPORT_LINE" borderless 0
echo "PASS fullscreen borderless conflict stayed fullscreen"

send_action 115 restore 2.2 window
assert_probe "$LAST_PROBE_LINE" result ok
assert_probe "$LAST_PROBE_LINE" detail none
wait_bounds "$INITIAL_X" "$INITIAL_Y" "$INITIAL_W" "$INITIAL_H" 6 20 "restore-from-fullscreen"
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 0
assert_probe "$REPORT_LINE" mode_name restored
echo "PASS restore from fullscreen"

send_action 125 move 1.0 window
assert_probe "$LAST_PROBE_LINE" result ok
assert_probe "$LAST_PROBE_LINE" detail none
assert_probe "$LAST_PROBE_LINE" mode 0
assert_probe "$LAST_PROBE_LINE" x 40
assert_probe "$LAST_PROBE_LINE" y 60
wait_bounds 40 60 "$INITIAL_W" "$INITIAL_H" 8 12 "moved"
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 0
assert_probe "$REPORT_LINE" x 40
assert_probe "$REPORT_LINE" y 60
window_info
assert_bounds_near "$(info_field bounds)" 40 60 "$INITIAL_W" "$INITIAL_H" 8 "moved report"
echo "PASS move x=40 y=60"

send_action 116 borderless-on 1.2 window
assert_probe "$LAST_PROBE_LINE" result ok
assert_probe "$LAST_PROBE_LINE" detail none
assert_probe "$LAST_PROBE_LINE" mode 0
assert_probe "$LAST_PROBE_LINE" borderless 1
wait_bounds 40 60 "$CONTENT_W" "$CONTENT_H" 6 12 "borderless-on"
if (( LAST_SHOT_H < CONTENT_H * SCALE - 4 * SCALE ||
      LAST_SHOT_H > CONTENT_H * SCALE + 4 * SCALE )); then
    fail "borderless screenshot height $LAST_SHOT_H, expected about $((CONTENT_H * SCALE))"
fi
control key-state 0
wait_log "SMOKE action=key-state id=0" 10
KEY_STATE_LINE="$(grep -F 'SMOKE action=key-state id=0' "$LOG" | tail -n 1)"
assert_probe "$KEY_STATE_LINE" can-key 1
assert_probe "$KEY_STATE_LINE" key 1
assert_probe "$KEY_STATE_LINE" can-main 1
assert_probe "$KEY_STATE_LINE" responder 1
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 0
assert_probe "$REPORT_LINE" borderless 1
echo "PASS borderless-on mode=restored canBecomeKey=1 keyboard focus kept height=${LAST_SHOT_H}px"

send_action 124 maximize 0.8 window
assert_probe "$LAST_PROBE_LINE" result unsupported
assert_probe "$LAST_PROBE_LINE" detail borderless-maximize-conflict
assert_probe "$LAST_PROBE_LINE" mode 0
assert_probe "$LAST_PROBE_LINE" borderless 1
window_info
assert_bounds_near "$(info_field bounds)" 40 60 "$CONTENT_W" "$CONTENT_H" 6 "borderless maximize conflict"
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 0
assert_probe "$REPORT_LINE" borderless 1
echo "PASS borderless maximize conflict"

send_action 119 fullscreen 0.8 window
assert_probe "$LAST_PROBE_LINE" result unsupported
assert_probe "$LAST_PROBE_LINE" detail borderless-fullscreen-conflict
assert_probe "$LAST_PROBE_LINE" mode 0
assert_probe "$LAST_PROBE_LINE" borderless 1
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 0
assert_probe "$REPORT_LINE" borderless 1
echo "PASS borderless fullscreen conflict"

send_action 121 borderless-off 1.2 window
assert_probe "$LAST_PROBE_LINE" result ok
assert_probe "$LAST_PROBE_LINE" detail none
assert_probe "$LAST_PROBE_LINE" mode 0
assert_probe "$LAST_PROBE_LINE" borderless 0
window_info
if (( $(info_field bounds | cut -d, -f4) < CONTENT_H )); then
    fail "borderless-off did not restore titlebar height: $LAST_INFO"
fi
if (( LAST_SHOT_H < CONTENT_H * SCALE + 10 * SCALE ||
      LAST_SHOT_H < INITIAL_SHOT_H - 10 * SCALE ||
      LAST_SHOT_H > INITIAL_SHOT_H + 10 * SCALE )); then
    fail "borderless-off screenshot height $LAST_SHOT_H, expected about $INITIAL_SHOT_H"
fi
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 0
assert_probe "$REPORT_LINE" borderless 0
echo "PASS borderless-off restored titlebar"
window_info
BORDERLESS_OFF_BOUNDS="$(info_field bounds)"
IFS=',' read -r POST_X POST_Y POST_W POST_H <<<"$BORDERLESS_OFF_BOUNDS"

send_action 124 maximize 1.8 window
assert_probe "$LAST_PROBE_LINE" result ok
assert_probe "$LAST_PROBE_LINE" detail none
assert_probe "$LAST_PROBE_LINE" mode 1
assert_probe "$LAST_PROBE_LINE" mode_name maximized
wait_bounds "$WORK_X" "$WORK_Y" "$WORK_W" "$WORK_H" 10 15 "maximized-after-borderless"
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 1
echo "PASS maximize after borderless-off mode=1 work-area bounds"

send_action 115 restore 1.2 window
assert_probe "$LAST_PROBE_LINE" result ok
assert_probe "$LAST_PROBE_LINE" detail none
assert_probe "$LAST_PROBE_LINE" mode 0
assert_probe "$LAST_PROBE_LINE" mode_name restored
wait_bounds "$POST_X" "$POST_Y" "$POST_W" "$POST_H" 6 12 "restored-after-borderless"
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 0
echo "PASS restore after borderless-off mode=0 bounds=$BORDERLESS_OFF_BOUNDS"

send_action 126 minimize 0.9 desktop
assert_probe "$LAST_PROBE_LINE" result ok
assert_probe "$LAST_PROBE_LINE" detail none
assert_probe "$LAST_PROBE_LINE" mode 2
assert_probe "$LAST_PROBE_LINE" mode_name minimized
wait_onscreen 0 10 "minimized"
if (( LAST_SHOT_W <= 0 || LAST_SHOT_H <= 0 )); then
    fail "minimized desktop screenshot has invalid dimensions"
fi
echo "PASS minimize mode=2 onscreen=0 desktop shot"

control set-mode 0 0
wait_log "SMOKE action=set-mode id=0 requested=0 result=1" 10
RESTORE_LINE="$(grep -F 'SMOKE action=set-mode id=0 requested=0 result=1' "$LOG" | tail -n 1)"
assert_probe "$RESTORE_LINE" observed 0
wait_onscreen 1 10 "restored-from-minimize"
REPORT_LINE="$(report_state)"
assert_probe "$REPORT_LINE" mode 0
assert_probe "$REPORT_LINE" mode_name restored
echo "PASS minimize restore observed=restored onscreen=1"

control close
wait_log "SMOKE action=close requested" 15
for ((i = 0; i < 120; i += 1)); do
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if kill -0 "$APP_PID" 2>/dev/null; then
    fail "closing the window-state probe did not exit the event loop"
fi
set +e
wait "$APP_PID"
APP_STATUS=$?
set -e
APP_PID=""
if [[ "$APP_STATUS" -ne 0 ]]; then
    fail "window-state probe exit status $APP_STATUS, expected 0"
fi

echo "SUMMARY PASS"
echo "window-state-macos-smoke artifacts=$OUTDIR"
echo "window-state-macos-smoke action logs: actions.log"
