#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MODE="check"
SCENARIO="all"
OUTDIR="${NAXUI_VOICEOVER_OUTDIR:-$ROOT/build-macos/voiceover-audit}"
COUNTER_BIN="${NAXUI_COUNTER_BIN:-$ROOT/build-macos/native_counter_smoke}"
FORM_BIN="${NAXUI_FORM_BIN:-$ROOT/build-macos/form_widgets_smoke}"
OVERLAY_BIN="${NAXUI_OVERLAY_BIN:-$ROOT/build-macos/overlays_smoke}"
OSASCRIPT="$(command -v osascript || true)"
ORCA_BIN="${ORCA_BIN:-$(command -v orca || true)}"

APP_PID=""
SCEN_DIR=""
LOG=""
CONTROL=""
SPEECH=""
COCOA_WINDOW_ID=""
WINDOW_ID=""
WCTL=""

usage() {
    cat <<'EOF'
Usage: tests/smoke/voiceover_macos_audit.sh [--check|--live] [scenario]

Scenarios: counter, form, overlays, all (default: all)

Without --live this script only checks the host/tools and prints the runbook.
It does not launch NaxUI, VoiceOver, System Events, or synthesize keyboard
events, and it must not be reported as an audit pass.

With --live it requires an Aqua GUI session, a running VoiceOver, and the
macOS Automation/Accessibility grants already approved by the user. It does
not click or bypass a security consent dialog. Build the native binaries
first:

  ./scripts/build-native-macos.sh
  NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/form_widgets_smoke" \
    ./scripts/build-native-macos.sh \
    examples/form_widgets/form_widgets.n build-macos/form_widgets
  NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/overlays_smoke" \
    ./scripts/build-native-macos.sh \
    examples/overlays/overlays.n build-macos/overlays

Environment overrides: NAXUI_COUNTER_BIN, NAXUI_FORM_BIN,
NAXUI_OVERLAY_BIN, NAXUI_VOICEOVER_OUTDIR, ORCA_BIN.
EOF
}

fail() {
    printf 'FAIL %s\n' "$*" >&2
    exit 1
}

require_darwin() {
    [[ "$(uname -s)" == "Darwin" ]] ||
        fail "this audit requires a macOS Aqua host"
}

check_tool() {
    local name="$1"
    command -v "$name" >/dev/null 2>&1 ||
        fail "$name is required for the macOS VoiceOver audit"
}

abspath() {
    case "$1" in
        /*) printf '%s' "$1" ;;
        *) printf '%s/%s' "$ROOT" "$1" ;;
    esac
}

require_bin() {
    local name="$1"
    local path
    path="$(abspath "$2")"
    [[ -x "$path" ]] || fail "$name binary not found or not executable: $path"
}

voiceover_running() {
    pgrep -x VoiceOver >/dev/null 2>&1 ||
        pgrep -f 'VoiceOver.app/Contents/MacOS/VoiceOver' >/dev/null 2>&1
}

wait_log() {
    local pattern="$1"
    local timeout="${2:-20}"
    local limit=$((timeout * 10))
    local i
    for ((i = 0; i < limit; i += 1)); do
        if grep -Fq -- "$pattern" "$LOG"; then
            return 0
        fi
        if [[ -n "$APP_PID" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
            fail "app exited while waiting for: $pattern"
        fi
        sleep 0.1
    done
    fail "timed out waiting for: $pattern"
}

control() {
    printf '%s\n' "$*" >>"$CONTROL"
}

state_line() {
    grep -F "SMOKE state label=$1" "$LOG" | tail -n 1
}

state_field() {
    sed -n "s/.*$1=\\([^ ]*\\).*/\\1/p" <<<"$2"
}

capture_state() {
    local label="$1"
    control "state $label"
    wait_log "SMOKE state label=$label"
}

capture_a11y() {
    local label="$1"
    local json
    control "a11y $label"
    wait_log "SMOKE a11y label=$label"
    json="$(sed -n "s/^SMOKE a11y label=$label json=//p" "$LOG" |
        tail -n 1)"
    [[ -n "$json" ]] || fail "empty internal accessibility JSON for $label"
    printf '%s' "$json" | python3 -c '
import json
import sys

label = sys.argv[1]
document = json.load(sys.stdin)

def walk(node):
    yield node
    for child in node.get("children", []):
        yield from walk(child)

for node in walk(document):
    if not node.get("focused"):
        continue
    state = "focused=true"
    for key in ("checked", "expanded", "selected", "value", "rangeValue",
                "min", "max"):
        if key in node:
            value = node[key]
            if isinstance(value, bool):
                state += " " + key + "=" + str(value).lower()
            else:
                state += " " + key + "=" + str(value)
    print("\t".join((label, node.get("role", ""),
                     node.get("label", ""), state)))
    break
else:
    print("\t".join((label, "", "", "focused=false")))
' "$label" >>"$SCEN_DIR/internal-focus.tsv"
}

capture_public_ax() {
    local file="$1"
    [[ -n "$ORCA_BIN" ]] ||
        fail "orca CLI is required for the public AX capture"
    "$ORCA_BIN" computer get-app-state \
        --app "pid:$APP_PID" \
        --window-id "$COCOA_WINDOW_ID" \
        --no-screenshot >"$SCEN_DIR/$file" 2>&1 ||
        fail "public AX capture failed; see $SCEN_DIR/$file"
    [[ -s "$SCEN_DIR/$file" ]] ||
        fail "public AX capture wrote an empty file: $file"
}

capture_voice() {
    local label="$1"
    local input="$2"
    local phrase
    phrase="$("$OSASCRIPT" \
        -e 'tell application "VoiceOver" to get content of last phrase' \
        2>&1)" ||
        fail "VoiceOver last-phrase query failed; approve Automation/Accessibility manually and do not bypass the security prompt"
    phrase="${phrase//$'\r'/ }"
    phrase="${phrase//$'\n'/ }"
    printf '%s\t%s\t%s\t%s\n' \
        "$(date +%Y-%m-%dT%H:%M:%S%z)" "$label" "$input" "$phrase" \
        >>"$SPEECH"
}

capture_step() {
    local label="$1"
    local input="$2"
    capture_state "$label"
    capture_a11y "$label"
    capture_voice "$label" "$input"
}

screenshot() {
    local name="$1"
    local path="$SCEN_DIR/$name.png"
    screencapture -x -o -l "$COCOA_WINDOW_ID" "$path" ||
        fail "screencapture failed for $name"
    [[ -s "$path" ]] || fail "empty screenshot: $path"
    printf 'screenshot=%s bytes=%s\n' "$path" "$(stat -f%z "$path")"
}

send_key_code() {
    local code="$1"
    local modifiers="${2:-}"
    local script
    if [[ -n "$modifiers" ]]; then
        script="tell application \"System Events\" to key code $code using {$modifiers}"
    else
        script="tell application \"System Events\" to key code $code"
    fi
    "$OSASCRIPT" -e "$script" >>"$SCEN_DIR/osascript.log" 2>&1 ||
        fail "System Events key injection failed; approve Automation/Accessibility manually and do not bypass the security prompt"
    sleep "${NAXUI_VOICEOVER_KEY_DELAY:-0.9}"
}

send_text() {
    local text="$1"
    "$OSASCRIPT" \
        -e "tell application \"System Events\" to keystroke \"$text\"" \
        >>"$SCEN_DIR/osascript.log" 2>&1 ||
        fail "System Events text injection failed; approve Automation/Accessibility manually and do not bypass the security prompt"
    sleep "${NAXUI_VOICEOVER_KEY_DELAY:-0.9}"
}

activate_app() {
    "$WCTL" activate "$APP_PID" >/dev/null ||
        fail "could not activate the native app for keyboard input"
}

start_scenario() {
    local scenario="$1"
    local bin="$2"
    local title="$3"
    local clock_ms="${4:-}"
    SCEN_DIR="$OUTDIR/$scenario"
    mkdir -p "$SCEN_DIR"
    LOG="$SCEN_DIR/app.log"
    CONTROL="$SCEN_DIR/controls.txt"
    SPEECH="$SCEN_DIR/voiceover-speech.log"
    : >"$LOG"
    : >"$CONTROL"
    printf 'timestamp\tevent\tinput\tvoiceover_last_phrase\n' >"$SPEECH"
    printf 'event\trole\tlabel\tstate\n' >"$SCEN_DIR/internal-focus.tsv"

    (
        cd "$SCEN_DIR"
        if [[ -n "$clock_ms" ]]; then
            exec env \
                NAXUI_MACOS_CONTROL_FILE="$CONTROL" \
                NAXUI_OVERLAY_CLOCK_MS="$clock_ms" \
                "$bin" >"$LOG" 2>&1
        else
            exec env NAXUI_MACOS_CONTROL_FILE="$CONTROL" \
                "$bin" >"$LOG" 2>&1
        fi
    ) &
    APP_PID=$!
    wait_log "macOS window id=" 20
    WINDOW_ID="$(sed -n 's/.*macOS window id=\([0-9][0-9]*\).*/\1/p' \
        "$LOG" | tail -n 1)"
    COCOA_WINDOW_ID="$(sed -n 's/.*cocoa-window=\([0-9][0-9]*\).*/\1/p' \
        "$LOG" | tail -n 1)"
    [[ -n "$WINDOW_ID" && -n "$COCOA_WINDOW_ID" ]] ||
        fail "app did not report both macOS window ids"
    wait_log "RENDER backend=" 20
    activate_app
    "$WCTL" find "$APP_PID" "$title" >/dev/null ||
        fail "could not find the on-screen Cocoa window for $title"
}

stop_scenario() {
    if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
    APP_PID=""
    COCOA_WINDOW_ID=""
    WINDOW_ID=""
}

cleanup() {
    stop_scenario
}

scenario_counter() {
    local bin
    bin="$(abspath "$COUNTER_BIN")"
    require_bin counter "$bin"
    start_scenario counter "$bin" "NaxUI Native Counter"
    screenshot initial
    capture_public_ax public-ax.txt
    capture_a11y initial
    capture_voice initial none

    send_key_code 48
    capture_step tab1 Tab
    send_key_code 48
    capture_step plus1 Tab
    send_key_code 48
    capture_step reset Tab
    send_key_code 36
    capture_step reset-enter Enter
    screenshot reset-enter

    send_key_code 48
    capture_step checkbox Tab
    send_key_code 49
    capture_step checkbox-space Space
    screenshot checkbox-space
    send_key_code 36
    capture_step checkbox-enter Enter

    send_key_code 48
    capture_step name Tab
    send_text ada
    capture_state name-typed
    capture_a11y name-typed
    capture_voice name-typed Type:ada
    send_key_code 48
    capture_step notes Tab
    send_text hi
    capture_state notes-typed
    capture_a11y notes-typed
    capture_voice notes-typed Type:hi

    stop_scenario
}

scenario_form() {
    local bin
    bin="$(abspath "$FORM_BIN")"
    require_bin form "$bin"
    start_scenario form "$bin" "NaxUI Form Widgets"
    screenshot initial
    capture_public_ax public-ax.txt
    capture_a11y initial
    capture_voice initial none

    send_key_code 48
    capture_step tab1 Tab
    send_key_code 124
    capture_step radio-right Right
    screenshot radio-right

    send_key_code 48
    capture_step tab-switch Tab
    send_key_code 49
    capture_step switch-space Space
    screenshot switch-space

    send_key_code 48
    capture_step tab-slider Tab
    send_key_code 124
    capture_step slider-right Right
    screenshot slider-right

    send_key_code 48
    capture_step tab-select Tab
    screenshot tab-select
    send_key_code 49
    capture_step select-space-open Space
    send_key_code 36
    capture_step select-enter Enter
    send_key_code 125
    capture_step select-down Down

    send_key_code 48
    capture_step tab-search Tab
    send_key_code 48
    capture_step tab-multi Tab
    send_key_code 48
    capture_step tab-tree Tab
    send_key_code 125
    capture_step tree-down Down
    screenshot tree-down

    stop_scenario
}

scenario_overlays() {
    local bin
    bin="$(abspath "$OVERLAY_BIN")"
    require_bin overlays "$bin"
    start_scenario overlays "$bin" "NaxUI Overlays" "100000"
    screenshot initial
    capture_public_ax public-ax.initial.txt
    capture_a11y initial
    capture_voice initial none

    send_key_code 48
    capture_step tab1 Tab
    send_key_code 36
    capture_step modal-open Enter
    screenshot modal-open

    send_key_code 48
    capture_step modal-tab-cancel Tab
    screenshot modal-tab-cancel
    send_key_code 53
    capture_step modal-escape Escape
    screenshot modal-escape

    send_key_code 48
    capture_step tab-show-toast Tab
    send_key_code 36
    capture_step toast-open Enter
    screenshot toast-open

    stop_scenario
}

run_live() {
    require_darwin
    for tool in osascript screencapture sips xcrun python3 pgrep; do
        check_tool "$tool"
    done
    [[ -n "$ORCA_BIN" ]] ||
        fail "orca CLI is required for the public AX capture"
    OSASCRIPT="$(command -v osascript)"
    if ! voiceover_running; then
        open -a VoiceOver
        sleep 2
    fi
    voiceover_running ||
        fail "VoiceOver did not start; start it manually and rerun with --live"

    mkdir -p "$OUTDIR"
    WCTL="$OUTDIR/macos_window_ctl"
    xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
        "$ROOT/tests/smoke/macos_window_ctl.m" \
        -framework Cocoa -framework CoreGraphics -o "$WCTL"

    case "$SCENARIO" in
        counter) scenario_counter ;;
        form) scenario_form ;;
        overlays) scenario_overlays ;;
        all)
            scenario_counter
            scenario_form
            scenario_overlays
            ;;
        *) fail "unknown scenario: $SCENARIO" ;;
    esac

    printf '\nRESULT: live observation captured under %s\n' "$OUTDIR"
    printf 'Review each scenario/voiceover-speech.log literally. Public AX and internal JSON are supporting evidence only.\n'
    printf 'This runner does not infer a VoiceOver pass from AX readability.\n'
}

run_check() {
    require_darwin
    for tool in uname osascript screencapture sips xcrun python3 pgrep; do
        check_tool "$tool"
    done
    [[ -n "$ORCA_BIN" ]] ||
        fail "orca CLI is required for the public AX capture"
    printf 'host=%s\n' "$(sw_vers -productVersion 2>/dev/null || uname -r)"
    printf 'voiceover_running=%s\n' "$(voiceover_running && echo yes || echo no)"
    printf 'counter_bin=%s exists=%s\n' "$(abspath "$COUNTER_BIN")" \
        "$([[ -x "$(abspath "$COUNTER_BIN")" ]] && echo yes || echo no)"
    printf 'form_bin=%s exists=%s\n' "$(abspath "$FORM_BIN")" \
        "$([[ -x "$(abspath "$FORM_BIN")" ]] && echo yes || echo no)"
    printf 'overlay_bin=%s exists=%s\n' "$(abspath "$OVERLAY_BIN")" \
        "$([[ -x "$(abspath "$OVERLAY_BIN")" ]] && echo yes || echo no)"
    printf 'orca=%s\n' "$ORCA_BIN"
    printf 'STATUS=precheck-only; no NaxUI window, VoiceOver, or keyboard event was launched.\n'
    printf 'Run with --live only after approving Automation/Accessibility manually.\n'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) MODE="check" ;;
        --live) MODE="live" ;;
        -h|--help) usage; exit 0 ;;
        counter|form|overlays|all)
            if [[ "$SCENARIO" != "all" && "$SCENARIO" != "$1" ]]; then
                fail "scenario already selected: $SCENARIO"
            fi
            SCENARIO="$1"
            ;;
        *) usage >&2; fail "unknown argument: $1" ;;
    esac
    shift
done

trap cleanup EXIT INT TERM
if [[ "$MODE" == "live" ]]; then
    run_live
else
    run_check
fi
