#!/usr/bin/env bash
# Real-Aqua VoiceOver audit for the macOS public AX control exposure fix.
#
# This script only reports PASS when:
#   - external AXUIElementCopyAttributeValue/Values traverses real controls
#   - VoiceOver's actual last phrase names the focused control and role
#   - keyboard Space activates non-editable controls and preserves text input
#   - public AX never exposes more than one focused control
#
# It never treats the internal NaxUI a11y JSON as a VoiceOver pass.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
COUNTER_BIN="${NAXUI_COUNTER_BIN:-$ROOT/build-macos/native_counter_smoke}"
FORM_BIN="${NAXUI_FORM_BIN:-$ROOT/build-macos/form_widgets_smoke}"
WIDGETS_BIN="${NAXUI_WIDGETS_BIN:-$ROOT/build-macos/widgets_smoke}"
OUTDIR="${NAXUI_AX_FIX_OUTDIR:-$ROOT/build-macos/smoke/voiceover_ax_fix}"
EVIDENCE_DIR="${NAXUI_AX_FIX_EVIDENCE:-$ROOT/docs/evidence/macos-voiceover/$(date +%Y-%m-%d)}"
AX_QUERY="$ROOT/tests/smoke/macos_public_ax_query.py"
KEY_DELAY="${NAXUI_AX_FIX_KEY_DELAY:-0.75}"
VOICE_TIMEOUT="${NAXUI_AX_FIX_VOICE_TIMEOUT:-8}"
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

usage() {
    cat <<'EOF'
Usage: tests/smoke/voiceover_macos_ax_fix.sh [--check]

Default mode runs the real macOS Aqua audit. It requires:
  - a logged-in Aqua desktop
  - VoiceOver running
  - Automation/Accessibility consent already approved by the user
  - native smoke binaries built by scripts/build-native-macos.sh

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

require_bin() {
    local name="$1"
    local path
    path="$(abspath "$2")"
    [[ -x "$path" ]] || fail "$name binary is missing or not executable: $path"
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
    fail "VoiceOver did not announce '$name' with role ($roles) and detail '${detail:-*}'; last phrase: $phrase"
}

wait_voice_sequence() {
    local label="$1"
    local input="$2"
    local name="$3"
    local roles="$4"
    local deadline=$((SECONDS + VOICE_TIMEOUT))
    local saw_name=0
    local saw_role=0
    local name_phrase=""
    local role_phrase=""
    local timestamp=""
    local candidate=""
    local role=""
    local -a alternatives
    IFS='|' read -r -a alternatives <<<"$roles"
    while (( SECONDS < deadline )); do
        while IFS=$'\t' read -r timestamp candidate; do
            [[ -n "$candidate" ]] || continue
            if [[ "$candidate" == *"$name"* ]]; then
                saw_name=1
                name_phrase="$candidate"
            fi
            for role in "${alternatives[@]}"; do
                if [[ "$candidate" == *"$role"* ]]; then
                    saw_role=1
                    role_phrase="$candidate"
                    break
                fi
            done
        done < <(raw_since_action)
        if [[ "$saw_name" == 1 && "$saw_role" == 1 ]]; then
            record_voice "$label" "$input" \
                "name=${name_phrase} | role=${role_phrase}"
            LAST_VOICE="$name_phrase"
            return 0
        fi
        sleep 0.1
    done
    fail "VoiceOver did not announce '$name' and a role ($roles) in the same event sequence; last phrase: $(last_phrase)"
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
    while (( attempt < 24 )); do
        if "$WCTL" activate "$APP_PID" >/dev/null 2>&1; then
            front="$("$WCTL" frontmost 2>/dev/null |
                sed -n 's/^frontmost=\([0-9][0-9]*\).*/\1/p')"
            if [[ "$front" == "$APP_PID" ]]; then
                printf 'activated pid=%s frontmost=%s\n' "$APP_PID" "$front" \
                    >>"$SCEN_DIR/activation.log"
                return 0
            fi
        fi
        attempt=$((attempt + 1))
        sleep 0.25
    done
    fail "could not make pid $APP_PID the frontmost application"
}

start_scenario() {
    local name="$1"
    local bin="$2"
    local title="$3"
    SCENARIO="$name"
    TITLE="$title"
    SCEN_DIR="$OUTDIR/$name"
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
        exec env NAXUI_MACOS_CONTROL_FILE="$CONTROL" "$bin" >"$LOG" 2>&1
    ) &
    APP_PID=$!
    wait_log "macOS window id=" 20
    COCOA_WINDOW_ID="$(sed -n 's/.*cocoa-window=\([0-9][0-9]*\).*/\1/p' "$LOG" |
        tail -n 1)"
    [[ -n "$COCOA_WINDOW_ID" ]] || fail "app did not report a cocoa window id"
    wait_log "RENDER backend=" 20
    activate_app
    sleep 1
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
    local script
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

send_text() {
    local text="$1"
    mark_voice_action
    "$OSASCRIPT" \
        -e "tell application \"System Events\" to keystroke \"$text\"" \
        >>"$SCEN_DIR/osascript.log" 2>&1 ||
        fail "System Events text injection failed"
    sleep 0.4
}

inject_text() {
    local text="$1"
    mark_voice_action
    printf 'type %s\n' "$text" >>"$CONTROL"
    wait_log "SMOKE action=type text=$text" 12
    sleep 0.3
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

write_public_roles() {
    local dump="$1"
    local out="$2"
    ax "$dump" descendants >"$SCEN_DIR/$out"
}

scenario_counter() {
    local before=""
    local after=""
    local i=0
    require_bin counter "$COUNTER_BIN"
    start_scenario counter "$(abspath "$COUNTER_BIN")" "NaxUI Native Counter"

    dump_ax counter-initial
    ax counter-initial role-assert AXButton "+1"
    ax counter-initial role-assert AXButton "Reset"
    ax counter-initial role-assert AXTextField "你的名字"
    ax counter-initial role-assert AXTextArea "备注（支持多行、Ctrl+C/X/V）"
    ax counter-initial role-assert AXCheckBox "已完成"
    ax counter-initial role-assert AXProgressIndicator -
    ax counter-initial count-min AXButton 3
    ax counter-initial count-min AXStaticText 2
    write_public_roles counter-initial public-ax-roles.initial.txt
    shot counter-initial
    capture_voice counter-initial none

    send_key 48 "" 0.05
    wait_voice counter-minus Tab "−1" "button|按钮"
    dump_ax counter-minus
    assert_focused counter-minus AXButton "−1"

    send_key 48 "" 0.05
    wait_voice counter-plus Tab "+1" "button|按钮"
    dump_ax counter-plus
    assert_focused counter-plus AXButton "+1"

    send_key 48 "shift down" 0.05
    wait_voice counter-shift-tab Shift-Tab "−1" "button|按钮"
    dump_ax counter-shift-tab
    assert_focused counter-shift-tab AXButton "−1"

    send_key 48 "" 0.05
    wait_voice counter-plus-again Tab "+1" "button|按钮"
    dump_ax counter-plus-again
    assert_focused counter-plus-again AXButton "+1"
    before="$(ax counter-plus-again numeric-static)"
    [[ -n "$before" ]] || fail "counter numeric value is missing before Space"
    send_key 49 "" 0.05
    capture_voice counter-plus-space Space
    dump_ax counter-plus-space
    after="$(ax counter-plus-space numeric-static)"
    [[ "$after" == "$((before + 1))" ]] ||
        fail "Space on +1 did not increment: $before -> $after"
    assert_focused counter-plus-space AXButton "+1"
    shot counter-plus-space

    send_key 48 "" 0.05
    wait_voice counter-reset Tab "Reset" "button|按钮"
    dump_ax counter-reset
    assert_focused counter-reset AXButton "Reset"
    send_key 36 "" 0.05
    capture_voice counter-reset-enter Enter
    dump_ax counter-reset-enter
    [[ "$(ax counter-reset-enter numeric-static)" == "0" ]] ||
        fail "Enter on Reset did not reset the counter to 0"

    send_key 48 "" 0.05
    wait_voice counter-checkbox Tab "已完成" "checkbox|复选框|勾选"
    dump_ax counter-checkbox
    assert_focused counter-checkbox AXCheckBox "已完成"
    ax counter-checkbox state-bool-assert AXCheckBox "已完成" value false
    send_key 49 "" 0.05
    wait_voice counter-checkbox-space Space "已完成" "已勾选|checked"
    dump_ax counter-checkbox-space
    ax counter-checkbox-space state-bool-assert AXCheckBox "已完成" value true
    assert_focused counter-checkbox-space AXCheckBox "已完成"
    shot counter-checkbox-space
    send_key 36 "" 0.05
    capture_voice counter-checkbox-enter Enter
    dump_ax counter-checkbox-enter
    ax counter-checkbox-enter state-bool-assert AXCheckBox "已完成" value false

    send_key 48 "" 0.05
    wait_voice counter-name Tab "你的名字" "text field|entry|文本栏|输入框|文本元素"
    dump_ax counter-name
    assert_focused counter-name AXTextField "你的名字"
    send_key 49 "" 0.05
    capture_voice counter-name-space Space
    dump_ax counter-name-space
    assert_focused counter-name-space AXTextField "你的名字"
    [[ "$(ax counter-name-space numeric-static)" == "0" ]] ||
        fail "Space in a text field changed the counter"
    ax counter-name-space state-bool-assert AXCheckBox "已完成" value false
    inject_text "ada"
    dump_ax counter-name-typed
    ax counter-name-typed focused-value-contains "ada"

    send_key 48 "" 0.05
    wait_voice counter-notes Tab "备注" "text area|text field|entry|文本|文本栏|输入框|文本元素"
    dump_ax counter-notes
    assert_focused counter-notes AXTextArea "备注（支持多行、Ctrl+C/X/V）"

    for ((i = 0; i < 10; i += 1)); do
        send_key 48
        kill -0 "$APP_PID" 2>/dev/null || fail "app crashed during Tab traversal"
    done
    dump_ax counter-final
    ax counter-final focused-count-assert 1
    write_public_roles counter-final public-ax-roles.final.txt
    shot counter-final
    capture_internal final
    stop_scenario
    printf 'PASS counter: public AX controls, VoiceOver speech, Space/Enter, Shift-Tab, text Space\n'
}

scenario_form() {
    local i=0
    require_bin form "$FORM_BIN"
    start_scenario form "$(abspath "$FORM_BIN")" "NaxUI Form Widgets"

    dump_ax form-initial
    ax form-initial role-assert AXRadioGroup "Plan"
    ax form-initial role-assert AXRadioButton "Alpha"
    ax form-initial role-assert AXRadioButton "Bravo"
    ax form-initial state-bool-assert AXRadioButton "Alpha" selected true
    ax form-initial state-bool-assert AXRadioButton "Bravo" selected false
    ax form-initial role-assert AXCheckBox "Notifications"
    ax form-initial state-assert AXCheckBox "Notifications" subrole AXSwitch
    ax form-initial state-bool-assert AXCheckBox "Notifications" value false
    ax form-initial role-assert AXSlider "Volume"
    ax form-initial state-assert AXSlider "Volume" value 40
    ax form-initial state-assert AXSlider "Volume" min 0
    ax form-initial state-assert AXSlider "Volume" max 100
    ax form-initial role-assert AXComboBox "Fruit"
    ax form-initial state-assert AXComboBox "Fruit" value Apple
    ax form-initial role-assert AXComboBox "Search fruit"
    ax form-initial role-assert AXComboBox "Fruit picks"
    ax form-initial role-assert AXOutline "Files"
    ax form-initial count-min AXRadioButton 4
    ax form-initial count-min AXRow 4
    write_public_roles form-initial public-ax-roles.initial.txt
    shot form-initial
    capture_voice form-initial none

    send_key 48 "" 0.05
    wait_voice form-radio-alpha Tab "Alpha" "radio button|单选|单选按钮"
    dump_ax form-radio-alpha
    assert_focused form-radio-alpha AXRadioButton "Alpha"
    ax form-radio-alpha state-bool-assert AXRadioButton "Alpha" selected true

    send_key 124 "" 0.05
    wait_voice form-radio-bravo Right "Bravo" "radio button|单选|单选按钮"
    dump_ax form-radio-bravo
    assert_focused form-radio-bravo AXRadioButton "Bravo"
    ax form-radio-bravo state-bool-assert AXRadioButton "Bravo" selected true
    ax form-radio-bravo state-bool-assert AXRadioButton "Alpha" selected false
    shot form-radio-bravo

    send_key 48 "" 0.05
    wait_voice form-switch Tab "Notifications" "switch|开关"
    dump_ax form-switch
    assert_focused form-switch AXCheckBox "Notifications"
    ax form-switch state-assert AXCheckBox "Notifications" subrole AXSwitch
    send_key 49 "" 0.05
    wait_voice form-switch-space Space "Notifications" "开 开关|已开启|开启|turned on"
    dump_ax form-switch-space
    ax form-switch-space state-bool-assert AXCheckBox "Notifications" value true
    assert_focused form-switch-space AXCheckBox "Notifications"
    shot form-switch-space
    send_key 36 "" 0.05
    capture_voice form-switch-enter Enter
    dump_ax form-switch-enter
    ax form-switch-enter state-bool-assert AXCheckBox "Notifications" value false

    send_key 48 "" 0.05
    wait_voice form-slider Tab "Volume" "slider|滑块"
    dump_ax form-slider
    assert_focused form-slider AXSlider "Volume"
    ax form-slider state-assert AXSlider "Volume" value 40
    send_key 124 "" 0.05
    wait_voice form-slider-right Right "Volume" "slider|滑块" "45"
    dump_ax form-slider-right
    assert_focused form-slider-right AXSlider "Volume"
    ax form-slider-right state-assert AXSlider "Volume" value 45
    shot form-slider-right

    send_key 48 "" 0.05
    wait_voice form-select Tab "Fruit" "combo box|pop up button|组合框|弹出"
    dump_ax form-select
    assert_focused form-select AXComboBox "Fruit"
    ax form-select state-assert AXComboBox "Fruit" value Apple
    send_key 49 "" 0.2
    wait_voice_sequence form-select-open Space "Apple" \
        "menu item|菜单项|menu|菜单|option|选项"
    dump_ax form-select-open
    ax form-select-open role-assert AXComboBox "Fruit"
    ax form-select-open state-bool-assert AXComboBox "Fruit" expanded true
    ax form-select-open role-assert AXMenu -
    assert_focused form-select-open AXMenuItem "Apple"

    send_key 125 "" 0.2
    wait_voice_sequence form-select-down Down "Banana" \
        "menu item|菜单项|menu|菜单|option|选项"
    dump_ax form-select-down
    assert_focused form-select-down AXMenuItem "Banana"
    send_key 36 "" 0.05
    wait_voice form-select-commit "Space Down Enter" "Banana" "combo box|pop up button|组合框|弹出|menu item|菜单项|menu|菜单|option|选项"
    dump_ax form-select-commit
    assert_focused form-select-commit AXComboBox "Fruit"
    ax form-select-commit state-assert AXComboBox "Fruit" value Banana
    shot form-select-commit

    send_key 48 "" 0.05
    wait_voice form-search Tab "Search fruit" "combo box|pop up button|组合框|弹出"
    dump_ax form-search
    assert_focused form-search AXComboBox "Search fruit"

    send_key 48 "" 0.05
    wait_voice form-multi Tab "Fruit picks" "combo box|pop up button|组合框|弹出"
    dump_ax form-multi
    assert_focused form-multi AXComboBox "Fruit picks"

    send_key 48 "" 0.05
    wait_voice form-tree Tab "Root" "row|表格|大纲|tree"
    dump_ax form-tree
    ax form-tree role-assert AXOutline "Files"
    assert_focused form-tree AXRow "Root"

    for ((i = 0; i < 10; i += 1)); do
        send_key 48
        kill -0 "$APP_PID" 2>/dev/null || fail "app crashed during Tab traversal"
    done
    dump_ax form-final
    ax form-final focused-count-assert 1
    write_public_roles form-final public-ax-roles.final.txt
    shot form-final
    capture_internal final
    stop_scenario
    printf 'PASS form: radio roving focus, switch, slider 40->45, select Apple->Banana, tree\n'
}

scenario_widgets() {
    require_bin widgets "$WIDGETS_BIN"
    start_scenario widgets "$(abspath "$WIDGETS_BIN")" "NaxUI Widgets"

    dump_ax widgets-initial
    ax widgets-initial role-assert AXHeading "NaxUI Widgets"
    ax widgets-initial role-assert AXTabGroup -
    ax widgets-initial role-assert AXRadioButton "Overview"
    ax widgets-initial role-assert AXRadioButton "Details"
    ax widgets-initial state-bool-assert AXRadioButton "Overview" selected true
    ax widgets-initial state-bool-assert AXRadioButton "Details" selected false
    ax widgets-initial role-assert AXTable -
    ax widgets-initial role-assert AXRow -
    ax widgets-initial role-assert AXCell "Ada Lovelace"
    ax widgets-initial role-assert AXCell "Mathematician"
    ax widgets-initial role-assert AXCell "99"
    ax widgets-initial role-assert AXList "10000 rows"
    ax widgets-initial count-min AXRow 12
    ax widgets-initial count-min AXCell 12
    write_public_roles widgets-initial public-ax-roles.initial.txt
    shot widgets-initial
    capture_voice widgets-initial none

    send_key 48 "" 0.05
    wait_voice widgets-tab-overview Tab "Overview" "radio button|单选|tab|标签页"
    dump_ax widgets-tab-overview
    assert_focused widgets-tab-overview AXRadioButton "Overview"
    ax widgets-tab-overview state-bool-assert AXRadioButton "Overview" selected true
    shot widgets-tab-overview

    send_key 124 "" 0.05
    wait_voice widgets-tab-details Right "Details" "radio button|单选|tab|标签页"
    dump_ax widgets-tab-details
    assert_focused widgets-tab-details AXRadioButton "Details"
    ax widgets-tab-details state-bool-assert AXRadioButton "Details" selected true
    ax widgets-tab-details state-bool-assert AXRadioButton "Overview" selected false
    shot widgets-tab-details

    send_key 123 "" 0.05
    wait_voice widgets-tab-back Left "Overview" "radio button|单选|tab|标签页"
    dump_ax widgets-tab-back
    assert_focused widgets-tab-back AXRadioButton "Overview"
    ax widgets-tab-back state-bool-assert AXRadioButton "Overview" selected true

    dump_ax widgets-final
    ax widgets-final focused-count-assert 1
    write_public_roles widgets-final public-ax-roles.final.txt
    shot widgets-final
    capture_internal final
    stop_scenario
    printf 'PASS widgets: public heading/tablist/tab/table/row/cell/list tree; one roving AX focus\n'
}

copy_evidence() {
    local scenario=""
    local src=""
    local dst=""
    local file=""
    mkdir -p "$EVIDENCE_DIR"
    for scenario in counter form widgets; do
        src="$OUTDIR/$scenario"
        dst="$EVIDENCE_DIR/$scenario"
        [[ -d "$src" ]] || continue
        mkdir -p "$dst"
        for file in "$src"/*; do
            [[ -e "$file" ]] || continue
            case "$(basename "$file")" in
                naxui-*.png) continue ;;
            esac
            cp -f "$file" "$dst/"
        done
    done
    if [[ -f "$ROOT/docs/evidence/macos-voiceover/2026-12-08/counter/public-ax.txt" ]]; then
        cp -f "$ROOT/docs/evidence/macos-voiceover/2026-12-08/counter/public-ax.txt" \
            "$EVIDENCE_DIR/before-counter-public-ax.txt"
    fi
}

write_summary() {
    local scenario=""
    {
        printf 'host=%s %s\n' "$(sw_vers -productName 2>/dev/null)" \
            "$(sw_vers -productVersion 2>/dev/null)"
        printf 'voiceover=%s\n' "$(pgrep -x VoiceOver || true)"
        printf 'outdir=%s\n' "$OUTDIR"
        printf 'evidence=%s\n' "$EVIDENCE_DIR"
        printf 'keyboard=System Events key code Tab/Shift-Tab/arrows/Space/Enter\n'
        printf 'voice_query=osascript tell VoiceOver get content of last phrase\n'
        for scenario in counter form widgets; do
            printf '\n== %s ==\n' "$scenario"
            cat "$OUTDIR/$scenario/voiceover-speech.log"
            printf -- '-- public AX roles --\n'
            cat "$OUTDIR/$scenario/public-ax-roles.final.txt"
        done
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
    printf 'counter_bin=%s exists=%s\n' "$(abspath "$COUNTER_BIN")" \
        "$([[ -x "$(abspath "$COUNTER_BIN")" ]] && echo yes || echo no)"
    printf 'form_bin=%s exists=%s\n' "$(abspath "$FORM_BIN")" \
        "$([[ -x "$(abspath "$FORM_BIN")" ]] && echo yes || echo no)"
    printf 'widgets_bin=%s exists=%s\n' "$(abspath "$WIDGETS_BIN")" \
        "$([[ -x "$(abspath "$WIDGETS_BIN")" ]] && echo yes || echo no)"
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

    scenario_counter
    scenario_form
    scenario_widgets

    write_summary
    copy_evidence
    printf 'PASS: real VoiceOver matrix captured under %s\n' "$OUTDIR"
    printf 'Evidence copy: %s\n' "$EVIDENCE_DIR"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) MODE="check" ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; fail "unknown argument: $1" ;;
    esac
    shift
done

trap cleanup EXIT INT TERM
if [[ "${MODE:-live}" == "check" ]]; then
    run_check
else
    run_live
fi
