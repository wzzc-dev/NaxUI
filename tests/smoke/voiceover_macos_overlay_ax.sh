#!/usr/bin/env bash
# Real-Aqua VoiceOver audit for NaxUI overlay accessibility.
#
# This script only passes when:
#   - public AX exposes open dialog/popover state and prunes closed/residual nodes
#   - VoiceOver speech is captured for dialog, popover item, and toast content
#   - keyboard Tab/Enter/Escape reaches the overlay controls and restores focus
#
# Public AX dumps are supporting assertions. They are never treated as a
# replacement for the captured VoiceOver phrases.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OVERLAY_BIN="${NAXUI_OVERLAY_BIN:-$ROOT/build-macos/overlays_smoke}"
OUTDIR="${NAXUI_OVERLAY_VO_OUTDIR:-$ROOT/build-macos/smoke/overlay_ax/voiceover}"
EVIDENCE_DIR="${NAXUI_OVERLAY_VO_EVIDENCE:-$ROOT/docs/evidence/macos-voiceover/$(date +%Y-%m-%d)/overlays}"
AX_QUERY="$ROOT/tests/smoke/macos_public_ax_query.py"
CLOCK_MS="${NAXUI_OVERLAY_CLOCK_MS:-100000}"
KEY_DELAY="${NAXUI_OVERLAY_KEY_DELAY:-0.3}"
VOICE_TIMEOUT="${NAXUI_OVERLAY_VOICE_TIMEOUT:-10}"
OSASCRIPT="$(command -v osascript || true)"

APP_PID=""
SCENARIO=""
SCEN_DIR=""
TITLE=""
LOG=""
CONTROL=""
SPEECH=""
VOICE_RAW=""
VOICE_SAMPLER_PID=""
VOICE_ACTION_LINE=0
COCOA_WINDOW_ID=""
WCTL=""
AX_DUMP=""
LAST_VOICE=""

usage() {
    cat <<'EOF'
Usage: tests/smoke/voiceover_macos_overlay_ax.sh [--check]

Default mode runs the real macOS Aqua VoiceOver overlay audit. It requires:
  - a logged-in Aqua desktop
  - VoiceOver running
  - Automation/Accessibility consent already approved
  - build-macos/overlays_smoke from scripts/build-native-macos.sh

--check only validates the host/tools and never claims a VoiceOver pass.
EOF
}

fail() {
    printf 'FAIL [%s] %s\n' "${SCENARIO:-setup}" "$*" >&2
    exit 1
}

require_tool() {
    command -v "$1" >/dev/null 2>&1 || fail "$1 is required"
}

abspath() {
    case "$1" in
        /*) printf '%s' "$1" ;;
        *) printf '%s/%s' "$ROOT" "$1" ;;
    esac
}

voiceover_running() {
    pgrep -x VoiceOver >/dev/null 2>&1 ||
        pgrep -f 'VoiceOver.app/Contents/MacOS/VoiceOver' >/dev/null 2>&1
}

last_phrase() {
    "$OSASCRIPT" \
        -e 'tell application "VoiceOver" to get content of last phrase' \
        2>/dev/null | tr '\r\n' '  ' | sed 's/^ *//;s/ *$//'
}

voice_sampler() {
    local last=""
    local phrase=""
    while true; do
        phrase="$(last_phrase)"
        if [[ -n "$phrase" && "$phrase" != "$last" ]]; then
            printf '%s\t%s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$phrase" \
                >>"$VOICE_RAW"
            last="$phrase"
        fi
        sleep 0.02
    done
}

raw_since_action() {
    [[ -f "$VOICE_RAW" ]] || return 0
    tail -n +"$((VOICE_ACTION_LINE + 1))" "$VOICE_RAW" 2>/dev/null || true
}

latest_since_action() {
    local line=""
    local phrase=""
    line="$(raw_since_action | tail -n 1 || true)"
    if [[ -n "$line" ]]; then
        phrase="${line#*$'\t'}"
    fi
    printf '%s' "$phrase"
}

mark_voice_action() {
    if [[ -n "$VOICE_RAW" && -f "$VOICE_RAW" ]]; then
        VOICE_ACTION_LINE="$(wc -l <"$VOICE_RAW")"
    else
        VOICE_ACTION_LINE=0
    fi
}

record_voice() {
    local label="$1"
    local input="$2"
    local phrase="$3"
    printf '%s\t%s\t%s\t%s\n' \
        "$(date +%Y-%m-%dT%H:%M:%S%z)" "$label" "$input" "$phrase" \
        >>"$SPEECH"
    printf 'VOICE %s [%s] %s\n' "$label" "$input" "$phrase" \
        >>"$SCEN_DIR/voice-summary.txt"
}

capture_voice() {
    local label="$1"
    local input="$2"
    local deadline=$((SECONDS + 3))
    local phrase=""
    while (( SECONDS < deadline )); do
        phrase="$(latest_since_action)"
        [[ -n "$phrase" ]] && break
        sleep 0.1
    done
    if [[ -z "$phrase" ]]; then
        phrase="$(last_phrase)"
    fi
    record_voice "$label" "$input" "$phrase"
}

wait_voice() {
    local label="$1"
    local input="$2"
    local name="$3"
    local roles="$4"
    local detail="${5:-}"
    local deadline=$((SECONDS + VOICE_TIMEOUT))
    local phrase=""
    local candidate=""
    local timestamp=""
    local role=""
    local role_match=0
    local -a alternatives
    IFS='|' read -r -a alternatives <<<"$roles"
    while (( SECONDS < deadline )); do
        while IFS=$'\t' read -r timestamp candidate; do
            [[ -n "$candidate" && "$candidate" == *"$name"* ]] || continue
            role_match=0
            for role in "${alternatives[@]}"; do
                if [[ "$candidate" == *"$role"* ]]; then
                    role_match=1
                    break
                fi
            done
            if [[ "$role_match" == 1 &&
                  ( -z "$detail" || "$candidate" == *"$detail"* ) ]]; then
                record_voice "$label" "$input" "$candidate"
                LAST_VOICE="$candidate"
                return 0
            fi
        done < <(raw_since_action)
        sleep 0.1
    done
    phrase="$(latest_since_action)"
    [[ -n "$phrase" ]] || phrase="$(last_phrase)"
    record_voice "$label" "$input" "$phrase"
    fail "VoiceOver did not announce '$name' with role ($roles); last phrase: $phrase"
}

wait_voice_text() {
    local label="$1"
    local input="$2"
    local text="$3"
    local deadline=$((SECONDS + VOICE_TIMEOUT))
    local candidate=""
    local timestamp=""
    while (( SECONDS < deadline )); do
        while IFS=$'\t' read -r timestamp candidate; do
            if [[ "$candidate" == *"$text"* ]]; then
                record_voice "$label" "$input" "$candidate"
                LAST_VOICE="$candidate"
                return 0
            fi
        done < <(raw_since_action)
        sleep 0.1
    done
    candidate="$(latest_since_action)"
    [[ -n "$candidate" ]] || candidate="$(last_phrase)"
    record_voice "$label" "$input" "$candidate"
    fail "VoiceOver did not announce text '$text'; last phrase: $candidate"
}

wait_log() {
    local pattern="$1"
    local timeout="${2:-20}"
    local deadline=$((SECONDS + timeout))
    while (( SECONDS < deadline )); do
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

activate_app() {
    local attempt=0
    local front=""
    while (( attempt < 240 )); do
        if "$WCTL" activate "$APP_PID" >/dev/null 2>&1; then
            front="$("$WCTL" frontmost 2>/dev/null |
                sed -n 's/^frontmost=\([0-9][0-9]*\).*/\1/p')"
            if [[ "$front" == "$APP_PID" ]]; then
                printf 'activated pid=%s frontmost=%s\n' "$APP_PID" "$front" \
                    >>"$SCEN_DIR/activation.log"
                return 0
            fi
        fi
        if (( attempt % 4 == 0 )); then
            "$OSASCRIPT" -e \
                "tell application \"System Events\" to set frontmost of first application process whose unix id is $APP_PID to true" \
                >>"$SCEN_DIR/activation.log" 2>&1 || true
        fi
        attempt=$((attempt + 1))
        sleep 0.25
    done
    fail "could not make pid $APP_PID the frontmost application"
}

start_scenario() {
    SCENARIO="overlays"
    TITLE="NaxUI Overlays"
    SCEN_DIR="$OUTDIR/$SCENARIO"
    rm -rf "$SCEN_DIR"
    mkdir -p "$SCEN_DIR"
    LOG="$SCEN_DIR/app.log"
    CONTROL="$SCEN_DIR/controls.txt"
    SPEECH="$SCEN_DIR/voiceover-speech.log"
    VOICE_RAW="$SCEN_DIR/voiceover-phrases.log"
    VOICE_ACTION_LINE=0
    : >"$LOG"
    : >"$CONTROL"
    : >"$VOICE_RAW"
    : >"$SCEN_DIR/activation.log"
    : >"$SCEN_DIR/voice-summary.txt"
    printf 'timestamp\tevent\tinput\tvoiceover_last_phrase\n' >"$SPEECH"

    (
        cd "$SCEN_DIR"
        exec env \
            NAXUI_MACOS_CONTROL_FILE="$CONTROL" \
            NAXUI_OVERLAY_CLOCK_MS="$CLOCK_MS" \
            "$OVERLAY_BIN" >"$LOG" 2>&1
    ) &
    APP_PID=$!
    wait_log "macOS window id=" 20
    COCOA_WINDOW_ID="$(sed -n 's/.*cocoa-window=\([0-9][0-9]*\).*/\1/p' "$LOG" |
        tail -n 1)"
    [[ -n "$COCOA_WINDOW_ID" ]] || fail "app did not report a cocoa window id"
    wait_log "RENDER backend=" 20
    activate_app
    sleep 0.8
    voice_sampler &
    VOICE_SAMPLER_PID=$!
    sleep 0.3
    printf 'window cocoa=%s title=%s\n' "$COCOA_WINDOW_ID" "$TITLE" \
        >>"$SCEN_DIR/activation.log"
}

stop_scenario() {
    if [[ -n "$VOICE_SAMPLER_PID" ]] &&
        kill -0 "$VOICE_SAMPLER_PID" 2>/dev/null; then
        kill "$VOICE_SAMPLER_PID" 2>/dev/null || true
        wait "$VOICE_SAMPLER_PID" 2>/dev/null || true
    fi
    VOICE_SAMPLER_PID=""
    if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
    APP_PID=""
    COCOA_WINDOW_ID=""
}

cleanup() {
    stop_scenario
}

send_key() {
    local code="$1"
    local modifiers="${2:-}"
    local settle="${3:-$KEY_DELAY}"
    local script=""
    local front=""
    front="$("$WCTL" frontmost 2>/dev/null |
        sed -n 's/^frontmost=\([0-9][0-9]*\).*/\1/p')"
    if [[ "$front" != "$APP_PID" ]]; then
        printf 'reactivate before key=%s frontmost=%s\n' \
            "$code" "$front" >>"$SCEN_DIR/activation.log"
        activate_app
    fi
    if [[ -n "$modifiers" ]]; then
        script="tell application \"System Events\" to key code $code using {$modifiers}"
    else
        script="tell application \"System Events\" to key code $code"
    fi
    mark_voice_action
    "$OSASCRIPT" -e "$script" >>"$SCEN_DIR/osascript.log" 2>&1 ||
        fail "System Events key injection failed"
    sleep "$settle"
}

dump_ax() {
    local name="$1"
    "$AX_DUMP" "$APP_PID" "$TITLE" >"$SCEN_DIR/$name.json" \
        2>>"$SCEN_DIR/ax-dump.log" ||
        fail "public AX dump failed for $name"
    [[ -s "$SCEN_DIR/$name.json" ]] ||
        fail "public AX dump is empty for $name"
    python3 "$AX_QUERY" "$SCEN_DIR/$name.json" role-assert AXWindow - ||
        fail "public AX dump has no AXWindow for $name"
}

ax() {
    local dump="$1"
    shift
    python3 "$AX_QUERY" "$SCEN_DIR/$dump.json" "$@"
}

assert_focused() {
    local dump="$1"
    local role="$2"
    local label="$3"
    ax "$dump" focused-assert "$role" "$label"
    ax "$dump" focused-frame-assert
    ax "$dump" focused-count-assert 1
}

shot() {
    local name="$1"
    local path="$SCEN_DIR/$name.png"
    screencapture -x -o -l "$COCOA_WINDOW_ID" "$path" ||
        fail "screencapture failed for $name"
    [[ -s "$path" ]] || fail "empty screenshot: $path"
    [[ "$(stat -f%z "$path")" -gt 10000 ]] ||
        fail "screenshot too small for $name"
}

capture_internal() {
    local label="$1"
    printf 'state %s\n' "$label" >>"$CONTROL"
    wait_log "SMOKE state label=$label" 12
    printf 'a11y %s\n' "$label" >>"$CONTROL"
    wait_log "SMOKE a11y label=$label" 12
}

announcement_count() {
    grep -Fc 'SMOKE announcement text=Draft saved' "$LOG" || true
}

scenario_overlays() {
    local count=0
    [[ -x "$OVERLAY_BIN" ]] ||
        fail "overlay smoke binary is missing or not executable: $OVERLAY_BIN"
    start_scenario

    dump_ax overlay-initial
    ax overlay-initial role-assert AXButton "Open dialog"
    ax overlay-initial role-assert AXButton "Show toast"
    ax overlay-initial count AXGroup "Overlay lab dialog" 0
    ax overlay-initial count AXStaticText "Draft saved" 0
    ax overlay-initial count AXGroup "Popover" 0
    shot overlay-initial
    capture_voice overlay-initial none

    send_key 48 "" 0.05
    wait_voice overlay-tab-dialog Tab "Open dialog" "button|按钮|push button"
    dump_ax overlay-dialog-trigger
    assert_focused overlay-dialog-trigger AXButton "Open dialog"

    send_key 36 "" 0.05
    wait_voice overlay-modal-open Enter "Save dialog" "button|按钮|push button|dialog|对话框"
    dump_ax overlay-modal-open
    assert_focused overlay-modal-open AXButton "Save dialog"
    ax overlay-modal-open role-assert AXGroup "Overlay lab dialog"
    ax overlay-modal-open state-assert AXGroup "Overlay lab dialog" subrole AXDialog
    ax overlay-modal-open state-bool-assert AXGroup "Overlay lab dialog" expanded true
    ax overlay-modal-open role-assert AXButton "Cancel dialog"
    shot overlay-modal-open

    send_key 48 "" 0.05
    wait_voice overlay-modal-cancel Tab "Cancel dialog" "button|按钮|push button"
    dump_ax overlay-modal-cancel
    assert_focused overlay-modal-cancel AXButton "Cancel dialog"

    send_key 53 "" 0.05
    wait_voice overlay-modal-escape Escape "Open dialog" "button|按钮|push button"
    dump_ax overlay-modal-escape
    assert_focused overlay-modal-escape AXButton "Open dialog"
    ax overlay-modal-escape count AXGroup "Overlay lab dialog" 0
    ax overlay-modal-escape count AXButton "Save dialog" 0
    shot overlay-modal-escape

    send_key 48 "" 0.05
    send_key 48 "" 0.05
    send_key 48 "" 0.05
    send_key 48 "" 0.05
    send_key 48 "" 0.05
    wait_voice overlay-tab-popover "Tab x5" "Open menu" "button|按钮|push button"
    dump_ax overlay-popover-trigger
    assert_focused overlay-popover-trigger AXButton "Open menu"

    send_key 36 "" 0.05
    wait_voice overlay-popover-open Enter "Duplicate item" "button|按钮|push button"
    dump_ax overlay-popover-open
    assert_focused overlay-popover-open AXButton "Duplicate item"
    ax overlay-popover-open state-bool-assert AXButton "Open menu" expanded true
    ax overlay-popover-open role-assert AXGroup "Popover"
    ax overlay-popover-open state-assert AXGroup "Popover" subrole AXDialog
    ax overlay-popover-open state-bool-assert AXGroup "Popover" expanded true
    ax overlay-popover-open role-assert AXButton "Close menu"
    shot overlay-popover-open

    send_key 48 "" 0.05
    wait_voice overlay-popover-close-menu Tab "Close menu" "button|按钮|push button"
    dump_ax overlay-popover-close-menu
    assert_focused overlay-popover-close-menu AXButton "Close menu"

    send_key 53 "" 0.05
    wait_voice overlay-popover-escape Escape "Open menu" "button|按钮|push button"
    dump_ax overlay-popover-escape
    assert_focused overlay-popover-escape AXButton "Open menu"
    ax overlay-popover-escape count AXGroup "Popover" 0
    ax overlay-popover-escape count AXButton "Duplicate item" 0
    ax overlay-popover-escape state-bool-assert AXButton "Open menu" expanded false
    shot overlay-popover-escape

    send_key 48 "shift down" 0.05
    send_key 48 "shift down" 0.05
    send_key 48 "shift down" 0.05
    send_key 48 "shift down" 0.05
    wait_voice overlay-tab-toast "Shift-Tab x4" "Show toast" "button|按钮|push button"
    dump_ax overlay-toast-trigger
    assert_focused overlay-toast-trigger AXButton "Show toast"

    send_key 36 "" 0.05
    wait_voice_text overlay-toast-open Enter "Draft saved"
    dump_ax overlay-toast-open
    assert_focused overlay-toast-open AXButton "Show toast"
    ax overlay-toast-open role-assert AXStaticText "Draft saved"
    ax overlay-toast-open role-assert AXButton Dismiss
    count="$(announcement_count)"
    [[ "$count" == 1 ]] ||
        fail "toast opening posted $count announcements, expected 1"
    shot overlay-toast-open
    capture_internal toast-open

    send_key 48 "" 0.05
    send_key 48 "" 0.05
    send_key 48 "" 0.05
    wait_voice overlay-tab-clock "Tab x3" "Test clock +6s" "button|按钮|push button"
    dump_ax overlay-toast-clock
    assert_focused overlay-toast-clock AXButton "Test clock +6s"

    send_key 36 "" 0.05
    dump_ax overlay-toast-timeout
    ax overlay-toast-timeout count AXStaticText "Draft saved" 0
    ax overlay-toast-timeout count AXButton Dismiss 0
    count="$(announcement_count)"
    [[ "$count" == 1 ]] ||
        fail "toast repaint/timeout posted extra announcements: count=$count"
    assert_focused overlay-toast-timeout AXButton "Test clock +6s"
    shot overlay-toast-timeout
    capture_internal toast-timeout

    send_key 48 "shift down" 0.05
    send_key 48 "shift down" 0.05
    send_key 48 "shift down" 0.05
    wait_voice overlay-toast-back "Shift-Tab x3" "Show toast" "button|按钮|push button"
    send_key 36 "" 0.05
    wait_voice_text overlay-toast-reopen Enter "Draft saved"
    dump_ax overlay-toast-reopen
    count="$(announcement_count)"
    [[ "$count" == 2 ]] ||
        fail "second toast episode announcement count=$count, expected 2"

    send_key 48 "" 0.05
    send_key 48 "" 0.05
    send_key 48 "" 0.05
    wait_voice overlay-toast-second-clock "Tab x3" "Test clock +6s" "button|按钮|push button"
    send_key 36 "" 0.05
    dump_ax overlay-toast-timeout-second
    ax overlay-toast-timeout-second count AXStaticText "Draft saved" 0
    ax overlay-toast-timeout-second count AXButton Dismiss 0
    count="$(announcement_count)"
    [[ "$count" == 2 ]] ||
        fail "second toast timeout changed announcement count: count=$count"
    shot overlay-toast-timeout-second

    dump_ax overlay-final
    ax overlay-final count AXGroup "Overlay lab dialog" 0
    ax overlay-final count AXStaticText "Draft saved" 0
    ax overlay-final count AXGroup "Popover" 0
    ax overlay-final focused-count-assert 1
    stop_scenario
    printf 'PASS overlays: stale nodes pruned; modal/popover roles, state, keyboard, VoiceOver speech, and once-only toast announcement captured\n'
}

copy_evidence() {
    local src="$OUTDIR/overlays"
    local file=""
    [[ -d "$src" ]] || fail "overlay scenario output is missing: $src"
    mkdir -p "$EVIDENCE_DIR"
    find "$EVIDENCE_DIR" -maxdepth 1 -type f \
        \( -name '*.json' -o -name '*.png' -o -name '*.log' \
           -o -name '*.txt' \) -delete
    for file in "$src"/*; do
        [[ -e "$file" ]] || continue
        cp -f "$file" "$EVIDENCE_DIR/"
    done
}

write_summary() {
    {
        printf 'host=%s %s\n' "$(sw_vers -productName 2>/dev/null)" \
            "$(sw_vers -productVersion 2>/dev/null)"
        printf 'voiceover=%s\n' "$(pgrep -x VoiceOver || true)"
        printf 'outdir=%s\n' "$OUTDIR"
        printf 'evidence=%s\n' "$EVIDENCE_DIR"
        printf 'keyboard=System Events key code Tab/Shift-Tab/Space/Enter/Escape\n'
        printf 'voice_query=osascript tell VoiceOver get content of last phrase\n'
        printf 'toast_announcements=%s\n' "$(announcement_count)"
        printf '\n== overlays ==\n'
        cat "$OUTDIR/overlays/voiceover-speech.log"
    } >"$OUTDIR/summary.txt"
}

run_check() {
    require_tool uname
    require_tool osascript
    require_tool screencapture
    require_tool xcrun
    require_tool python3
    require_tool pgrep
    printf 'host=%s %s\n' "$(uname -s)" "$(uname -m)"
    printf 'voiceover_running=%s\n' "$(voiceover_running && echo yes || echo no)"
    printf 'overlay_bin=%s exists=%s\n' "$(abspath "$OVERLAY_BIN")" \
        "$([[ -x "$(abspath "$OVERLAY_BIN")" ]] && echo yes || echo no)"
    printf 'STATUS=precheck-only; no app, VoiceOver, or keyboard event was launched.\n'
}

run_live() {
    [[ "$(uname -s)" == "Darwin" ]] || fail "this audit requires a macOS Aqua host"
    require_tool osascript
    require_tool screencapture
    require_tool sips
    require_tool xcrun
    require_tool python3
    require_tool pgrep
    OSASCRIPT="$(command -v osascript)"
    OVERLAY_BIN="$(abspath "$OVERLAY_BIN")"
    if ! voiceover_running; then
        open -a VoiceOver
        sleep 2
    fi
    voiceover_running || fail "VoiceOver is not running"

    mkdir -p "$OUTDIR/tools"
    WCTL="$OUTDIR/tools/macos_window_ctl"
    AX_DUMP="$OUTDIR/tools/macos_ax_dump"
    xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
        "$ROOT/tests/smoke/macos_window_ctl.m" \
        -framework Cocoa -framework CoreGraphics -o "$WCTL"
    xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
        "$ROOT/tests/smoke/macos_ax_dump.m" \
        -framework Foundation -framework ApplicationServices -o "$AX_DUMP"

    scenario_overlays
    write_summary
    copy_evidence
    printf 'PASS: real VoiceOver overlays captured under %s\n' "$OUTDIR"
    printf 'Evidence copy: %s\n' "$EVIDENCE_DIR"
}

MODE="live"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) MODE="check" ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; fail "unknown argument: $1" ;;
    esac
    shift
done

trap cleanup EXIT INT TERM
if [[ "$MODE" == "check" ]]; then
    run_check
else
    run_live
fi
