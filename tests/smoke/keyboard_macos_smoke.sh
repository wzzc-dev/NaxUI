#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_KEYBOARD_SMOKE_BIN:-$ROOT/build-macos/keyboard_probe_smoke}"
OUTDIR="${NAXUI_KEYBOARD_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/keyboard}"
TITLE="${NAXUI_KEYBOARD_SMOKE_TITLE:-NaxUI Keyboard Probe}"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS keyboard smoke must run on macOS" >&2
    exit 2
fi
if [[ "$(launchctl managername 2>/dev/null || true)" != "Aqua" ]]; then
    echo "error: keyboard smoke requires a logged-in Aqua session" >&2
    exit 2
fi
if ! pgrep -x WindowServer >/dev/null 2>&1; then
    echo "error: WindowServer is not running" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: smoke binary not found at $BIN" >&2
    echo "       build examples/keyboard_probe with NAXUI_MACOS_SMOKE_OUTPUT=$BIN first" >&2
    exit 2
fi
for tool in screencapture sips xcrun python3 stat file launchctl pgrep; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS keyboard smoke" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR"
CONTROL="$OUTDIR/controls.txt"
LOG="$OUTDIR/app.log"
KEYLOG="$OUTDIR/keyinject.log"
WCTL="$OUTDIR/macos_window_ctl"
KEYINJECT="$OUTDIR/macos_key_inject"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
: >"$CONTROL"
: >"$LOG"
: >"$KEYLOG"
APP_PID=""

cleanup() {
    if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

fail() {
    echo "FAIL $*" >&2
    echo "---- app.log ----" >&2
    cat "$LOG" >&2 || true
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

last_keyboard_line() {
    grep '^keyboard-probe ' "$LOG" | tail -n 1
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
        fail "keyboard probe is not frontmost: ${line} (expected pid $APP_PID)"
    fi
}

shot() {
    assert_frontmost
    local name="$1"
    local png="$OUTDIR/$name.png"
    local bmp="$OUTDIR/$name.bmp"
    local stats_file="$OUTDIR/$name.stats.txt"
    local bytes width height colors hash
    screencapture -x -o -l "$COCOA_WINDOW" "$png"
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
    printf 'bytes=%s width=%s height=%s colors=%s hash=%s\n' \
        "$bytes" "$width" "$height" "$colors" "$hash"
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

echo "== launch real Cocoa keyboard probe =="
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
if [[ -z "$WINDOW_ID" || -z "$COCOA_WINDOW" ]]; then
    fail "backend did not report window-id/cocoa-window: $WINDOW_LINE"
fi
if ! "$WCTL" activate "$APP_PID" >"$OUTDIR/activate.txt"; then
    fail "could not activate the keyboard probe"
fi
assert_frontmost
sleep 0.5
CG_LINE="$("$WCTL" find "$APP_PID" "$TITLE")"
CG_WINDOW="$(field window "$CG_LINE")"
CG_ONSCREEN="$(field onscreen "$CG_LINE")"
if [[ "$CG_WINDOW" != "$COCOA_WINDOW" || "$CG_ONSCREEN" != "1" ]]; then
    fail "CGWindowList does not report the on-screen Cocoa window: $CG_LINE"
fi
echo "PASS window id=$WINDOW_ID cocoa=$COCOA_WINDOW onscreen=1 $CG_LINE"
INITIAL_SHOT="$(shot initial)"
echo "PASS initial screenshot $INITIAL_SHOT"

key_inject key 48
sleep 0.5
MARK="$(log_mark)"
key_inject key 124
wait_log_after "$MARK" \
    "keyboard-probe down=1 ups=0 clicks=0 last=1002 direction=down shift=0 ctrl=0 alt=0 meta=0 repeat=0" 12
DOWN_MARK="$(grep -nF 'keyboard-probe down=1 ups=0 clicks=0 last=1002 direction=down shift=0 ctrl=0 alt=0 meta=0 repeat=0' "$LOG" | tail -n 1 | cut -d: -f1)"
wait_log_after "$DOWN_MARK" \
    "keyboard-probe down=1 ups=1 clicks=0 last=1002 direction=up shift=0 ctrl=0 alt=0 meta=0 repeat=0" 12
if grep -Fq 'clicks=1' "$LOG"; then
    fail "Right key produced a button click"
fi
AFTER_RIGHT_SHOT="$(shot after-right)"
echo "PASS Right down/up last=1002 clicks=0 $AFTER_RIGHT_SHOT"

MARK="$(log_mark)"
key_inject key 124 repeat=1
wait_log_after "$MARK" \
    "keyboard-probe down=" 12
wait_log_after "$MARK" \
    "direction=down shift=0 ctrl=0 alt=0 meta=0 repeat=1" 12
wait_log_after "$MARK" \
    "direction=up shift=0 ctrl=0 alt=0 meta=0 repeat=0" 12
LAST_REPEAT_LINE="$(last_keyboard_line)"
if [[ "$LAST_REPEAT_LINE" != *"last=1002 direction=up"* ||
      "$LAST_REPEAT_LINE" != *"clicks=0"* ]]; then
    fail "repeat sequence did not finish with an up line: $LAST_REPEAT_LINE"
fi
AFTER_REPEAT_SHOT="$(shot after-repeat)"
echo "PASS autorepeat produced repeat=1 and final up $AFTER_REPEAT_SHOT"

MARK="$(log_mark)"
key_inject key 0 flags=meta
wait_log_after "$MARK" \
    "last=1010 direction=down shift=0 ctrl=0 alt=0 meta=1 repeat=0" 12
COMMAND_DOWN_MARK="$(grep -nF 'last=1010 direction=down shift=0 ctrl=0 alt=0 meta=1 repeat=0' "$LOG" | tail -n 1 | cut -d: -f1)"
wait_log_after "$COMMAND_DOWN_MARK" \
    "last=1010 direction=up shift=0 ctrl=0 alt=0 meta=1 repeat=0" 12
if grep -Fq 'clicks=1' "$LOG"; then
    fail "Command+A produced a button click"
fi
AFTER_COMMAND_SHOT="$(shot after-command)"
echo "PASS Command+A down/up meta=1 last=1010 clicks=0 $AFTER_COMMAND_SHOT"

MARK="$(log_mark)"
key_inject key 0 flags=meta repeat=1
wait_log_after "$MARK" \
    "last=1010 direction=down shift=0 ctrl=0 alt=0 meta=1 repeat=1" 12
wait_log_after "$MARK" \
    "last=1010 direction=up shift=0 ctrl=0 alt=0 meta=1 repeat=0" 12
LAST_COMMAND_REPEAT_LINE="$(last_keyboard_line)"
if [[ "$LAST_COMMAND_REPEAT_LINE" != *"last=1010 direction=up"* ||
      "$LAST_COMMAND_REPEAT_LINE" != *"meta=1 repeat=0"* ||
      "$LAST_COMMAND_REPEAT_LINE" != *"clicks=0"* ]]; then
    fail "Command+A repeat did not finish with meta=1 repeat=0 up: $LAST_COMMAND_REPEAT_LINE"
fi
AFTER_COMMAND_REPEAT_SHOT="$(shot after-command-repeat)"
echo "PASS Command+A repeat down/up meta=1 repeat=0 clicks=0 $AFTER_COMMAND_REPEAT_SHOT"

control close
wait_log "SMOKE action=close requested" 15
for ((i = 0; i < 100; i += 1)); do
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if kill -0 "$APP_PID" 2>/dev/null; then
    fail "closing the keyboard probe did not exit the event loop"
fi
set +e
wait "$APP_PID"
APP_STATUS=$?
set -e
APP_PID=""
if [[ "$APP_STATUS" -ne 0 ]]; then
    fail "keyboard probe exit status $APP_STATUS, expected 0"
fi

echo "SUMMARY PASS"
echo "keyboard-macos-smoke artifacts=$OUTDIR"
echo "keyboard-macos-smoke screenshots: initial.png after-right.png after-repeat.png after-command.png after-command-repeat.png"
