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
if [[ "${NAXUI_SMOKE_ALLOW_COREGRAPHICS:-0}" == "1" ]]; then
    wait_log "RENDER backend=" 20
else
    wait_log "RENDER backend=metal first-frame=1" 20
fi
RENDER_LINE="$(grep '^RENDER backend=' "$LOG" | tail -n 1)"
if [[ -z "$RENDER_LINE" ]]; then
    fail "backend did not report a present backend"
fi
if [[ "$RENDER_LINE" == *"backend=metal first-frame=1"* ]]; then
    RENDER_EXPECTED="metal"
elif [[ "${NAXUI_SMOKE_ALLOW_COREGRAPHICS:-0}" == "1" ]]; then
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
INITIAL_RENDER="$(state_field render "$INITIAL_STATE")"
INITIAL_METAL_FRAMES="$(state_field metal-frames "$INITIAL_STATE")"
if [[ "$CONTENT_W" != "$INITIAL_W" || "$CONTENT_H" != "$INITIAL_H" ]]; then
    fail "initial content ${CONTENT_SIZE}, expected ${INITIAL_W}x${INITIAL_H}"
fi
if [[ "$SCALE" -lt 1 ]]; then
    fail "invalid backing scale $SCALE"
fi
if [[ "$INITIAL_RENDER" != "$RENDER_EXPECTED" ]]; then
    fail "initial present backend '$INITIAL_RENDER', expected '$RENDER_EXPECTED'"
fi
if [[ "$RENDER_EXPECTED" == "metal" && "$INITIAL_METAL_FRAMES" -lt 1 ]]; then
    fail "Metal backend reported no successful frames"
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

control "scroll 240 300 -480"
wait_log "SMOKE action=scroll x=240 y=300 amount=-480"
sleep 0.25
control "state after-scroll"
wait_log "SMOKE state label=after-scroll"
AFTER_SCROLL_STATE="$(state_line after-scroll)"
AFTER_SCROLL_HASH="$(state_field framebuffer "$AFTER_SCROLL_STATE")"
if [[ "$AFTER_SCROLL_HASH" == "$INITIAL_HASH" ]]; then
    fail "wheel scroll did not move the tall window content"
fi
AFTER_SCROLL_SHOT="$(shot after-scroll)"
echo "PASS scroll moved content framebuffer=$AFTER_SCROLL_HASH shot=$AFTER_SCROLL_SHOT"

control "scroll 240 300 480"
wait_log "SMOKE action=scroll x=240 y=300 amount=480"
sleep 0.25
control "state after-scroll-back"
wait_log "SMOKE state label=after-scroll-back"
AFTER_SCROLL_BACK_HASH="$(state_field framebuffer "$(state_line after-scroll-back)")"
if [[ "$AFTER_SCROLL_BACK_HASH" != "$INITIAL_HASH" ]]; then
    fail "wheel scroll did not return the window content to the top"
fi
echo "PASS scroll restored top framebuffer=$AFTER_SCROLL_BACK_HASH"

control "key down"
wait_log "SMOKE action=key name=down"
sleep 0.25
control "state after-key-down"
wait_log "SMOKE state label=after-key-down"
AFTER_KEY_DOWN_HASH="$(state_field framebuffer "$(state_line after-key-down)")"
if [[ "$AFTER_KEY_DOWN_HASH" == "$INITIAL_HASH" ]]; then
    fail "down arrow did not scroll the tall window content"
fi
echo "PASS down arrow moved content framebuffer=$AFTER_KEY_DOWN_HASH"

control "key end"
wait_log "SMOKE action=key name=end"
sleep 0.25
control "state after-key-end"
wait_log "SMOKE state label=after-key-end"
AFTER_KEY_END_HASH="$(state_field framebuffer "$(state_line after-key-end)")"
if [[ "$AFTER_KEY_END_HASH" == "$INITIAL_HASH" ||
      "$AFTER_KEY_END_HASH" == "$AFTER_KEY_DOWN_HASH" ]]; then
    fail "end key did not scroll to the bottom of the tall window content"
fi
echo "PASS end key moved to bottom framebuffer=$AFTER_KEY_END_HASH"

control "key pageup"
wait_log "SMOKE action=key name=pageup"
sleep 0.25
control "state after-key-pageup"
wait_log "SMOKE state label=after-key-pageup"
AFTER_KEY_PAGEUP_HASH="$(state_field framebuffer "$(state_line after-key-pageup)")"
if [[ "$AFTER_KEY_PAGEUP_HASH" != "$INITIAL_HASH" ]]; then
    fail "page up did not return the window content to the top"
fi
echo "PASS page up restored top framebuffer=$AFTER_KEY_PAGEUP_HASH"

control "key pagedown"
wait_log "SMOKE action=key name=pagedown"
sleep 0.25
control "state after-key-pagedown"
wait_log "SMOKE state label=after-key-pagedown"
AFTER_KEY_PAGEDOWN_HASH="$(state_field framebuffer "$(state_line after-key-pagedown)")"
if [[ "$AFTER_KEY_PAGEDOWN_HASH" == "$INITIAL_HASH" ]]; then
    fail "page down did not scroll the tall window content"
fi
echo "PASS page down moved content framebuffer=$AFTER_KEY_PAGEDOWN_HASH"

control "key home"
wait_log "SMOKE action=key name=home"
sleep 0.25
control "state after-key-home"
wait_log "SMOKE state label=after-key-home"
AFTER_KEY_HOME_HASH="$(state_field framebuffer "$(state_line after-key-home)")"
if [[ "$AFTER_KEY_HOME_HASH" != "$INITIAL_HASH" ]]; then
    fail "home key did not return the window content to the top"
fi
echo "PASS home key restored top framebuffer=$AFTER_KEY_HOME_HASH"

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
control "a11y-native after-click"
wait_log "SMOKE a11y-native label=after-click"
if ! grep -Fq "SMOKE a11y-native label=after-click count=" "$LOG"; then
    fail "native NSAccessibility children were not exposed"
fi
if ! grep -Fq "root-role=AXGroup" "$LOG"; then
    fail "native accessibility root is not an AXGroup"
fi
if ! grep -Fq "child0 role=AXStaticText" "$LOG"; then
    fail "native accessibility tree is missing AXStaticText children"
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

control "ime-mark にほん"
wait_log "SMOKE ime-state event=mark active=1 text=にほん utf16-len=3 caret-utf16=3 caret-bytes=9"
control "state after-ime-mark"
wait_log "SMOKE state label=after-ime-mark"
IME_MARK_STATE="$(state_line after-ime-mark)"
IME_MARK_HASH="$(state_field framebuffer "$IME_MARK_STATE")"
IME_MARK_RENDER="$(state_field render "$IME_MARK_STATE")"
if [[ "$IME_MARK_HASH" == "$AFTER_FOCUS_HASH" ]]; then
    fail "marked text did not repaint the framebuffer"
fi
if [[ "$IME_MARK_RENDER" != "$RENDER_EXPECTED" ]]; then
    fail "marked-text repaint changed the present backend to $IME_MARK_RENDER"
fi
IME_MARK_SHOT="$(shot after-ime-mark)"
echo "PASS IME marked text にほん caret-utf16=3 caret-bytes=9 shot=$IME_MARK_SHOT"

control "ime-select 1"
wait_log "SMOKE ime-state event=mark active=1 text=にほん utf16-len=3 caret-utf16=1 caret-bytes=3"
control "state after-ime-select"
wait_log "SMOKE state label=after-ime-select"
IME_SELECT_HASH="$(state_field framebuffer "$(state_line after-ime-select)")"
if [[ "$IME_SELECT_HASH" == "$IME_MARK_HASH" ]]; then
    fail "IME caret movement did not repaint the framebuffer"
fi
echo "PASS IME caret move caret-utf16=1 caret-bytes=3 framebuffer=$IME_SELECT_HASH"

control "ime-cancel"
wait_log "SMOKE ime-state event=cancel active=0 text= utf16-len=0 caret-utf16=0 caret-bytes=0"
control "state after-ime-cancel"
wait_log "SMOKE state label=after-ime-cancel"
IME_CANCEL_HASH="$(state_field framebuffer "$(state_line after-ime-cancel)")"
if [[ "$IME_CANCEL_HASH" != "$AFTER_FOCUS_HASH" ]]; then
    fail "IME cancel did not restore the focused framebuffer"
fi
echo "PASS IME cancel restored framebuffer=$IME_CANCEL_HASH"

control "ime-mark にほん"
wait_log "SMOKE ime-state event=mark active=1 text=にほん utf16-len=3 caret-utf16=3 caret-bytes=9"
control "ime-commit 日本"
wait_log "SMOKE ime-state event=commit active=0 text= utf16-len=0 caret-utf16=0 caret-bytes=0 committed=日本"
control "state after-ime-commit"
wait_log "SMOKE state label=after-ime-commit"
IME_COMMIT_STATE="$(state_line after-ime-commit)"
IME_COMMIT_HASH="$(state_field framebuffer "$IME_COMMIT_STATE")"
if [[ "$IME_COMMIT_HASH" == "$AFTER_FOCUS_HASH" || "$IME_COMMIT_HASH" == "$IME_CANCEL_HASH" ]]; then
    fail "IME commit did not update the shared model/framebuffer"
fi
control "a11y after-ime-commit"
wait_log "SMOKE a11y label=after-ime-commit"
if ! grep -Fq 'SMOKE a11y label=after-ime-commit json=' "$LOG" ||
        ! grep -Fq '"label":"日本"' "$LOG"; then
    fail "IME commit did not reach the shared input model"
fi
IME_COMMIT_SHOT="$(shot after-ime-commit)"
echo "PASS IME commit 日本 framebuffer=$IME_COMMIT_HASH shot=$IME_COMMIT_SHOT"

if ! "$WCTL" activate "$APP_PID" >/dev/null; then
    fail "could not reactivate the smoke application for keyboard input"
fi
if ! osascript -e 'tell application "System Events" to keystroke "Nax"' \
        -e 'tell application "System Events" to key code 36' \
        >>"$OUTDIR/osascript.log" 2>&1; then
    if [[ "${NAXUI_MACOS_ALLOW_SYNTHETIC_KEYS:-0}" != "1" ]]; then
        fail "System Events keyboard input failed; grant Automation/Accessibility access or set NAXUI_MACOS_ALLOW_SYNTHETIC_KEYS=1"
    fi
    echo "WARN System Events unavailable; using an in-process NSEvent key injection"
    control "type-exact Nax"
    KEYBOARD_MODE="synthetic-exact-text"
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
control "a11y after-keyboard"
wait_log "SMOKE a11y label=after-keyboard"
if ! grep -Fq '"label":"日本Nax"' "$LOG"; then
    fail "keyboard commit did not reach the shared input model"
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
RESIZED_RENDER="$(state_field render "$RESIZED_STATE")"
RESIZED_METAL_FRAMES="$(state_field metal-frames "$RESIZED_STATE")"
if [[ "$RESIZED_CONTENT" != "${RESIZED_W}x${RESIZED_H}" ]]; then
    fail "resize content ${RESIZED_CONTENT}, expected ${RESIZED_W}x${RESIZED_H}"
fi
if [[ "$RESIZED_PIXELS" != "$((RESIZED_W * SCALE))x$((RESIZED_H * SCALE))" ]]; then
    fail "resize backing pixels ${RESIZED_PIXELS}, expected $((RESIZED_W * SCALE))x$((RESIZED_H * SCALE))"
fi
if [[ "$RESIZED_HASH" == "$AFTER_KEYBOARD_HASH" ]]; then
    fail "resize did not relayout/repaint"
fi
if [[ "$RESIZED_RENDER" != "$RENDER_EXPECTED" ]]; then
    fail "resize present backend '$RESIZED_RENDER', expected '$RENDER_EXPECTED'"
fi
if [[ "$RENDER_EXPECTED" == "metal" && "$RESIZED_METAL_FRAMES" -le "$INITIAL_METAL_FRAMES" ]]; then
    fail "resize did not submit a new Metal frame"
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

echo "== launch forced CoreGraphics fallback =="
FALLBACK_CONTROL="$OUTDIR/fallback-controls.txt"
FALLBACK_LOG="$OUTDIR/fallback.log"
: > "$FALLBACK_CONTROL"
: > "$FALLBACK_LOG"
CONTROL="$FALLBACK_CONTROL"
LOG="$FALLBACK_LOG"
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_RENDER=coregraphics \
        NAXUI_MACOS_CONTROL_FILE="$CONTROL" "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!
wait_log "RENDER backend=coregraphics fallback=1 reason=forced-by-env" 20
wait_log "macOS window id=" 20
FALLBACK_WINDOW_ID="$(sed -n 's/.*macOS window id=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
if [[ -z "$FALLBACK_WINDOW_ID" ]]; then
    fail "fallback backend did not report a window id"
fi
WINDOW_ID="$FALLBACK_WINDOW_ID"
if ! "$WCTL" activate "$APP_PID" >/dev/null; then
    fail "could not activate the fallback application"
fi
if ! "$WCTL" find "$APP_PID" "$TITLE" >/dev/null; then
    fail "CGWindowList did not find the fallback window"
fi
control "state fallback"
wait_log "SMOKE state label=fallback"
FALLBACK_STATE="$(state_line fallback)"
FALLBACK_RENDER="$(state_field render "$FALLBACK_STATE")"
FALLBACK_REASON="$(state_field reason "$FALLBACK_STATE")"
FALLBACK_COLORS="$(state_field colors "$FALLBACK_STATE")"
if [[ "$FALLBACK_RENDER" != "coregraphics" ]]; then
    fail "forced fallback reported render=$FALLBACK_RENDER"
fi
if [[ "$FALLBACK_REASON" != "forced-by-env" ]]; then
    fail "forced fallback reason=$FALLBACK_REASON"
fi
if [[ "$FALLBACK_COLORS" -lt 20 ]]; then
    fail "fallback framebuffer is visually flat: colors=$FALLBACK_COLORS"
fi
FALLBACK_SHOT="$(shot fallback)"
echo "PASS CoreGraphics fallback render=coregraphics reason=forced-by-env shot=$FALLBACK_SHOT"

control "close"
wait_log "SMOKE action=close requested"
for ((i = 0; i < 50; i += 1)); do
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if kill -0 "$APP_PID" 2>/dev/null; then
    fail "fallback close did not terminate the event loop"
fi
set +e
wait "$APP_PID"
APP_STATUS=$?
set -e
APP_PID=""
if [[ "$APP_STATUS" -ne 0 ]]; then
    fail "fallback app exit status $APP_STATUS after close"
fi

echo "SUMMARY PASS"
echo "macos-smoke artifact-dir=$OUTDIR"
echo "macos-smoke screenshots: initial.png after-click.png after-ime-mark.png after-ime-commit.png after-keyboard.png resized.png fallback.png"
