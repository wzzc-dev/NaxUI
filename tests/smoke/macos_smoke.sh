#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/native_counter_smoke}"
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/smoke}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Native Counter}"
INITIAL_W=480
INITIAL_H=620
RESIZED_W=620
RESIZED_H=420

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: smoke binary not found at $BIN" >&2
    echo "       run scripts/build-native-macos.sh first" >&2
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

shot() {
    local name="$1"
    local with_regions="${2:-no}"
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
    if [[ "$with_regions" == "regions" ]]; then
        "$PYTHON" "$STATS" "$bmp" --regions > "$stats_file"
    else
        "$PYTHON" "$STATS" "$bmp" > "$stats_file"
    fi
    colors="$(awk -F= '/^colors=/{print $2}' "$stats_file")"
    hash="$(awk -F= '/^sha256=/{print $2}' "$stats_file")"
    if [[ -z "$colors" || "$colors" -lt 20 ]]; then
        fail "$name screenshot is visually flat: colors=${colors:-unknown}"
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

wait_log "macOS window id=" 20
WINDOW_ID="$(sed -n 's/.*macOS window id=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
if [[ -z "$WINDOW_ID" ]]; then
    fail "backend did not report a window id"
fi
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

control "state initial"
wait_log "SMOKE state label=initial"
INITIAL_STATE="$(state_line initial)"
CONTENT_SIZE="$(state_field content "$INITIAL_STATE")"
CONTENT_W="${CONTENT_SIZE%x*}"
CONTENT_H="${CONTENT_SIZE#*x}"
SCALE="$(state_field scale "$INITIAL_STATE")"
INITIAL_HASH="$(state_field framebuffer "$INITIAL_STATE")"
if [[ "$CONTENT_W" != "$INITIAL_W" || "$CONTENT_H" != "$INITIAL_H" ]]; then
    fail "initial content ${CONTENT_SIZE}, expected ${INITIAL_W}x${INITIAL_H}"
fi
if [[ "$SCALE" -lt 1 ]]; then
    fail "invalid backing scale $SCALE"
fi
echo "PASS initial state $INITIAL_STATE"

INITIAL_SHOT="$(shot initial regions)"
INITIAL_SHOT_W="$(state_field width "$INITIAL_SHOT")"
INITIAL_SHOT_H="$(state_field height "$INITIAL_SHOT")"
INITIAL_SHOT_HASH="$(state_field hash "$INITIAL_SHOT")"
if [[ "$INITIAL_SHOT_W" != "$((CONTENT_W * SCALE))" ]]; then
    fail "initial screenshot width $INITIAL_SHOT_W, expected $((CONTENT_W * SCALE))"
fi
if [[ "$INITIAL_SHOT_H" -le "$((CONTENT_H * SCALE))" ]]; then
    fail "initial screenshot lacks window chrome: $INITIAL_SHOT_H"
fi
CHROME_PX=$((INITIAL_SHOT_H - CONTENT_H * SCALE))
echo "PASS initial screenshot $INITIAL_SHOT chrome=${CHROME_PX}px"

BLUE_LINE="$(grep '^blue=' "$OUTDIR/initial.stats.txt")"
INPUT_LINE="$(grep '^input=' "$OUTDIR/initial.stats.txt")"
IFS=, read -r BLUE_CX BLUE_CY _ _ _ _ _ <<<"${BLUE_LINE#blue=}"
IFS=, read -r INPUT_CX INPUT_CY _ _ _ _ _ <<<"${INPUT_LINE#input=}"
CLICK_X=$((BLUE_CX / SCALE))
CLICK_Y=$(((BLUE_CY - CHROME_PX) / SCALE))
INPUT_X=$((INPUT_CX / SCALE))
INPUT_Y=$(((INPUT_CY - CHROME_PX) / SCALE))
if ((CLICK_X < 0 || CLICK_X >= CONTENT_W ||
     CLICK_Y < 0 || CLICK_Y >= CONTENT_H ||
     INPUT_X < 0 || INPUT_X >= CONTENT_W ||
     INPUT_Y < 0 || INPUT_Y >= CONTENT_H)); then
    fail "detected click points are outside content: button=${CLICK_X},${CLICK_Y} input=${INPUT_X},${INPUT_Y}"
fi

control "click $CLICK_X $CLICK_Y"
wait_log "SMOKE action=click x=$CLICK_X y=$CLICK_Y"
sleep 0.25
control "state after-click"
wait_log "SMOKE state label=after-click"
AFTER_CLICK_STATE="$(state_line after-click)"
AFTER_CLICK_HASH="$(state_field framebuffer "$AFTER_CLICK_STATE")"
if [[ "$AFTER_CLICK_HASH" == "$INITIAL_HASH" ]]; then
    fail "click did not change the framebuffer"
fi
control "a11y"
wait_log "SMOKE a11y="
if ! grep -Fq '"label":"13"' "$LOG"; then
    fail "click did not increment the shared model to 13"
fi
AFTER_CLICK_SHOT="$(shot after-click)"
AFTER_CLICK_SHOT_HASH="$(state_field hash "$AFTER_CLICK_SHOT")"
if [[ "$AFTER_CLICK_SHOT_HASH" == "$INITIAL_SHOT_HASH" ]]; then
    fail "click did not change the real window screenshot"
fi
echo "PASS click 12->13 framebuffer=$AFTER_CLICK_HASH shot=$AFTER_CLICK_SHOT"

control "click $INPUT_X $INPUT_Y"
wait_log "SMOKE action=click x=$INPUT_X y=$INPUT_Y"
sleep 0.25
control "state after-focus"
wait_log "SMOKE state label=after-focus"
AFTER_FOCUS_STATE="$(state_line after-focus)"
AFTER_FOCUS_HASH="$(state_field framebuffer "$AFTER_FOCUS_STATE")"
if [[ "$AFTER_FOCUS_HASH" == "$AFTER_CLICK_HASH" ]]; then
    fail "input click did not change focus/repaint"
fi
echo "PASS input focus framebuffer=$AFTER_FOCUS_HASH"

if ! "$WCTL" activate "$APP_PID" >/dev/null; then
    fail "could not reactivate the smoke application for keyboard input"
fi
if ! osascript -e 'tell application "System Events" to keystroke "Nax"' \
        >>"$OUTDIR/osascript.log" 2>&1; then
    if [[ "${NAXUI_MACOS_ALLOW_SYNTHETIC_KEYS:-0}" != "1" ]]; then
        fail "System Events keyboard input failed; grant Automation/Accessibility access or set NAXUI_MACOS_ALLOW_SYNTHETIC_KEYS=1"
    fi
    echo "WARN System Events unavailable; using an in-process NSEvent key injection"
    control "type Nax"
    KEYBOARD_MODE="synthetic-view-event"
else
    KEYBOARD_MODE="system-events"
fi
sleep 0.25
control "state after-keyboard"
wait_log "SMOKE state label=after-keyboard"
AFTER_KEYBOARD_STATE="$(state_line after-keyboard)"
AFTER_KEYBOARD_HASH="$(state_field framebuffer "$AFTER_KEYBOARD_STATE")"
if [[ "$AFTER_KEYBOARD_HASH" == "$AFTER_FOCUS_HASH" ]]; then
    fail "keyboard input did not change the framebuffer"
fi
if [[ "$KEYBOARD_MODE" == "system-events" ]]; then
    for character in N a x; do
        if ! grep -Fq "SMOKE key-down chars=$character length=1" "$LOG"; then
            fail "keyboard event for '$character' was not delivered"
        fi
    done
fi
AFTER_KEYBOARD_SHOT="$(shot after-keyboard)"
AFTER_KEYBOARD_SHOT_HASH="$(state_field hash "$AFTER_KEYBOARD_SHOT")"
if [[ "$AFTER_KEYBOARD_SHOT_HASH" == "$AFTER_CLICK_SHOT_HASH" ]]; then
    fail "keyboard did not change the real window screenshot"
fi
echo "PASS keyboard ${KEYBOARD_MODE} framebuffer=$AFTER_KEYBOARD_HASH shot=$AFTER_KEYBOARD_SHOT"

control "resize $RESIZED_W $RESIZED_H"
wait_log "SMOKE action=resize requested=${RESIZED_W}x${RESIZED_H}"
sleep 0.3
control "state after-resize"
wait_log "SMOKE state label=after-resize"
RESIZED_STATE="$(state_line after-resize)"
RESIZED_CONTENT="$(state_field content "$RESIZED_STATE")"
RESIZED_PIXELS="$(state_field pixels "$RESIZED_STATE")"
RESIZED_HASH="$(state_field framebuffer "$RESIZED_STATE")"
if [[ "$RESIZED_CONTENT" != "${RESIZED_W}x${RESIZED_H}" ]]; then
    fail "resize content ${RESIZED_CONTENT}, expected ${RESIZED_W}x${RESIZED_H}"
fi
if [[ "$RESIZED_PIXELS" != "$((RESIZED_W * SCALE))x$((RESIZED_H * SCALE))" ]]; then
    fail "resize backing pixels ${RESIZED_PIXELS}, expected $((RESIZED_W * SCALE))x$((RESIZED_H * SCALE))"
fi
if [[ "$RESIZED_HASH" == "$AFTER_KEYBOARD_HASH" ]]; then
    fail "resize did not relayout/repaint"
fi
RESIZED_WINDOW_LINE="$("$WCTL" info "$WINDOW_ID")"
if [[ "$(state_field onscreen "$RESIZED_WINDOW_LINE")" != "1" ]]; then
    fail "window is no longer on-screen after resize"
fi
RESIZED_SHOT="$(shot resized)"
RESIZED_SHOT_W="$(state_field width "$RESIZED_SHOT")"
RESIZED_SHOT_HASH="$(state_field hash "$RESIZED_SHOT")"
if [[ "$RESIZED_SHOT_W" != "$((RESIZED_W * SCALE))" ]]; then
    fail "resized screenshot width $RESIZED_SHOT_W, expected $((RESIZED_W * SCALE))"
fi
if [[ "$RESIZED_SHOT_HASH" == "$AFTER_KEYBOARD_SHOT_HASH" ]]; then
    fail "resize did not change the real window screenshot"
fi
echo "PASS resize ${CONTENT_SIZE}->${RESIZED_CONTENT} pixels=$RESIZED_PIXELS shot=$RESIZED_SHOT"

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
if "$WCTL" info "$WINDOW_ID" >/dev/null 2>&1; then
    fail "CGWindowList still reports the window after close"
fi
echo "PASS close event-loop exit=0 window-removed"

echo "SUMMARY PASS"
echo "macos-smoke artifact-dir=$OUTDIR"
echo "macos-smoke screenshots: initial.png after-click.png after-keyboard.png resized.png"
