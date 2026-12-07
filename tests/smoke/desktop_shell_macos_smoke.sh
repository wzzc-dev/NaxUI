#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="${NAXUI_DESKTOP_SHELL_APP:-$ROOT/dist/NaxUIDesktopShellSmoke.app}"
RAW_BIN="${NAXUI_DESKTOP_SHELL_RAW_BIN:-$ROOT/build-macos/desktop_shell_smoke}"
OUTDIR="${NAXUI_DESKTOP_SHELL_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/desktop_shell}"
CONTROL="$OUTDIR/control.txt"
LOG="$OUTDIR/out.log"
ERR="$OUTDIR/err.log"
RAW_CONTROL="$OUTDIR/raw-control.txt"
RAW_LOG="$OUTDIR/raw-out.log"
BUNDLE_ID="dev.naxui.desktop.smoke"
COLD_URL="naxui://cold/start?from=desktop-shell-smoke"
RUNNING_URL="naxui://running/second?from=desktop-shell-smoke"
HIDDEN_URL="naxui://running/while-hidden?from=desktop-shell-smoke"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
APP_PID=""
RAW_PID=""
RECENT_FILE=""

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS desktop-shell smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -d "$APP" || ! -x "$APP/Contents/MacOS/naxui-native" ]]; then
    echo "error: packaged app not found at $APP" >&2
    echo "       run ./scripts/package-macos-app.sh with NAXUI_MACOS_APP_NAME=NaxUIDesktopShellSmoke" >&2
    echo "       and NAXUI_MACOS_BUNDLE_ID=$BUNDLE_ID first" >&2
    exit 2
fi
if [[ ! -x "$RAW_BIN" ]]; then
    echo "error: raw smoke binary not found at $RAW_BIN" >&2
    echo "       build examples/desktop_shell with NAXUI_MACOS_SMOKE_OUTPUT=$RAW_BIN" >&2
    exit 2
fi
for tool in open plutil launchctl screencapture sips python3 file stat; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS desktop-shell smoke" >&2
        exit 2
    fi
done
if [[ ! -x "$LSREGISTER" ]]; then
    echo "error: lsregister not found at $LSREGISTER" >&2
    exit 2
fi
PYTHON="$(command -v python3)"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
WCTL="$OUTDIR/macos_window_ctl"

mkdir -p "$OUTDIR"
: >"$CONTROL"
: >"$LOG"
: >"$ERR"
: >"$RAW_CONTROL"
: >"$RAW_LOG"

cleanup() {
    if [[ -n "$RECENT_FILE" && -f "$RECENT_FILE" ]]; then
        unlink "$RECENT_FILE" 2>/dev/null || true
    fi
    if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        printf 'start-at-login-set 0\n' >>"$CONTROL" 2>/dev/null || true
        sleep 0.5
        printf 'tray-quit\n' >>"$CONTROL" 2>/dev/null || true
        for ((i = 0; i < 30; i += 1)); do
            kill -0 "$APP_PID" 2>/dev/null || break
            sleep 0.1
        done
        if kill -0 "$APP_PID" 2>/dev/null; then
            kill "$APP_PID" 2>/dev/null || true
        fi
    fi
    if [[ -n "$RAW_PID" ]] && kill -0 "$RAW_PID" 2>/dev/null; then
        kill "$RAW_PID" 2>/dev/null || true
        wait "$RAW_PID" 2>/dev/null || true
    fi
    if [[ -f "$LAUNCH_AGENT" ]]; then
        launchctl bootout "gui/$UID/$BUNDLE_ID" >/dev/null 2>&1 || true
        unlink "$LAUNCH_AGENT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

fail() {
    echo "FAIL $*" >&2
    echo "---- out.log ----" >&2
    cat "$LOG" >&2
    if [[ -s "$RAW_LOG" ]]; then
        echo "---- raw-out.log ----" >&2
        cat "$RAW_LOG" >&2
    fi
    exit 1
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

line_field() {
    field "$1" "$(grep -F "$2" "$3" | tail -n 1)"
}

control() {
    printf '%s\n' "$*" >>"$CONTROL"
}

raw_control() {
    printf '%s\n' "$*" >>"$RAW_CONTROL"
}

wait_log() {
    local pattern="$1"
    local timeout="${2:-20}"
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

wait_log_since() {
    local mark="$1"
    local pattern="$2"
    local timeout="${3:-20}"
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

wait_raw_log() {
    local pattern="$1"
    local timeout="${2:-20}"
    local limit=$((timeout * 10))
    local i
    for ((i = 0; i < limit; i += 1)); do
        if grep -Fq "$pattern" "$RAW_LOG"; then
            return 0
        fi
        if [[ -n "$RAW_PID" ]] && ! kill -0 "$RAW_PID" 2>/dev/null; then
            fail "raw binary exited while waiting for: $pattern"
        fi
        sleep 0.1
    done
    fail "timed out waiting for raw log: $pattern"
}

wait_pid_gone() {
    local pid="$1"
    local timeout="${2:-10}"
    local limit=$((timeout * 10))
    local i
    for ((i = 0; i < limit; i += 1)); do
        if ! kill -0 "$pid" 2>/dev/null; then
            return 0
        fi
        sleep 0.1
    done
    fail "process $pid did not exit within ${timeout}s"
}

desktop_shell_state() {
    local label="$1"
    local mark
    mark="$(log_mark)"
    control "desktop-shell-state"
    wait_log_since "$mark" "SMOKE desktop-shell tray-supported="
    local line
    line="$(grep '^SMOKE desktop-shell tray-supported=' "$LOG" | tail -n 1)"
    [[ -n "$line" ]] || fail "missing desktop-shell state for $label"
    printf '%s\n' "$line"
}

window_visible() {
    local id="$1"
    local mark
    mark="$(log_mark)"
    control "window-visible $id"
    wait_log_since "$mark" "SMOKE window-visible id=$id "
    local line
    line="$(grep '^SMOKE window-visible ' "$LOG" | tail -n 1)"
    [[ -n "$line" ]] || fail "missing window-visible state for id $id"
    printf '%s\n' "$line"
}

assert_eq() {
    local actual="$1"
    local expected="$2"
    local what="$3"
    if [[ "$actual" != "$expected" ]]; then
        fail "$what is '$actual', expected '$expected'"
    fi
}

assert_nonempty() {
    local value="$1"
    local what="$2"
    if [[ -z "$value" ]]; then
        fail "$what is empty"
    fi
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
    "$PYTHON" "$STATS" "$bmp" >"$stats_file"
    colors="$(awk -F= '/^colors=/{print $2}' "$stats_file")"
    hash="$(awk -F= '/^sha256=/{print $2}' "$stats_file")"
    if [[ -z "$colors" || "$colors" -lt 20 ]]; then
        fail "$name screenshot is visually flat: colors=${colors:-unknown}"
    fi
    printf 'bytes=%s width=%s height=%s colors=%s hash=%s\n' \
        "$bytes" "$width" "$height" "$colors" "$hash"
}

wait_window_onscreen() {
    local pid="$1"
    local needle="$2"
    local timeout="${3:-5}"
    local limit=$((timeout * 10))
    local i
    for ((i = 0; i < limit; i += 1)); do
        if "$WCTL" find "$pid" "$needle" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.1
    done
    fail "NaxUI window did not become on-screen for pid $pid"
}

wait_window_hidden() {
    local pid="$1"
    local needle="$2"
    local timeout="${3:-5}"
    local limit=$((timeout * 10))
    local i
    for ((i = 0; i < limit; i += 1)); do
        if ! "$WCTL" find "$pid" "$needle" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.1
    done
    fail "NaxUI window remained on-screen for pid $pid"
}

echo "== compile Cocoa window probe =="
xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
    "$ROOT/tests/smoke/macos_window_ctl.m" \
    -framework Cocoa -framework CoreGraphics -o "$WCTL"

echo "== clean stale smoke state =="
pkill -f "$APP/Contents/MacOS/naxui-native" >/dev/null 2>&1 || true
sleep 0.5
if [[ -f "$LAUNCH_AGENT" ]]; then
    launchctl bootout "gui/$UID/$BUNDLE_ID" >/dev/null 2>&1 || true
    unlink "$LAUNCH_AGENT"
fi

echo "== register packaged app and verify URL scheme =="
"$LSREGISTER" -f "$APP"
INFO="$APP/Contents/Info.plist"
plutil -lint "$INFO" >/dev/null
PLIST_URLS="$(plutil -extract CFBundleURLTypes json -o - "$INFO")"
if [[ "$PLIST_URLS" != *'"naxui"'* ]]; then
    fail "Info.plist CFBundleURLTypes does not contain the naxui scheme: $PLIST_URLS"
fi
PLIST_ID="$(plutil -extract CFBundleIdentifier raw -o - "$INFO")"
assert_eq "$PLIST_ID" "$BUNDLE_ID" "Info.plist CFBundleIdentifier"
echo "PASS plist bundle=$PLIST_ID url-types=$PLIST_URLS"

echo "== launch packaged app with a cold-start naxui: URL =="
open --env "NAXUI_MACOS_CONTROL_FILE=$CONTROL" \
    --env "NAXUI_MACOS_TEST_DELAY_MS=4500" \
    --stdout "$LOG" --stderr "$ERR" \
    -a "$APP" "$COLD_URL"
wait_log "macOS deep-link received pid=" 25
COLD_LINE="$(grep -F 'macOS deep-link received pid=' "$LOG" | tail -n 1)"
APP_PID="$(field pid "$COLD_LINE")"
assert_nonempty "$APP_PID" "cold-start PID"
assert_eq "$(field running "$COLD_LINE")" "0" "cold-start running flag"
assert_eq "$(field target "$COLD_LINE")" "-1" "cold-start target window"
if [[ "$COLD_LINE" != *"$COLD_URL"* ]]; then
    fail "cold-start URL was not received intact: $COLD_LINE"
fi
wait_log "macOS window id=0 " 25
wait_log "RENDER backend=metal first-frame=1" 25
wait_log "deep-link first-view url=$COLD_URL" 25
if ! "$WCTL" activate "$APP_PID" >/dev/null; then
    fail "could not activate the desktop-shell application"
fi
COLD_WINDOW="$("$WCTL" find "$APP_PID" "NaxUI Desktop Shell")"
if [[ "$COLD_WINDOW" != *"onscreen=1"* ]]; then
    fail "cold-start NaxUI window is not on screen: $COLD_WINDOW"
fi
control "a11y after-cold-link"
wait_log "SMOKE a11y label=after-cold-link"
if ! grep -Fq "Status: Cold-start deep link: $COLD_URL" "$LOG"; then
    fail "cold-start URL was not routed into the first Nax view"
fi
control "deep-link-state"
wait_log "SMOKE deep-link supported=1 queued=0 blocker="
echo "PASS cold-start pid=$APP_PID url=$COLD_URL first-view=1 view-routed=1"

echo "== deliver a second URL to the running process =="
open -a "$APP" "$RUNNING_URL"
wait_log "macOS deep-link received pid=$APP_PID url=$RUNNING_URL" 20
RUNNING_LINE="$(grep -F "macOS deep-link received pid=$APP_PID url=$RUNNING_URL" "$LOG" |
    tail -n 1)"
assert_eq "$(field running "$RUNNING_LINE")" "1" "running URL running flag"
assert_eq "$(field target "$RUNNING_LINE")" "0" "running URL target window"
wait_log "deep-link running url=$RUNNING_URL" 20
control "a11y after-running-link"
wait_log "SMOKE a11y label=after-running-link"
if ! grep -Fq "Status: Deep link: $RUNNING_URL" "$LOG"; then
    fail "running URL was not routed into the existing Nax view"
fi
RUNNING_PID="$(field pid "$RUNNING_LINE")"
assert_eq "$RUNNING_PID" "$APP_PID" "running URL process PID"
echo "PASS running pid=$RUNNING_PID url=$RUNNING_URL same-process=1 view-routed=1"

echo "== exercise the real recent-documents store =="
RECENT_MARK="$(log_mark)"
control "recent-clear"
wait_log_since "$RECENT_MARK" "SMOKE action=recent-clear result=1"
MISSING="$OUTDIR/missing-recent-document.txt"
unlink "$MISSING" 2>/dev/null || true
control "recent-note $MISSING"
wait_log "SMOKE action=recent-note path=$MISSING result=0"
RECENT_MARK="$(log_mark)"
control "recent-list"
wait_log_since "$RECENT_MARK" "SMOKE recent-list count="
MISSING_LIST="$(grep '^SMOKE recent-list ' "$LOG" | tail -n 1)"
assert_eq "$(field count "$MISSING_LIST")" "0" "recent list after missing file"
RECENT_FILE="$(mktemp "$OUTDIR/recent_documents.XXXXXX")"
RECENT_FILE="$(realpath "$RECENT_FILE")"
printf 'NaxUI desktop-shell recent-document smoke payload\n' >"$RECENT_FILE"
control "recent-note $RECENT_FILE"
wait_log "SMOKE action=recent-note path=$RECENT_FILE result=1"
RECENT_MARK="$(log_mark)"
control "recent-list"
wait_log_since "$RECENT_MARK" "SMOKE recent-list count="
RECENT_ITEM="$(grep -F "SMOKE recent-item index=0 path=$RECENT_FILE" "$LOG" | tail -n 1)"
assert_nonempty "$RECENT_ITEM" "recent document round-trip"
RECENT_LIST="$(grep '^SMOKE recent-list ' "$LOG" | tail -n 1)"
assert_eq "$(field count "$RECENT_LIST")" "1" "recent list count after note"
assert_eq "$(field supported "$RECENT_LIST")" "1" "recent list support"
RECENT_MARK="$(log_mark)"
control "recent-clear"
wait_log_since "$RECENT_MARK" "SMOKE action=recent-clear result=1" 10
RECENT_MARK="$(log_mark)"
control "recent-list"
wait_log_since "$RECENT_MARK" "SMOKE recent-list count="
RECENT_CLEARED="$(grep '^SMOKE recent-list ' "$LOG" | tail -n 1)"
assert_eq "$(field count "$RECENT_CLEARED")" "0" "recent list count after clear"
echo "PASS recent-documents path=$RECENT_FILE note=1 round-trip=1 clear=0 count=0"

echo "== exercise the real start-at-login toggle and cleanup =="
control "start-at-login-set 0"
wait_log "SMOKE action=start-at-login-set requested=0" 15
DISABLE_LINE="$(grep -F 'SMOKE action=start-at-login-set requested=0' "$LOG" | tail -n 1)"
assert_eq "$(field result "$DISABLE_LINE")" "1" "initial start-at-login disable"
assert_eq "$(field after "$DISABLE_LINE")" "0" "initial start-at-login state"
control "start-at-login-set 1"
wait_log "SMOKE action=start-at-login-set requested=1 result=1" 20
ENABLE_LINE="$(grep -F 'SMOKE action=start-at-login-set requested=1' "$LOG" | tail -n 1)"
assert_eq "$(field after "$ENABLE_LINE")" "1" "start-at-login enable state"
ENABLED_STATE="$(desktop_shell_state enabled)"
assert_eq "$(field start-at-login-enabled "$ENABLED_STATE")" "1" \
    "reported start-at-login enabled state"
SM_STATUS="$(field sm-status "$ENABLED_STATE")"
AGENT_LOADED="$(field launch-agent-loaded "$ENABLED_STATE")"
if [[ "$SM_STATUS" != "1" && "$AGENT_LOADED" != "1" ]]; then
    fail "start-at-login did not register a real login item: $ENABLED_STATE"
fi
if [[ "$SM_STATUS" == "1" ]]; then
    LOGIN_METHOD="SMAppService.mainAppService"
elif [[ "$AGENT_LOADED" == "1" ]]; then
    LOGIN_METHOD="per-user LaunchAgent"
    launchctl print "gui/$UID/$BUNDLE_ID" >/dev/null ||
        fail "LaunchAgent is not loaded in the GUI domain"
else
    fail "start-at-login state is ambiguous: $ENABLED_STATE"
fi
control "start-at-login-set 1"
wait_log "SMOKE action=start-at-login-set requested=1 result=1 before=1 after=1"
control "start-at-login-set 0"
wait_log "SMOKE action=start-at-login-set requested=0 result=1 before=1 after=0" 20
sleep 0.3
DISABLED_STATE="$(desktop_shell_state disabled)"
assert_eq "$(field start-at-login-enabled "$DISABLED_STATE")" "0" \
    "reported start-at-login disabled state"
assert_eq "$(field sm-status "$DISABLED_STATE")" "0" \
    "SMAppService status after disable"
assert_eq "$(field launch-agent-loaded "$DISABLED_STATE")" "0" \
    "LaunchAgent load state after disable"
if [[ -f "$LAUNCH_AGENT" ]]; then
    fail "stale LaunchAgent plist remains after disable: $LAUNCH_AGENT"
fi
if launchctl print "gui/$UID/$BUNDLE_ID" >/dev/null 2>&1; then
    fail "stale launchctl job remains after disable"
fi
control "start-at-login-set 0"
wait_log "SMOKE action=start-at-login-set requested=0 result=1 before=0 after=0"
echo "PASS start-at-login method=$LOGIN_METHOD enable=1 disable=0 idempotent=1 clean=1"

echo "== verify real NSStatusItem tray and menu actions =="
TRAY_STATE="$(desktop_shell_state tray)"
assert_eq "$(field tray-supported "$TRAY_STATE")" "1" "tray support"
assert_eq "$(field tray-active "$TRAY_STATE")" "1" "tray active"
assert_eq "$(field status-item "$TRAY_STATE")" "1" "NSStatusItem presence"
assert_eq "$(field tray-button-visible "$TRAY_STATE")" "1" "NSStatusItem visibility"
TRAY_ITEMS="$(field tray-menu-items "$TRAY_STATE")"
if [[ "${TRAY_ITEMS:-0}" -lt 7 ]]; then
    fail "tray menu has too few items: $TRAY_STATE"
fi
control "tray-open-menu"
wait_log "SMOKE action=tray-open-menu opening=1"
sleep 0.6
screencapture -x -o "$OUTDIR/tray-menu.png"
TRAY_SHOT="$(check_png tray-menu "$OUTDIR/tray-menu.png")"
wait_log "SMOKE action=tray-cancel"
control "tray-show 999"
wait_log "SMOKE action=tray-show id=999 result=0"
control "tray-hide 999"
wait_log "SMOKE action=tray-hide id=999 result=0"
control "tray-focus 999"
wait_log "SMOKE action=tray-focus id=999 result=0"
control "tray-hide 0"
wait_log "SMOKE action=tray-hide id=0 result=1"
HIDDEN_STATE="$(window_visible 0)"
assert_eq "$(field visible "$HIDDEN_STATE")" "0" "tray-hide window visibility"
if ! kill -0 "$APP_PID" 2>/dev/null; then
    fail "tray-hide terminated the application"
fi
wait_window_hidden "$APP_PID" "NaxUI Desktop Shell"
control "tray-show 0"
wait_log "SMOKE action=tray-show id=0 result=1"
SHOWN_STATE="$(window_visible 0)"
assert_eq "$(field visible "$SHOWN_STATE")" "1" "tray-show window visibility"
wait_window_onscreen "$APP_PID" "NaxUI Desktop Shell"
control "tray-focus 0"
wait_log "SMOKE action=tray-focus id=0 result=1"
control "menu-id tray.hide"
wait_log "SMOKE action=menu-id id=tray.hide found=1 invoked=1"
HIDDEN_MENU_STATE="$(window_visible 0)"
assert_eq "$(field visible "$HIDDEN_MENU_STATE")" "0" \
    "tray menu Hide action visibility"
control "menu-id tray.show"
wait_log "SMOKE action=menu-id id=tray.show found=1 invoked=1"
SHOWN_MENU_STATE="$(window_visible 0)"
assert_eq "$(field visible "$SHOWN_MENU_STATE")" "1" \
    "tray menu Show action visibility"
control "menu-id tray.status"
wait_log "SMOKE action=menu-id id=tray.status found=1 invoked=1"
wait_log "SMOKE action=desktop-menu token="
sleep 0.6
control "a11y after-tray-action"
wait_log "SMOKE a11y label=after-tray-action"
if ! grep -Fq "Status: Tray action fired 1 time(s)" "$LOG"; then
    fail "tray item selection did not return through the desktop event channel"
fi
control "close-window 0"
wait_log "macOS tray kept last window alive: id=0 hidden"
CLOSED_STATE="$(window_visible 0)"
assert_eq "$(field exists "$CLOSED_STATE")" "1" "window exists after tray close"
assert_eq "$(field visible "$CLOSED_STATE")" "0" "window hidden after tray close"
if ! kill -0 "$APP_PID" 2>/dev/null; then
    fail "closing the last window terminated the tray application"
fi
wait_window_hidden "$APP_PID" "NaxUI Desktop Shell"
echo "PASS tray status-item=1 menu-items=$TRAY_ITEMS screenshot=$TRAY_SHOT hide=1 show=1 close-keeps-alive=1 menu-callback=1"

echo "== route a URL while the NaxUI window is hidden =="
open -a "$APP" "$HIDDEN_URL"
wait_log "macOS deep-link received pid=$APP_PID url=$HIDDEN_URL" 20
HIDDEN_LINE="$(grep -F "macOS deep-link received pid=$APP_PID url=$HIDDEN_URL" "$LOG" |
    tail -n 1)"
assert_eq "$(field running "$HIDDEN_LINE")" "1" "hidden URL running flag"
assert_eq "$(field target "$HIDDEN_LINE")" "0" "hidden URL target window"
wait_log "deep-link running url=$HIDDEN_URL"
REOPENED_STATE="$(window_visible 0)"
assert_eq "$(field visible "$REOPENED_STATE")" "1" \
    "deep link reopened the hidden window"
wait_window_onscreen "$APP_PID" "NaxUI Desktop Shell"
control "a11y after-hidden-link"
wait_log "SMOKE a11y label=after-hidden-link"
if ! grep -Fq "Status: Deep link: $HIDDEN_URL" "$LOG"; then
    fail "hidden-window URL was not routed into the existing Nax view"
fi
echo "PASS hidden-deep-link pid=$APP_PID url=$HIDDEN_URL reopened=1 view-routed=1"

echo "== quit explicitly from the tray =="
control "tray-quit"
wait_log "SMOKE action=tray-quit result=1"
QUIT_PID="$APP_PID"
APP_PID=""
wait_pid_gone "$QUIT_PID" 10
sleep 0.3
if "$WCTL" find "$QUIT_PID" "NaxUI Desktop Shell" >/dev/null 2>&1; then
    fail "NaxUI window is still on screen after tray quit"
fi
echo "PASS tray-quit pid=$QUIT_PID terminated=1"

echo "== verify raw binary fail-closed behavior =="
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_CONTROL_FILE="$RAW_CONTROL" "$RAW_BIN" >"$RAW_LOG" 2>&1
) &
RAW_PID=$!
wait_raw_log "macOS window id=0 " 25
raw_control "desktop-shell-state"
wait_raw_log "SMOKE desktop-shell tray-supported=" 20
RAW_STATE="$(grep '^SMOKE desktop-shell tray-supported=' "$RAW_LOG" | tail -n 1)"
assert_eq "$(field tray-supported "$RAW_STATE")" "1" "raw binary tray support"
assert_eq "$(field deep-link-supported "$RAW_STATE")" "0" \
    "raw binary deep-link support"
assert_eq "$(field recent-supported "$RAW_STATE")" "0" \
    "raw binary recent-documents support"
assert_eq "$(field start-at-login-supported "$RAW_STATE")" "0" \
    "raw binary start-at-login support"
RAW_DEEP_LINK="$(grep '^SMOKE blocker service=deep-link ' "$RAW_LOG" | tail -n 1)"
RAW_RECENT="$(grep '^SMOKE blocker service=recent-documents ' "$RAW_LOG" | tail -n 1)"
RAW_LOGIN="$(grep '^SMOKE blocker service=start-at-login ' "$RAW_LOG" | tail -n 1)"
if [[ "$RAW_DEEP_LINK" != *".app"* || "$RAW_DEEP_LINK" != *"CFBundleIdentifier"* ]]; then
    fail "raw deep-link blocker is not actionable: $RAW_DEEP_LINK"
fi
if [[ "$RAW_RECENT" != *".app"* || "$RAW_RECENT" != *"CFBundleIdentifier"* ]]; then
    fail "raw recent-documents blocker is not actionable: $RAW_RECENT"
fi
if [[ "$RAW_LOGIN" != *".app"* || "$RAW_LOGIN" != *"CFBundleIdentifier"* ]]; then
    fail "raw start-at-login blocker is not actionable: $RAW_LOGIN"
fi
raw_control "tray-quit"
wait_raw_log "SMOKE action=tray-quit result=1"
RAW_QUIT_PID="$RAW_PID"
RAW_PID=""
set +e
wait "$RAW_QUIT_PID"
RAW_STATUS=$?
set -e
assert_eq "$RAW_STATUS" "0" "raw binary tray quit exit status"
echo "PASS raw-fail-closed tray=1 deep-link=0 recent=0 start-at-login=0 exit=0"

{
    echo "macOS desktop-shell smoke PASS"
    echo "artifact-dir=$OUTDIR"
    echo "app=$APP"
    echo "bundle-id=$BUNDLE_ID"
    echo "url-types=$PLIST_URLS"
    echo "cold-url=$COLD_URL cold-pid=$QUIT_PID cold-target=-1 first-view=1"
    echo "running-url=$RUNNING_URL running-pid=$RUNNING_PID same-process=1"
    echo "hidden-url=$HIDDEN_URL hidden-reopened=1"
    echo "recent-document=$RECENT_FILE note=1 round-trip=1 clear=0"
    echo "start-at-login-method=$LOGIN_METHOD enable=1 disable=0 cleanup=1"
    echo "tray-state=$TRAY_STATE"
    echo "tray-menu-items=$TRAY_ITEMS"
    echo "tray-screenshot=$OUTDIR/tray-menu.png ($TRAY_SHOT)"
    echo "raw-blockers=deep-link:0 recent-documents:0 start-at-login:0 tray:1"
    echo "docs-screenshot=docs/screenshots/readme/native-tray-deeplinks.png"
} >"$OUTDIR/summary.txt"

echo "SUMMARY PASS"
echo "macos-desktop-shell-smoke artifact-dir=$OUTDIR"
echo "macos-desktop-shell-smoke screenshot: $OUTDIR/tray-menu.png"
echo "macos-desktop-shell-smoke summary: $OUTDIR/summary.txt"
