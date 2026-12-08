#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="${NAXUI_LIFECYCLE_APP:-$ROOT/dist/NaxUIDesktopLifecycleSmoke.app}"
RAW_BIN="${NAXUI_LIFECYCLE_RAW_BIN:-$ROOT/build-macos/desktop_lifecycle_smoke}"
OUTDIR="${NAXUI_LIFECYCLE_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/desktop_lifecycle}"
BUNDLE_ID="dev.naxui.desktop.lifecycle.smoke"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
DOC_SCREENSHOT="$ROOT/docs/screenshots/readme/native-desktop-lifecycle.png"
CONTROL="$OUTDIR/control.txt"
LOG="$OUTDIR/out.log"
ERR="$OUTDIR/err.log"
ACTIVE_CONTROL="$CONTROL"
ACTIVE_LOG="$LOG"
SECONDARY_CONTROL="$OUTDIR/secondary-control.txt"
SECONDARY_LOG="$OUTDIR/secondary-out.log"
SECONDARY_ERR="$OUTDIR/secondary-err.log"
QUIT_CONTROL="$OUTDIR/quit-control.txt"
QUIT_LOG="$OUTDIR/quit-out.log"
QUIT_ERR="$OUTDIR/quit-err.log"
RAW_CONTROL="$OUTDIR/raw-control.txt"
RAW_LOG="$OUTDIR/raw-out.log"
RAW_ERR="$OUTDIR/raw-err.log"
RAW_SECOND_CONTROL="$OUTDIR/raw-secondary-control.txt"
RAW_SECOND_LOG="$OUTDIR/raw-secondary-out.log"
RAW_SECOND_ERR="$OUTDIR/raw-secondary-err.log"
FIXTURE="$OUTDIR/cold.naxdoc"
SECOND_FIXTURE="$OUTDIR/second.naxdoc"
THIRD_FIXTURE="$OUTDIR/third.naxdoc"
INVALID_FIXTURE="$OUTDIR/invalid.naxdoc"
ROUNDTRIP="$OUTDIR/roundtrip.naxdoc"
RAW_FIRST="$OUTDIR/raw-first.naxdoc"
RAW_SECOND="$OUTDIR/raw-second.naxdoc"
COLD_URL="naxui://lifecycle/cold?from=desktop-lifecycle-smoke"
RUNNING_URL="naxui://lifecycle/running?from=desktop-lifecycle-smoke#document"
COLD_BODY=$'Cold body line 1\nCold body line 2 — café 😀'
SECOND_BODY=$'Second body line 1\n第二行 — café 😀'
THIRD_BODY=$'Third body line 1\n三行 body'
APP_PID=""
RAW_PID=""
RELAUNCH_PID=""

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS desktop lifecycle smoke must run on macOS" >&2
    exit 2
fi
for tool in open plutil launchctl screencapture sips python3 file stat pgrep realpath; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS desktop lifecycle smoke" >&2
        exit 2
    fi
done
if [[ ! -x "$LSREGISTER" ]]; then
    echo "error: lsregister not found at $LSREGISTER" >&2
    exit 2
fi

mkdir -p "$OUTDIR" "$(dirname "$DOC_SCREENSHOT")"
: >"$CONTROL"
: >"$LOG"
: >"$ERR"
: >"$SECONDARY_CONTROL"
: >"$SECONDARY_LOG"
: >"$SECONDARY_ERR"
: >"$QUIT_CONTROL"
: >"$QUIT_LOG"
: >"$QUIT_ERR"
: >"$RAW_CONTROL"
: >"$RAW_LOG"
: >"$RAW_ERR"
: >"$RAW_SECOND_CONTROL"
: >"$RAW_SECOND_LOG"
: >"$RAW_SECOND_ERR"

PYTHON="$(command -v python3)"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
A11Y_QUERY="$ROOT/tests/smoke/macos_a11y_query.py"
WCTL="$OUTDIR/macos_window_ctl"
APP_EXE="$APP/Contents/MacOS/naxui-native"

kill_pid() {
    local pid="$1"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid" 2>/dev/null || true
        for ((i = 0; i < 30; i += 1)); do
            kill -0 "$pid" 2>/dev/null || return 0
            sleep 0.1
        done
        kill -KILL "$pid" 2>/dev/null || true
    fi
}

cleanup() {
    kill_pid "$APP_PID"
    kill_pid "$RAW_PID"
    kill_pid "$RELAUNCH_PID"
    pkill -f "$APP_EXE" >/dev/null 2>&1 || true
    pkill -f "$RAW_BIN" >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail() {
    echo "FAIL $*" >&2
    echo "---- out.log ----" >&2
    cat "$LOG" >&2 || true
    if [[ -s "$SECONDARY_LOG" ]]; then
        echo "---- secondary-out.log ----" >&2
        cat "$SECONDARY_LOG" >&2
    fi
    if [[ -s "$QUIT_LOG" ]]; then
        echo "---- quit-out.log ----" >&2
        cat "$QUIT_LOG" >&2
    fi
    if [[ -s "$RAW_LOG" ]]; then
        echo "---- raw-out.log ----" >&2
        cat "$RAW_LOG" >&2
    fi
    if [[ -s "$RAW_SECOND_LOG" ]]; then
        echo "---- raw-secondary-out.log ----" >&2
        cat "$RAW_SECOND_LOG" >&2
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

control() {
    printf '%s\n' "$*" >>"$ACTIVE_CONTROL"
}

quit_control() {
    printf '%s\n' "$*" >>"$QUIT_CONTROL"
}

raw_control() {
    printf '%s\n' "$*" >>"$RAW_CONTROL"
}

wait_log_file() {
    local file="$1"
    local pattern="$2"
    local timeout="${3:-20}"
    local pid="${4:-}"
    local limit=$((timeout * 10))
    local i
    for ((i = 0; i < limit; i += 1)); do
        if grep -Fq "$pattern" "$file"; then
            return 0
        fi
        if [[ -n "$pid" ]] && ! kill -0 "$pid" 2>/dev/null; then
            fail "process $pid exited while waiting for: $pattern"
        fi
        sleep 0.1
    done
    fail "timed out waiting for $pattern in $file"
}

wait_log() {
    wait_log_file "$LOG" "$1" "${2:-20}" "$APP_PID"
}

wait_log_since() {
    local mark="$1"
    local pattern="$2"
    local timeout="${3:-20}"
    local limit=$((timeout * 10))
    local i
    for ((i = 0; i < limit; i += 1)); do
        if sed -n "$((mark + 1)),\$p" "$ACTIVE_LOG" | grep -Fq "$pattern"; then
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
    wc -l <"$ACTIVE_LOG" | tr -d ' '
}

wait_pid_gone() {
    local pid="$1"
    local timeout="${2:-15}"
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

assert_contains() {
    local value="$1"
    local expected="$2"
    local what="$3"
    if [[ "$value" != *"$expected"* ]]; then
        fail "$what is '$value', expected to contain '$expected'"
    fi
}

write_naxdoc() {
    local path="$1"
    local title="$2"
    local body="$3"
    "$PYTHON" - "$path" "$title" "$body" <<'PY'
import json
import sys

path, title, body = sys.argv[1:4]
with open(path, "w", encoding="utf-8", newline="") as handle:
    json.dump(
        {"version": 1, "title": title, "body": body},
        handle,
        ensure_ascii=False,
        separators=(",", ":"),
    )
PY
}

assert_naxdoc() {
    local path="$1"
    local title="$2"
    local body="$3"
    "$PYTHON" - "$path" "$title" "$body" <<'PY'
import json
import sys

path, expected_title, expected_body = sys.argv[1:4]
with open(path, "r", encoding="utf-8") as handle:
    document = json.load(handle)
assert document == {
    "version": 1,
    "title": expected_title,
    "body": expected_body,
}, document
PY
}

a11y_window() {
    local label="$1"
    local mark line
    mark="$(log_mark)"
    control "a11y-window 0 $label"
    wait_log_since "$mark" "SMOKE a11y label=$label window-id=0 json="
    line="$(grep -F "SMOKE a11y label=$label window-id=0 json=" "$ACTIVE_LOG" |
        tail -n 1)"
    [[ -n "$line" ]] || fail "missing a11y JSON for label $label"
    printf '%s\n' "${line#* json=}"
}

model_field() {
    local key="$1"
    local json="$2"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" field "$key"
}

model_value() {
    local role="$1"
    local label="$2"
    local json="$3"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" value "$role" "$label"
}

model_bounds() {
    local role="$1"
    local label="$2"
    local json="$3"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" bounds "$role" "$label"
}

assert_model() {
    local key="$1"
    local expected="$2"
    local json="$3"
    local actual
    actual="$(model_field "$key" "$json")"
    if [[ "$actual" != "$expected" ]]; then
        fail "model $key=$actual, expected $expected"
    fi
}

assert_body() {
    local expected="$1"
    local json="$2"
    local actual
    actual="$(model_value textbox "Document body" "$json")"
    if [[ "$actual" != "$expected" ]]; then
        fail "document body mismatch: actual='$actual' expected='$expected'"
    fi
}

click_window() {
    local x="$1"
    local y="$2"
    local mark
    mark="$(log_mark)"
    control "click-window 0 $x $y"
    wait_log_since "$mark" "SMOKE action=click-window id=0 x=$x y=$y"
    sleep 0.2
}

type_exact() {
    local text="$1"
    local mark
    mark="$(log_mark)"
    control "type-exact $text"
    wait_log_since "$mark" "SMOKE action=type-exact text=$text"
    sleep 0.2
}

click_button() {
    local label="$1"
    local json bounds x y w h
    json="$(a11y_window "button-$label")"
    bounds="$(model_bounds button "$label" "$json")"
    read -r x y w h <<<"$bounds"
    if [[ "$w" -le 0 || "$h" -le 0 ]]; then
        fail "empty accessibility bounds for button '$label': $bounds"
    fi
    click_window "$((x + w / 2))" "$((y + h / 2))"
}

focus_body() {
    local json bounds x y w h
    json="$(a11y_window focus-body)"
    bounds="$(model_bounds textbox "Document body" "$json")"
    read -r x y w h <<<"$bounds"
    if [[ "$w" -le 0 || "$h" -le 0 ]]; then
        fail "empty accessibility bounds for the document body: $bounds"
    fi
    click_window "$((x + w - 12))" "$((y + h - 12))"
}

wait_window_onscreen() {
    local pid="$1"
    local needle="$2"
    local timeout="${3:-15}"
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

wait_new_app_pid() {
    local old_pid="$1"
    local timeout="${2:-20}"
    local limit=$((timeout * 10))
    local i pid
    for ((i = 0; i < limit; i += 1)); do
        while IFS= read -r pid; do
            [[ -n "$pid" ]] || continue
            [[ "$pid" == "$old_pid" ]] && continue
            if "$WCTL" find "$pid" "NaxUI Document Lifecycle" \
                    >/dev/null 2>&1; then
                printf '%s\n' "$pid"
                return 0
            fi
        done < <(pgrep -f "$APP_EXE" 2>/dev/null || true)
        sleep 0.1
    done
    fail "no replacement NaxUI window appeared after relaunch"
}

run_open_secondary() {
    local fixture="$1"
    local opid status
    set +e
    open -n -W --env "NAXUI_MACOS_CONTROL_FILE=$SECONDARY_CONTROL" \
        --stdout "$SECONDARY_LOG" --stderr "$SECONDARY_ERR" \
        -a "$APP" "$fixture" &
    opid=$!
    for ((i = 0; i < 200; i += 1)); do
        if ! kill -0 "$opid" 2>/dev/null; then
            break
        fi
        sleep 0.1
    done
    if kill -0 "$opid" 2>/dev/null; then
        kill -TERM "$opid" 2>/dev/null || true
        wait "$opid" 2>/dev/null || true
        fail "open -n -W did not exit after the secondary handoff"
    fi
    wait "$opid"
    status=$?
    set -e
    if [[ "$status" -ne 0 ]]; then
        fail "open -n -W exited with status $status"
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

if [[ "${NAXUI_LIFECYCLE_SKIP_BUILD:-0}" != "1" ]]; then
    NAX_ROOT="${NAX_ROOT:-$ROOT/.toolchain/nax-src}"
    NAX_BIN="${NAX_BIN:-$NAX_ROOT/build/nax}"
    if [[ ! -x "$NAX_BIN" ]]; then
        fail "missing pinned Nax compiler at $NAX_BIN"
    fi
    echo "== build lifecycle raw binary and packaged app =="
    NAX_ROOT="$NAX_ROOT" NAX_BIN="$NAX_BIN" \
        NAXUI_MACOS_SMOKE_OUTPUT="$RAW_BIN" \
        "$ROOT/scripts/build-native-macos.sh" \
        "$ROOT/examples/desktop_lifecycle/desktop_lifecycle.n" \
        "$ROOT/build-macos/desktop_lifecycle" >"$OUTDIR/build.log" 2>&1
    NAX_ROOT="$NAX_ROOT" NAX_BIN="$NAX_BIN" \
        NAXUI_PACKAGE_SKIP_BUILD=1 \
        NAXUI_MACOS_BINARY="$RAW_BIN" \
        NAXUI_MACOS_APP_NAME=NaxUIDesktopLifecycleSmoke \
        NAXUI_MACOS_BUNDLE_ID="$BUNDLE_ID" \
        "$ROOT/scripts/package-macos-app.sh" >"$OUTDIR/package.log" 2>&1
fi

if [[ ! -d "$APP" || ! -x "$APP_EXE" ]]; then
    fail "packaged app not found at $APP"
fi
if [[ ! -x "$RAW_BIN" ]]; then
    fail "raw lifecycle binary not found at $RAW_BIN"
fi

echo "== compile Cocoa window probe =="
xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
    "$ROOT/tests/smoke/macos_window_ctl.m" \
    -framework Cocoa -framework CoreGraphics -o "$WCTL"

echo "== clean stale lifecycle processes =="
pkill -f "$APP_EXE" >/dev/null 2>&1 || true
pkill -f "$RAW_BIN" >/dev/null 2>&1 || true
sleep 0.5

write_naxdoc "$FIXTURE" "Cold Fixture" "$COLD_BODY"
write_naxdoc "$SECOND_FIXTURE" "Second Fixture" "$SECOND_BODY"
write_naxdoc "$THIRD_FIXTURE" "Third Fixture" "$THIRD_BODY"
write_naxdoc "$RAW_FIRST" "Raw First" $'Raw first body\nraw line two'
write_naxdoc "$RAW_SECOND" "Raw Second" $'Raw second body\nraw handoff'
printf '{this is not a valid naxdoc\n' >"$INVALID_FIXTURE"

echo "== register packaged app and verify LaunchServices claims =="
"$LSREGISTER" -f "$APP"
INFO="$APP/Contents/Info.plist"
plutil -lint "$INFO" >/dev/null
PLIST_ID="$(plutil -extract CFBundleIdentifier raw -o - "$INFO")"
PLIST_DOCS="$(plutil -extract CFBundleDocumentTypes json -o - "$INFO")"
PLIST_UTIS="$(plutil -extract UTExportedTypeDeclarations json -o - "$INFO")"
PLIST_URLS="$(plutil -extract CFBundleURLTypes json -o - "$INFO")"
assert_eq "$PLIST_ID" "$BUNDLE_ID" "Info.plist CFBundleIdentifier"
assert_contains "$PLIST_DOCS" '"dev.naxui.naxdoc"' "document UTI"
assert_contains "$PLIST_DOCS" '"naxdoc"' "document extension"
assert_contains "$PLIST_DOCS" '"Editor"' "document role"
assert_contains "$PLIST_UTIS" '"dev.naxui.naxdoc"' "exported UTI identifier"
assert_contains "$PLIST_UTIS" '"public.json"' "exported UTI conformance"
assert_contains "$PLIST_UTIS" 'application\/vnd.naxui.naxdoc+json' \
    "exported UTI MIME type"
assert_contains "$PLIST_URLS" '"naxui"' "naxui URL scheme"
"$LSREGISTER" -dump >"$OUTDIR/lsregister.txt"
grep -Fq "dev.naxui.naxdoc" "$OUTDIR/lsregister.txt" ||
    fail "lsregister did not record dev.naxui.naxdoc"
grep -Fq "$BUNDLE_ID" "$OUTDIR/lsregister.txt" ||
    fail "lsregister did not record $BUNDLE_ID"
MDLS_TYPE="$(mdls -name kMDItemContentType -raw "$FIXTURE" 2>/dev/null || true)"
HANDLER_QUERY="duti unavailable"
HANDLER_BLOCKER="duti is not installed; default .naxdoc handler was not asserted or modified"
if command -v duti >/dev/null 2>&1; then
    HANDLER_QUERY="$(duti -x naxdoc 2>&1 || true)"
    if [[ "$HANDLER_QUERY" != *"$BUNDLE_ID"* &&
          "$HANDLER_QUERY" != *"NaxUIDesktopLifecycleSmoke"* ]]; then
        HANDLER_BLOCKER="default .naxdoc handler is not this smoke app; the host state was recorded without changing it"
    else
        HANDLER_BLOCKER=""
    fi
fi
echo "PASS plist bundle=$PLIST_ID documents=1 uti=dev.naxui.naxdoc url=naxui"
echo "INFO mdls-content-type=${MDLS_TYPE:-unknown}"
echo "INFO default-handler-query=${HANDLER_QUERY}"
echo "INFO default-handler-blocker=${HANDLER_BLOCKER:-none}"

echo "== launch packaged app cold with .naxdoc and naxui: URL =="
open --env "NAXUI_MACOS_CONTROL_FILE=$CONTROL" \
    --env "NAXUI_MACOS_TEST_DELAY_MS=5000" \
    --env "NAXUI_MACOS_AUTO_DIALOGS=1" \
    --stdout "$LOG" --stderr "$ERR" \
    -a "$APP" "$FIXTURE" "$COLD_URL"
wait_log "macOS single-instance role=primary pid=" 25
PRIMARY_LINE="$(grep -F 'macOS single-instance role=primary pid=' "$LOG" |
    tail -n 1)"
APP_PID="$(field pid "$PRIMARY_LINE")"
assert_nonempty "$APP_PID" "cold-start PID"
wait_log "macOS open-file received pid=$APP_PID" 25
wait_log "macOS deep-link received pid=$APP_PID" 25
wait_log "macOS window id=0 " 25
wait_log "RENDER backend=metal first-frame=1" 25
wait_log "open-file event path=$FIXTURE" 25
wait_log "document-open path=$FIXTURE" 25
wait_log "open-url event url=$COLD_URL" 25
wait_log "document-state state id=" 25

RECEIVE_LINE="$(grep -nF "macOS open-file received pid=$APP_PID path=$FIXTURE" "$LOG" |
    head -n 1 | cut -d: -f1)"
URL_LINE="$(grep -nF "macOS deep-link received pid=$APP_PID url=$COLD_URL" "$LOG" |
    head -n 1 | cut -d: -f1)"
DOC_OPEN_LINE="$(grep -nF "document-open path=$FIXTURE" "$LOG" |
    head -n 1 | cut -d: -f1)"
FIRST_FRAME_LINE="$(grep -nF "RENDER backend=metal first-frame=1" "$LOG" |
    head -n 1 | cut -d: -f1)"
if [[ -z "$RECEIVE_LINE" || -z "$URL_LINE" || -z "$DOC_OPEN_LINE" ||
      -z "$FIRST_FRAME_LINE" ]]; then
    fail "missing cold-start ordering markers"
fi
if ((RECEIVE_LINE >= FIRST_FRAME_LINE || URL_LINE >= FIRST_FRAME_LINE ||
     DOC_OPEN_LINE >= FIRST_FRAME_LINE)); then
    fail "cold launch payload was not available before the first presented frame"
fi
if ! "$WCTL" activate "$APP_PID" >/dev/null; then
    fail "could not activate the lifecycle application"
fi
wait_window_onscreen "$APP_PID" "NaxUI Document Lifecycle"
JSON="$(a11y_window cold)"
assert_model title "Cold Fixture" "$JSON"
assert_model path "$FIXTURE" "$JSON"
assert_model dirty "0" "$JSON"
assert_model docs "2" "$JSON"
assert_body "$COLD_BODY" "$JSON"
assert_contains "$JSON" "Status: Opened URL $COLD_URL" "cold URL routing"
echo "PASS cold pid=$APP_PID file=$FIXTURE url=$COLD_URL before-first-frame=1 docs=2"

echo "== deliver a running URL and running file to the same PID =="
open -a "$APP" "$RUNNING_URL"
wait_log "macOS deep-link received pid=$APP_PID url=$RUNNING_URL" 20
wait_log "open-url event url=$RUNNING_URL" 20
JSON="$(a11y_window running-url)"
assert_contains "$JSON" "Status: Opened URL $RUNNING_URL" "running URL routing"

open -a "$APP" "$SECOND_FIXTURE"
wait_log "macOS open-file received pid=$APP_PID path=$SECOND_FIXTURE" 20
wait_log "document-open path=$SECOND_FIXTURE" 20
JSON="$(a11y_window running-file)"
assert_model title "Second Fixture" "$JSON"
assert_model path "$SECOND_FIXTURE" "$JSON"
assert_body "$SECOND_BODY" "$JSON"
if ! kill -0 "$APP_PID" 2>/dev/null; then
    fail "running URL/file delivery terminated the primary process"
fi
echo "PASS running pid=$APP_PID url=$RUNNING_URL file=$SECOND_FIXTURE same-process=1"

echo "== second startup hands a third document to the primary =="
run_open_secondary "$THIRD_FIXTURE"
wait_log "single-instance handoff pid=$APP_PID result=1" 20
wait_log "document-open path=$THIRD_FIXTURE" 20
grep -Fq "single-instance role=2" "$SECONDARY_LOG" ||
    fail "secondary process did not select the secondary role"
grep -Fq "secondary exit code=0" "$SECONDARY_LOG" ||
    fail "secondary process did not log a zero exit code"
JSON="$(a11y_window handoff-file)"
assert_model title "Third Fixture" "$JSON"
assert_model path "$THIRD_FIXTURE" "$JSON"
assert_body "$THIRD_BODY" "$JSON"
assert_eq "$(field pid "$(grep -F 'macOS single-instance handoff pid=' "$LOG" |
    tail -n 1)")" "$APP_PID" "handoff primary PID"
echo "PASS secondary-open -n -W exit=0 primary=$APP_PID same-pid=1 file=$THIRD_FIXTURE"

echo "== edit, Save As, exact byte round-trip, and NSDocumentController recent =="
RECENT_MARK="$(log_mark)"
control "recent-clear"
wait_log_since "$RECENT_MARK" "SMOKE action=recent-clear result=1" 15
JSON="$(a11y_window before-edit)"
EDIT_APPEND=" lifecycle edit — café 😀"
EXPECTED_ROUNDTRIP_BODY="$THIRD_BODY$EDIT_APPEND"
focus_body
type_exact "$EDIT_APPEND"
wait_log "document-state state id=" 15
JSON="$(a11y_window after-edit)"
assert_model title "Third Fixture" "$JSON"
assert_model dirty "1" "$JSON"
assert_body "$EXPECTED_ROUNDTRIP_BODY" "$JSON"

control "save-path $ROUNDTRIP"
wait_log "SMOKE action=save-path-override path=$ROUNDTRIP"
click_button "Save As..."
wait_log "document-save-as id=" 20
wait_log "path=$ROUNDTRIP" 20
assert_naxdoc "$ROUNDTRIP" "roundtrip" "$EXPECTED_ROUNDTRIP_BODY"
JSON="$(a11y_window after-save-as)"
assert_model title "roundtrip" "$JSON"
assert_model path "$ROUNDTRIP" "$JSON"
assert_model dirty "0" "$JSON"
assert_body "$EXPECTED_ROUNDTRIP_BODY" "$JSON"
SAVE_AS_LINE="$(grep -F "document-save-as id=" "$LOG" | tail -n 1)"
assert_eq "$(field recent "$SAVE_AS_LINE")" "1" "native recent-document acceptance"
RECENT_MARK="$(log_mark)"
control "recent-list"
wait_log_since "$RECENT_MARK" "SMOKE recent-list count=" 15
RECENT_LINE="$(grep '^SMOKE recent-list ' "$LOG" | tail -n 1)"
assert_eq "$(field count "$RECENT_LINE")" "1" "recent list count after Save As"
assert_eq "$(field supported "$RECENT_LINE")" "1" "recent list support"
grep -Fq "SMOKE recent-item index=0 path=$ROUNDTRIP" "$LOG" ||
    fail "NSDocumentController recent documents did not round-trip $ROUNDTRIP"
echo "PASS save-as bytes=$(stat -f%z "$ROUNDTRIP") recent=1 title=roundtrip dirty=0"

echo "== inspect the real applicationDockMenu and capture it =="
DOCK_MARK="$(log_mark)"
control "dock-items"
wait_log_since "$DOCK_MARK" "SMOKE dock-menu present=1 items=" 15
DOCK_HEAD="$(grep '^SMOKE dock-menu ' "$LOG" | tail -n 1)"
DOCK_COUNT="$(field items "$DOCK_HEAD")"
if [[ "${DOCK_COUNT:-0}" -lt 7 ]]; then
    fail "Dock menu has too few items: $DOCK_HEAD"
fi
for dock_id in dock.new-document dock.open-document dock.open-recent \
               dock.relaunch dock.quit; do
    grep -Fq "SMOKE dock-item " "$LOG" &&
        grep -Fq " id=$dock_id " "$LOG" ||
        fail "Dock menu is missing id=$dock_id"
done
grep -Eq 'SMOKE dock-item .* id=dock.open-recent ' "$LOG" ||
    fail "Dock menu did not expose Open Recent after Save As"
control "dock-open-menu"
wait_log "SMOKE action=dock-open-menu opening=1" 15
sleep 0.6
"$WCTL" list "$APP_PID" >"$OUTDIR/dock-windows.txt" 2>/dev/null || true
screencapture -x -o "$OUTDIR/dock-menu-full.png"
MENU_CG=""
if [[ -s "$OUTDIR/dock-windows.txt" ]]; then
    MENU_CG="$("$PYTHON" - "$OUTDIR/dock-windows.txt" <<'PY'
import re
import sys

best = None
for line in open(sys.argv[1], encoding="utf-8"):
    match = re.search(
        r"window=(\d+) onscreen=(\d+) pid=(\d+) layer=(-?\d+) "
        r"bounds=([-\d.,]+) owner=.*? title=(.*)$",
        line.rstrip("\n"),
    )
    if not match:
        continue
    window, onscreen, _pid, layer, bounds, title = match.groups()
    if onscreen != "1" or "NaxUI Document Lifecycle" in title:
        continue
    x, y, w, h = (float(value) for value in bounds.split(","))
    area = w * h
    candidate = (int(layer), -area, int(window), x, y, w, h)
    if best is None or candidate > best:
        best = candidate
if best is None:
    raise SystemExit(0)
print(best[2])
PY
)"
fi
DOCK_SHOT="$OUTDIR/dock-menu-full.png"
if [[ -n "$MENU_CG" ]]; then
    screencapture -x -o -l "$MENU_CG" "$OUTDIR/dock-menu-window.png"
    DOCK_SHOT="$OUTDIR/dock-menu-window.png"
fi
DOCK_STATS="$(check_png dock-menu "$DOCK_SHOT")"
cp "$DOCK_SHOT" "$DOC_SCREENSHOT"
wait_log "SMOKE action=dock-menu-cancel" 20
echo "PASS dock-menu items=$DOCK_COUNT open-recent=1 menu-window=${MENU_CG:-full-screen}"
echo "PASS dock screenshot=$DOCK_SHOT ($DOCK_STATS)"

echo "== Dock New Document action shares the Nax document path =="
DOCK_NEW_MARK="$(log_mark)"
control "menu-id dock.new-document"
wait_log_since "$DOCK_NEW_MARK" "SMOKE action=menu-id id=dock.new-document found=1 invoked=1"
wait_log_since "$DOCK_NEW_MARK" "document-new id=" 15
JSON="$(a11y_window dock-new-document)"
assert_model title "Untitled" "$JSON"
assert_model dirty "0" "$JSON"
echo "PASS dock-new-document invoked=1 title=Untitled"

echo "== dirty Close cancel, save, and discard =="
open -a "$APP" "$ROUNDTRIP"
wait_log "document-open path=$ROUNDTRIP" 20
JSON="$(a11y_window close-base)"
assert_model title "roundtrip" "$JSON"
focus_body
type_exact " close-cancel"
JSON="$(a11y_window close-dirty)"
assert_model dirty "1" "$JSON"
control "auto-dialog 2"
wait_log "SMOKE action=auto-dialog button=2"
click_button "Close Document"
wait_log "document-close-cancelled id=" 15
if ! kill -0 "$APP_PID" 2>/dev/null; then
    fail "Close cancel terminated the application"
fi
JSON="$(a11y_window close-cancelled)"
assert_model title "roundtrip" "$JSON"
assert_model dirty "1" "$JSON"
assert_body "$EXPECTED_ROUNDTRIP_BODY close-cancel" "$JSON"
echo "PASS close-cancel kept document and window dirty=1"

control "auto-dialog 0"
wait_log "SMOKE action=auto-dialog button=0"
click_button "Close Document"
wait_log "document-save id=" 15
wait_log "document-close id=" 15
assert_naxdoc "$ROUNDTRIP" "roundtrip" \
    "$EXPECTED_ROUNDTRIP_BODY close-cancel"
if ! kill -0 "$APP_PID" 2>/dev/null; then
    fail "Close with Save terminated the application"
fi
echo "PASS close-save wrote document before closing"

open -a "$APP" "$ROUNDTRIP"
wait_log "document-open path=$ROUNDTRIP" 20
focus_body
type_exact " close-discard"
JSON="$(a11y_window close-discard-dirty)"
assert_model dirty "1" "$JSON"
control "auto-dialog 1"
wait_log "SMOKE action=auto-dialog button=1"
click_button "Close Document"
wait_log "document-close id=" 15
assert_naxdoc "$ROUNDTRIP" "roundtrip" \
    "$EXPECTED_ROUNDTRIP_BODY close-cancel"
if ! kill -0 "$APP_PID" 2>/dev/null; then
    fail "Close with Discard terminated the application"
fi
echo "PASS close-discard preserved file bytes and kept application alive"

echo "== dirty Dock Quit is cancelled, then Save restores a clean document =="
open -a "$APP" "$ROUNDTRIP"
wait_log "document-open path=$ROUNDTRIP" 20
focus_body
type_exact " dock-quit-protected"
JSON="$(a11y_window dock-quit-dirty)"
assert_model dirty "1" "$JSON"
control "auto-dialog 2"
wait_log "SMOKE action=auto-dialog button=2"
control "menu-id dock.quit"
wait_log "SMOKE action=menu-id id=dock.quit found=1 invoked=1" 15
wait_log "quit-prompt dirty=1 buttons=Save,Discard,Cancel" 15
wait_log "quit pending request cancelled" 15
if ! kill -0 "$APP_PID" 2>/dev/null; then
    fail "Dock Quit cancel terminated the application"
fi
wait_window_onscreen "$APP_PID" "NaxUI Document Lifecycle"
JSON="$(a11y_window dock-quit-cancelled)"
assert_model title "roundtrip" "$JSON"
assert_model dirty "1" "$JSON"
echo "PASS dock-quit-cancel pid=$APP_PID alive=1 dirty=1"
click_button "Save"
wait_log "document-save id=" 15
JSON="$(a11y_window after-protected-save)"
assert_model dirty "0" "$JSON"

echo "== in-process relaunch starts one replacement with the current document =="
RELAUNCH_MARK="$(log_mark)"
control "menu-id dock.relaunch"
wait_log_since "$RELAUNCH_MARK" "SMOKE action=menu-id id=dock.relaunch found=1 invoked=1"
wait_log_since "$RELAUNCH_MARK" "macOS relaunch scheduled pid=$APP_PID" 15
RELAUNCH_LINE="$(sed -n "$((RELAUNCH_MARK + 1)),\$p" "$LOG" |
    grep -F 'macOS relaunch scheduled pid=' | tail -n 1)"
assert_eq "$(field pid "$RELAUNCH_LINE")" "$APP_PID" "relaunch old PID"
assert_eq "$(field arguments "$RELAUNCH_LINE")" "1" \
    "relaunch preserved document argument count"
OLD_PID="$APP_PID"
APP_PID=""
wait_pid_gone "$OLD_PID" 20
RELAUNCH_PID="$(wait_new_app_pid "$OLD_PID" 25)"
assert_nonempty "$RELAUNCH_PID" "relaunch PID"
if [[ "$RELAUNCH_PID" == "$OLD_PID" ]]; then
    fail "relaunch did not create a new PID"
fi
echo "PASS relaunch old-pid=$OLD_PID new-pid=$RELAUNCH_PID arguments=1 window=1"
kill_pid "$RELAUNCH_PID"
RELAUNCH_PID=""

echo "== visible open failure keeps the current document intact =="
ACTIVE_CONTROL="$QUIT_CONTROL"
ACTIVE_LOG="$QUIT_LOG"
open --env "NAXUI_MACOS_CONTROL_FILE=$QUIT_CONTROL" \
    --env "NAXUI_MACOS_TEST_DELAY_MS=5000" \
    --env "NAXUI_MACOS_AUTO_DIALOGS=1" \
    --stdout "$QUIT_LOG" --stderr "$QUIT_ERR" \
    -a "$APP" "$ROUNDTRIP"
wait_log_file "$QUIT_LOG" "macOS single-instance role=primary pid=" 25
QUIT_PRIMARY_LINE="$(grep -F 'macOS single-instance role=primary pid=' "$QUIT_LOG" |
    tail -n 1)"
APP_PID="$(field pid "$QUIT_PRIMARY_LINE")"
assert_nonempty "$APP_PID" "quit-phase PID"
wait_log_file "$QUIT_LOG" "document-open path=$ROUNDTRIP" 25
wait_log_file "$QUIT_LOG" "RENDER backend=metal first-frame=1" 25
if ! "$WCTL" activate "$APP_PID" >/dev/null; then
    fail "could not activate the quit-phase application"
fi
wait_window_onscreen "$APP_PID" "NaxUI Document Lifecycle"

open -a "$APP" "$INVALID_FIXTURE"
wait_log_file "$QUIT_LOG" "open-file event path=$INVALID_FIXTURE" 20
wait_log_file "$QUIT_LOG" "document-open-failed path=$INVALID_FIXTURE" 20
if ! kill -0 "$APP_PID" 2>/dev/null; then
    fail "invalid document open terminated the application"
fi
JSON="$(a11y_window invalid-open)"
assert_model title "roundtrip" "$JSON"
assert_contains "$JSON" "Status: Cannot open document:" "visible open failure"
echo "PASS invalid-open visible-error=1 current-document-preserved=1"

echo "== dirty menu Quit cancels, Save permits the final exit =="
QUIT_BODY_APPEND=' quit protected — 保存 😀'
QUIT_EXPECTED_BODY="$EXPECTED_ROUNDTRIP_BODY close-cancel dock-quit-protected$QUIT_BODY_APPEND"
focus_body
type_exact "$QUIT_BODY_APPEND"
wait_log_file "$QUIT_LOG" "document-state state id=" 15
JSON="$(a11y_window final-dirty)"
assert_model title "roundtrip" "$JSON"
assert_model dirty "1" "$JSON"
assert_body "$QUIT_EXPECTED_BODY" "$JSON"
quit_control "auto-dialog 2"
wait_log_file "$QUIT_LOG" "SMOKE action=auto-dialog button=2"
quit_control "menu-id file.quit"
wait_log_file "$QUIT_LOG" "SMOKE action=menu-id id=file.quit found=1 invoked=1" 15
wait_log_file "$QUIT_LOG" "quit-prompt dirty=1 buttons=Save,Discard,Cancel" 15
wait_log_file "$QUIT_LOG" "quit pending request cancelled" 15
if ! kill -0 "$APP_PID" 2>/dev/null; then
    fail "menu Quit cancel terminated the application"
fi
JSON="$(a11y_window final-quit-cancelled)"
assert_model dirty "1" "$JSON"
echo "PASS menu-quit-cancel (Cmd-Q target) pid=$APP_PID alive=1"
quit_control "auto-dialog 0"
wait_log_file "$QUIT_LOG" "SMOKE action=auto-dialog button=0"
quit_control "menu-id file.quit"
wait_log_file "$QUIT_LOG" "quit-allow reason=saved" 20
FINAL_PID="$APP_PID"
APP_PID=""
wait_pid_gone "$FINAL_PID" 20
assert_naxdoc "$ROUNDTRIP" "roundtrip" "$QUIT_EXPECTED_BODY"
echo "PASS final menu-quit save pid=$FINAL_PID exit=1 bytes-round-trip=1"

echo "== raw binary uses the same POSIX lock and handoff path =="
ACTIVE_CONTROL="$RAW_CONTROL"
ACTIVE_LOG="$RAW_LOG"
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_CONTROL_FILE="$RAW_CONTROL" \
        NAXUI_MACOS_TEST_DELAY_MS=5000 \
        "$RAW_BIN" --open-file="$RAW_FIRST" >"$RAW_LOG" 2>&1
) &
RAW_PID=$!
wait_log_file "$RAW_LOG" "macOS single-instance role=primary pid=" 25 "$RAW_PID"
RAW_PRIMARY_LINE="$(grep -F 'macOS single-instance role=primary pid=' "$RAW_LOG" |
    tail -n 1)"
assert_eq "$(field pid "$RAW_PRIMARY_LINE")" "$RAW_PID" "raw primary PID"
assert_eq "$(field identity "$RAW_PRIMARY_LINE")" "$(realpath "$RAW_BIN")" \
    "raw binary lock identity"
wait_log_file "$RAW_LOG" "document-open path=$RAW_FIRST" 25 "$RAW_PID"
wait_log_file "$RAW_LOG" "RENDER backend=metal first-frame=1" 25 "$RAW_PID"
if ! "$WCTL" activate "$RAW_PID" >/dev/null; then
    fail "could not activate the raw lifecycle binary"
fi
wait_window_onscreen "$RAW_PID" "NaxUI Document Lifecycle"

set +e
env NAXUI_MACOS_CONTROL_FILE="$RAW_SECOND_CONTROL" \
    "$RAW_BIN" --open-file="$RAW_SECOND" \
    >"$RAW_SECOND_LOG" 2>"$RAW_SECOND_ERR" &
RAW_SECOND_PID=$!
wait "$RAW_SECOND_PID"
RAW_SECOND_STATUS=$?
set -e
assert_eq "$RAW_SECOND_STATUS" "0" "raw secondary exit status"
grep -Fq "single-instance role=2" "$RAW_SECOND_LOG" ||
    fail "raw second process did not select the secondary role"
grep -Fq "secondary exit code=0" "$RAW_SECOND_LOG" ||
    fail "raw second process did not log a zero exit code"
wait_log_file "$RAW_LOG" "single-instance handoff pid=$RAW_PID result=1" 20 \
    "$RAW_PID"
wait_log_file "$RAW_LOG" "document-open path=$RAW_SECOND" 20 "$RAW_PID"
if ! kill -0 "$RAW_PID" 2>/dev/null; then
    fail "raw primary exited during the second-start handoff"
fi
JSON="$(a11y_window raw-handoff)"
assert_model title "Raw Second" "$JSON"
assert_model path "$RAW_SECOND" "$JSON"
echo "PASS raw-secondary exit=0 primary=$RAW_PID same-pid=1 file=$RAW_SECOND"

raw_control "menu-id file.quit"
wait_log_file "$RAW_LOG" "SMOKE action=menu-id id=file.quit found=1 invoked=1" 15 \
    "$RAW_PID"
RAW_QUIT_PID="$RAW_PID"
RAW_PID=""
wait_pid_gone "$RAW_QUIT_PID" 15
echo "PASS raw-quit pid=$RAW_QUIT_PID exit=1"

{
    echo "macOS desktop lifecycle smoke PASS"
    echo "artifact-dir=$OUTDIR"
    echo "app=$APP"
    echo "raw-binary=$RAW_BIN"
    echo "bundle-id=$BUNDLE_ID"
    echo "document-uti=dev.naxui.naxdoc extension=naxdoc role=Editor"
    echo "url-scheme=naxui"
    echo "mdls-content-type=${MDLS_TYPE:-unknown}"
    echo "default-handler-query=${HANDLER_QUERY}"
    echo "default-handler-blocker=${HANDLER_BLOCKER:-none}"
    echo "cold-file=$FIXTURE title=Cold Fixture before-first-frame=1"
    echo "cold-url=$COLD_URL routed=1"
    echo "running-url=$RUNNING_URL same-pid=1"
    echo "running-file=$SECOND_FIXTURE title=Second Fixture same-pid=1"
    echo "handoff-file=$THIRD_FIXTURE open-n-exit=0 same-pid=1"
    echo "save-as=$ROUNDTRIP title=roundtrip recent=NSDocumentController exact-bytes=1"
    echo "close-dirty cancel=1 save=1 discard=1"
    echo "quit-cancel dock-quit=1 menu-quit=1 survived=1"
    echo "quit-save path=$ROUNDTRIP exit=1 exact-bytes=1"
    echo "relaunch old-pid=$OLD_PID new-pid=${RELAUNCH_PID:-verified-then-cleaned} arguments=1 window=1"
    echo "dock-menu-items=$DOCK_COUNT screenshot=$DOCK_SHOT"
    echo "dock-actions new-document=1 relaunch=1 quit=1"
    echo "raw-lock-identity=$(realpath "$RAW_BIN") raw-secondary-exit=0"
    echo "docs-screenshot=$DOC_SCREENSHOT"
    echo "reproduce=NAX_ROOT=<pinned-nax-root> NAX_BIN=<pinned-nax-bin> ./tests/smoke/desktop_lifecycle_macos_smoke.sh"
} >"$OUTDIR/summary.txt"

echo "SUMMARY PASS"
echo "macos-desktop-lifecycle-smoke artifact-dir=$OUTDIR"
echo "macos-desktop-lifecycle-smoke screenshot=$DOC_SCREENSHOT"
echo "macos-desktop-lifecycle-smoke summary=$OUTDIR/summary.txt"
