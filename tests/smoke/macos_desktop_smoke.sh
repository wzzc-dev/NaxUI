#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_DESKTOP_SMOKE_BIN:-${NAXUI_SMOKE_BIN:-$ROOT/build-macos/desktop_smoke}}"
OUTDIR="${NAXUI_DESKTOP_SMOKE_OUTDIR:-$ROOT/build-macos/desktop-smoke}"
CONTROL_FILE="$OUTDIR/controls.txt"
LOG="$OUTDIR/app.log"
WCTL="$OUTDIR/macos_window_ctl"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
PID=""
WINDOW_ID=""

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS desktop smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: desktop smoke binary not found at $BIN" >&2
    echo "       run NAXUI_MACOS_SMOKE_OUTPUT=$ROOT/build-macos/desktop_smoke" >&2
    echo "           ./scripts/build-native-macos.sh examples/desktop/desktop.n $ROOT/build-macos/desktop" >&2
    exit 2
fi
for tool in screencapture sips xcrun python3 file stat; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS desktop smoke" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR"
: > "$CONTROL_FILE"
: > "$LOG"

cleanup() {
    if [[ -n "$PID" ]] && kill -0 "$PID" 2>/dev/null; then
        kill "$PID" 2>/dev/null || true
        wait "$PID" 2>/dev/null || true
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
    printf '%s\n' "$*" >> "$CONTROL_FILE"
}

wait_log() {
    local pattern="$1"
    local timeout="${2:-20}"
    local limit=$((timeout * 10))
    for ((i = 0; i < limit; i += 1)); do
        if grep -Fq "$pattern" "$LOG"; then
            return 0
        fi
        if [[ -n "$PID" ]] && ! kill -0 "$PID" 2>/dev/null; then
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
    sed -n "s/.*$1=\\([^ ]*\\).*/\\1/p" <<<"$2" | tail -n 1
}

check_png() {
    local name="$1"
    local png="$2"
    local bytes width height colors hash
    local bmp="$OUTDIR/$name.bmp"
    local stats_file="$OUTDIR/$name.stats.txt"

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

shot_window() {
    local name="$1"
    local png="$OUTDIR/$name.png"
    [[ -n "$WINDOW_ID" ]] || fail "window id is not available for screenshot $name"
    screencapture -x -o -l "$WINDOW_ID" "$png"
    check_png "$name" "$png"
}

shot_screen() {
    local name="$1"
    local png="$OUTDIR/$name.png"
    screencapture -x -o "$png"
    check_png "$name" "$png"
}

echo "== compile Cocoa window probe =="
xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
    "$ROOT/tests/smoke/macos_window_ctl.m" \
    -framework Cocoa -framework CoreGraphics -o "$WCTL"

echo "== launch real Cocoa desktop services window =="
(
    cd "$OUTDIR"
    exec env \
        NAXUI_MACOS_CONTROL_FILE="$CONTROL_FILE" \
        NAXUI_MACOS_AUTO_DIALOGS=1 \
        NAXUI_MACOS_TEST_DELAY_MS=2000 \
        "$BIN" >"$LOG" 2>&1
) &
PID=$!

wait_log "macOS window id=" 20
WINDOW_ID="$(sed -n 's/.*macOS window id=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
if [[ -z "$WINDOW_ID" ]]; then
    fail "backend did not report a window id"
fi
if [[ "${NAXUI_DESKTOP_SMOKE_ALLOW_COREGRAPHICS:-0}" == "1" ]]; then
    wait_log "RENDER backend=" 20
else
    wait_log "RENDER backend=metal first-frame=1" 20
fi
RENDER_LINE="$(grep '^RENDER backend=' "$LOG" | tail -n 1)"
if [[ "$RENDER_LINE" == *"backend=metal first-frame=1"* ]]; then
    RENDER_EXPECTED="metal"
elif [[ "${NAXUI_DESKTOP_SMOKE_ALLOW_COREGRAPHICS:-0}" == "1" ]]; then
    RENDER_EXPECTED="coregraphics"
else
    fail "Metal did not present a drawable first frame: $RENDER_LINE"
fi
echo "PASS render $RENDER_LINE"

if ! "$WCTL" activate "$PID" >/dev/null; then
    fail "could not activate the desktop services application"
fi
WINDOW_LINE="$("$WCTL" find "$PID" "NaxUI Desktop Services")"
WINDOW_FOUND="$(state_field window "$WINDOW_LINE")"
WINDOW_ONSCREEN="$(state_field onscreen "$WINDOW_LINE")"
if [[ "$WINDOW_FOUND" != "$WINDOW_ID" || "$WINDOW_ONSCREEN" != "1" ]]; then
    fail "CGWindowList did not find the on-screen desktop window: $WINDOW_LINE"
fi
echo "PASS window id=$WINDOW_ID onscreen=1 $WINDOW_LINE"

control "state initial"
wait_log "SMOKE state label=initial"
INITIAL_STATE="$(state_line initial)"
INITIAL_HASH="$(state_field framehash "$INITIAL_STATE")"
INITIAL_RENDER="$(state_field render "$INITIAL_STATE")"
if [[ "$INITIAL_RENDER" != "$RENDER_EXPECTED" ]]; then
    fail "initial present backend '$INITIAL_RENDER', expected '$RENDER_EXPECTED'"
fi
echo "PASS initial state $INITIAL_STATE"
INITIAL_SHOT="$(shot_window initial)"
echo "PASS initial screenshot $INITIAL_SHOT"

control "desktop-state"
wait_log "SMOKE desktop menu-supported="
DESKTOP_LINE="$(grep -F 'SMOKE desktop menu-supported=' "$LOG" | tail -n 1)"
MENU_SUPPORTED="$(state_field menu-supported "$DESKTOP_LINE")"
MENU_BAR_ITEMS="$(state_field menu-bar-items "$DESKTOP_LINE")"
CONTEXT_ITEMS="$(state_field context-items "$DESKTOP_LINE")"
DIALOG_SUPPORTED="$(state_field dialog-supported "$DESKTOP_LINE")"
NOTIFICATION_SUPPORTED="$(state_field notification-supported "$DESKTOP_LINE")"
HOTKEY_SUPPORTED="$(state_field hotkey-supported "$DESKTOP_LINE")"
HOTKEY_COUNT="$(state_field hotkey-count "$DESKTOP_LINE")"
if [[ "$MENU_SUPPORTED" != "1" ]]; then
    fail "native menu service is not supported: $DESKTOP_LINE"
fi
if [[ "${MENU_BAR_ITEMS:-0}" -lt 4 ]]; then
    fail "menu bar has fewer than app/Edit/custom/custom items: $DESKTOP_LINE"
fi
if [[ "${CONTEXT_ITEMS:-0}" -lt 4 ]]; then
    fail "context menu has too few items: $DESKTOP_LINE"
fi
if [[ "$DIALOG_SUPPORTED" != "1" || "$HOTKEY_SUPPORTED" != "1" ]]; then
    fail "macOS dialog/hotkey services are not supported: $DESKTOP_LINE"
fi
if [[ "$NOTIFICATION_SUPPORTED" != "0" ]]; then
    fail "raw desktop_smoke unexpectedly claims notification support: $DESKTOP_LINE"
fi
if [[ "$HOTKEY_COUNT" != "1" ]]; then
    fail "initial hotkey registration count is not 1: $DESKTOP_LINE"
fi
if ! printf '%s\n' "$DESKTOP_LINE" | grep -Fq '.app'; then
    fail "notification blocker does not mention the .app identity requirement: $DESKTOP_LINE"
fi
if ! printf '%s\n' "$DESKTOP_LINE" | grep -Fq 'CFBundleIdentifier'; then
    fail "notification blocker does not mention CFBundleIdentifier: $DESKTOP_LINE"
fi
echo "PASS desktop-state $DESKTOP_LINE"

control "notification-show"
wait_log "SMOKE action=notification-show"
NOTIFICATION_LINE="$(grep -F 'SMOKE action=notification-show' "$LOG" | tail -n 1)"
NOTIFICATION_RESULT="$(state_field result "$NOTIFICATION_LINE")"
if [[ "$NOTIFICATION_RESULT" != "0" ]]; then
    fail "raw executable notification was not fail-closed: $NOTIFICATION_LINE"
fi
if ! printf '%s\n' "$NOTIFICATION_LINE" | grep -Fq 'CFBundleIdentifier'; then
    fail "notification-show blocker is missing CFBundleIdentifier: $NOTIFICATION_LINE"
fi
echo "PASS notification fail-closed $NOTIFICATION_LINE"

control "menu-id demo.about"
wait_log "SMOKE action=menu-id id=demo.about found=1 invoked=1"
wait_log "SMOKE action=desktop-menu token="
control "a11y after-menu-about"
wait_log "SMOKE a11y label=after-menu-about"
if ! grep -Fq '"label":"Last event: Menu: About this demo"' "$LOG"; then
    fail "nested submenu callback did not update the Nax view"
fi
control "state after-menu-about"
wait_log "SMOKE state label=after-menu-about"
MENU_HASH="$(state_field framehash "$(state_line after-menu-about)")"
if [[ "$MENU_HASH" == "$INITIAL_HASH" ]]; then
    fail "menu callback did not repaint the framebuffer"
fi
echo "PASS nested menu callback framebuffer=$MENU_HASH"

control "menu-id demo.auto"
wait_log "SMOKE action=menu-id id=demo.auto found=1 invoked=1"
wait_log "SMOKE action=desktop-menu token="
control "a11y after-menu-auto"
wait_log "SMOKE a11y label=after-menu-auto"
if ! grep -Fq '"label":"Last event: Menu: Auto Save"' "$LOG"; then
    fail "checkbox menu callback did not update the Nax view"
fi
control "state after-menu-auto"
wait_log "SMOKE state label=after-menu-auto"
CHECKBOX_HASH="$(state_field framehash "$(state_line after-menu-auto)")"
if [[ "$CHECKBOX_HASH" == "$MENU_HASH" ]]; then
    fail "checkbox menu callback did not repaint the framebuffer"
fi
echo "PASS checkbox menu callback framebuffer=$CHECKBOX_HASH"

control "context-show 200 220"
wait_log "SMOKE control=context-show 200 220"
sleep 0.25
CONTEXT_SHOT="$(shot_screen context-live)"
echo "PASS context popup screenshot $CONTEXT_SHOT"
wait_log "SMOKE action=context-cancel"
wait_log "SMOKE action=context-show x=200 y=220 shown=1"
echo "PASS explicit context popup shown=1"

control "menu-id context.refresh"
wait_log "SMOKE action=menu-id id=context.refresh found=1 invoked=1"
wait_log "SMOKE action=desktop-menu token="
control "a11y after-context"
wait_log "SMOKE a11y label=after-context"
if ! grep -Fq '"label":"Last event: Context: Refresh"' "$LOG"; then
    fail "context menu callback did not update the Nax view"
fi
control "state after-context"
wait_log "SMOKE state label=after-context"
CONTEXT_HASH="$(state_field framehash "$(state_line after-context)")"
if [[ "$CONTEXT_HASH" == "$CHECKBOX_HASH" ]]; then
    fail "context callback did not repaint the framebuffer"
fi
echo "PASS context callback framebuffer=$CONTEXT_HASH"

control "dialog-open"
wait_log "SMOKE action=dialog-open result=0 path="
echo "PASS NSOpenPanel invoked and cancelled deterministically"
control "dialog-save"
wait_log "SMOKE action=dialog-save result=0 path="
echo "PASS NSSavePanel invoked and cancelled deterministically"
control "dialog-message 1 1"
wait_log "SMOKE action=dialog-message kind=1 result=1"
echo "PASS NSAlert invoked with deterministic second-button result=1"

control "hotkey-count"
wait_log "SMOKE hotkey-count=1"
control "hotkey-fire"
wait_log "SMOKE action=hotkey-fire token="
HOTKEY_LINE="$(grep -F 'SMOKE action=hotkey-fire token=' "$LOG" | tail -n 1)"
if ! printf '%s\n' "$HOTKEY_LINE" | grep -Fq 'delivery=in-process-dispatch'; then
    fail "hotkey callback was not dispatched: $HOTKEY_LINE"
fi
control "a11y after-hotkey"
wait_log "SMOKE a11y label=after-hotkey"
if ! grep -Fq '"label":"Last event: Global shortcut fired 1 time(s)"' "$LOG"; then
    fail "hotkey callback did not update the Nax view"
fi
control "state after-hotkey"
wait_log "SMOKE state label=after-hotkey"
HOTKEY_HASH="$(state_field framehash "$(state_line after-hotkey)")"
if [[ "$HOTKEY_HASH" == "$CONTEXT_HASH" ]]; then
    fail "hotkey callback did not repaint the framebuffer"
fi
echo "PASS hotkey callback framebuffer=$HOTKEY_HASH"

control "hotkey-unregister"
wait_log "SMOKE action=hotkey-unregister token="
UNREGISTER_LINE="$(grep -F 'SMOKE action=hotkey-unregister token=' "$LOG" | tail -n 1)"
if ! printf '%s\n' "$UNREGISTER_LINE" | grep -Fq 'removed=1 count=0'; then
    fail "hotkey unregister did not remove the registration: $UNREGISTER_LINE"
fi
control "hotkey-fire"
wait_log "SMOKE action=hotkey-fire token=0 delivery=no-registration"
echo "PASS hotkey unregister lifetime token removed and fire no longer dispatches"

control "close"
wait_log "SMOKE action=close requested"
for ((i = 0; i < 60; i += 1)); do
    if ! kill -0 "$PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if kill -0 "$PID" 2>/dev/null; then
    fail "close did not terminate the event loop"
fi
set +e
wait "$PID"
APP_STATUS=$?
set -e
PID=""
if [[ "$APP_STATUS" -ne 0 ]]; then
    fail "desktop app exit status $APP_STATUS after close"
fi
if "$WCTL" info "$WINDOW_ID" >/dev/null 2>&1; then
    fail "CGWindowList still reports the desktop window after close"
fi
echo "PASS close event-loop exit=0 window-removed"

{
    echo "macOS desktop smoke PASS"
    echo "artifact-dir=$OUTDIR"
    echo "render=$RENDER_LINE"
    echo "desktop-state=$DESKTOP_LINE"
    echo "screenshots=initial.png context-live.png"
    echo "limitation=synthetic right-click/menu-selection is not part of the automated assertion."
    echo "manual right-click runbook:"
    echo "  1. Run $ROOT/build-macos/desktop in the current Aqua session."
    echo "  2. Right-click inside the NaxUI window and choose Refresh; the status text must become Context: Refresh."
    echo "  3. Use the menu bar Demo > More > About this demo; the status text must become Menu: About this demo."
    echo "  4. Focus the window and press Cmd+Shift+K; the status text must become Global shortcut fired 1 time(s)."
} > "$OUTDIR/summary.txt"

echo "SUMMARY PASS"
echo "macos-desktop-smoke artifact-dir=$OUTDIR"
echo "macos-desktop-smoke screenshots: initial.png context-live.png"
echo "MANUAL right-click/global-hotkey runbook: $OUTDIR/summary.txt"
