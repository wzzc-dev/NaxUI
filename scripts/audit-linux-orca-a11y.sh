#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SELF="$ROOT/scripts/audit-linux-orca-a11y.sh"

inner_main() {
    local root="$1"
    local out="$2"
    local prefix="$3"
    local sysroot="$4"
    local helpers="$5"
    local scenario="$6"
    local title="$7"

    export PYTHONPATH="$prefix/usr/lib/python3/dist-packages:$sysroot/usr/lib/python3/dist-packages:/usr/lib/python3/dist-packages"
    export XDG_DATA_DIRS="$prefix/usr/share:$sysroot/usr/share:/usr/share"
    export GSETTINGS_SCHEMA_DIR="$prefix/usr/share/glib-2.0/schemas:$sysroot/usr/share/glib-2.0/schemas:/usr/share/glib-2.0/schemas"
    export GI_TYPELIB_PATH="$prefix/usr/lib/x86_64-linux-gnu/girepository-1.0:$sysroot/usr/lib/x86_64-linux-gnu/girepository-1.0:/usr/lib/x86_64-linux-gnu/girepository-1.0"
    export LD_LIBRARY_PATH="$prefix/usr/lib/x86_64-linux-gnu:$sysroot/usr/lib/x86_64-linux-gnu"
    export PATH="$helpers:$prefix/usr/bin:$PATH"
    export NO_AT_BRIDGE=0
    export HOME="$out/home"
    export XDG_CONFIG_HOME="$out/home/.config"
    export XDG_CACHE_HOME="$out/home/.cache"
    export XDG_RUNTIME_DIR="$out/rt"
    export GSETTINGS_BACKEND=memory
    export ESPEAK_DATA_PATH="$prefix/usr/lib/x86_64-linux-gnu/espeak-ng-data"
    export ALSA_CONFIG_PATH="$out/alsa.conf"
    export SPEECHD_ADDRESS="unix_socket:$out/speechd.sock"
    export SPEECHD_PLUGIN_DIR="$prefix/usr/lib/x86_64-linux-gnu/speech-dispatcher"
    export LANG=C.UTF-8

    mkdir -p "$out/config/modules" "$out/log" "$out/home" "$out/rt" "$out/run"
    chmod 700 "$out/rt"
    cat >"$out/alsa.conf" <<EOF
pcm.null { type null }
pcm.naxfile {
    type file
    slave.pcm "null"
    file "$out/speech.raw"
    format "raw"
}
EOF
    cat >"$out/config/speechd.conf" <<EOF
CommunicationMethod "unix_socket"
SocketPath "$out/speechd.sock"
LogLevel 5
LogDir "$out/log"
AddModule "espeak-ng" "sd_espeak-ng" "modules/espeak-ng.conf"
DefaultModule "espeak-ng"
AudioOutputMethod "alsa"
AudioALSADevice "naxfile"
EOF
    cp "$prefix/etc/speech-dispatcher/modules/espeak-ng.conf" \
        "$out/config/modules/espeak-ng.conf"

    local orca_log="$out/orca-debug.log"
    local speechd_log="$out/log/speech-dispatcher.log"
    local failures="$out/failures.txt"
    local summaries="$out/results.txt"
    local expected_speech="$out/expected-speech.tsv"
    : >"$failures"
    : >"$summaries"
    : >"$expected_speech"
    touch "$orca_log"
    local app_pid=""
    local orca_pid=""
    local speechd_pid=""
    local wm_pid=""

    cleanup_inner() {
        local pid
        for pid in "${app_pid:-}" "${orca_pid:-}" "${speechd_pid:-}" "${wm_pid:-}"; do
            [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
        done
        for pid in "${app_pid:-}" "${orca_pid:-}" "${speechd_pid:-}" "${wm_pid:-}"; do
            [[ -n "$pid" ]] && wait "$pid" 2>/dev/null || true
        done
    }
    trap cleanup_inner EXIT

    stop_process() {
        local pid="$1"
        [[ -z "$pid" ]] && return 0
        kill -TERM "$pid" 2>/dev/null || true
        local attempt=0
        while ((attempt < 60)) && kill -0 "$pid" 2>/dev/null; do
            sleep 0.25
            attempt=$((attempt + 1))
        done
        if kill -0 "$pid" 2>/dev/null; then
            kill -KILL "$pid" 2>/dev/null || true
        fi
        wait "$pid" 2>/dev/null || true
    }

    stop_orca() {
        stop_process "$orca_pid"
        orca_pid=""
    }

    stop_speechd() {
        stop_process "$speechd_pid"
        speechd_pid=""
    }

    record_pass() {
        printf 'PASS\t%s\t%s\n' "$1" "${2:-}" | tee -a "$summaries"
    }

    record_fail() {
        printf 'FAIL\t%s\t%s\n' "$1" "${2:-}" | tee -a "$summaries" "$failures"
    }

    wait_until() {
        local label="$1"
        local timeout="$2"
        shift 2
        local deadline=$((SECONDS + timeout))
        while ((SECONDS < deadline)); do
            if "$@"; then
                return 0
            fi
            sleep 0.25
        done
        echo "timeout: $label" >&2
        return 1
    }

    expect_speech() {
        printf '%s\t%s\n' "$1" "$2" >>"$expected_speech"
    }

    verify_speech() {
        local label
        local expected
        while IFS=$'\t' read -r label expected; do
            if grep -Fq "SPEECH OUTPUT: '$expected" "$orca_log"; then
                record_pass "orca-speech-$label" "$expected"
            else
                record_fail "orca-speech-$label" "missing speech prefix: $expected"
            fi
        done <"$expected_speech"
    }

    verify_announcement() {
        local label="$1"
        local role="$2"
        local name="$3"
        local text="$4"
        if grep -Eq "OBJECT EVENT: object:announcement for \\[$role: '$name'\\] in .*\\(1, 0, $text\\)" \
                "$orca_log"; then
            record_pass "orca-announcement-$label" "$role '$name' = $text"
        else
            record_fail "orca-announcement-$label" \
                "missing runtime ATK notification $role '$name' = $text"
        fi
    }

    probe_focus() {
        local label="$1"
        local expected="${2:-}"
        local mode="${3:-focused}"
        local log="$out/focus-$label.log"
        local args=("$title")
        [[ -n "$expected" ]] && args+=("$expected")
        [[ "$mode" == "focused" ]] && args+=(--focused-only)
        local attempt=0
        while ((attempt < 3)); do
            attempt=$((attempt + 1))
            if python3 "$root/tests/smoke/atspi_focus_probe.py" "${args[@]}" \
                    >"$log" 2>&1; then
                cat "$log"
                record_pass "focus-$label" "${expected:-observed}"
                return 0
            fi
            if ! grep -Eq "atspi_error|Did not receive a reply" "$log" ||
                    ((attempt >= 3)); then
                break
            fi
            sleep 0.5
        done
        cat "$log"
        record_fail "focus-$label" "${expected:-no focused node}"
    }

    snapshot_json() {
        local label="$1"
        local expected="${2:-}"
        local json="$out/a11y-$label.json"
        local text="$out/a11y-$label.txt"
        if ! "$helpers/x11_ctl" a11y "$title" >"$json" 2>"$out/a11y-$label.err"; then
            record_fail "a11y-$label" "window property missing"
            return 0
        fi
        local args=("$json")
        [[ -n "$expected" ]] && args+=("$expected")
        if python3 "$root/tests/smoke/a11y_json_probe.py" "${args[@]}" \
                >"$text" 2>&1; then
            cat "$text"
            record_pass "a11y-$label" "${expected:-snapshot}"
        else
            cat "$text"
            record_fail "a11y-$label" "${expected:-snapshot failed}"
        fi
    }

    json_has_label() {
        local json="$1"
        local wanted="$2"
        python3 - "$json" "$wanted" <<'PY'
import json
import sys

def walk(node):
    yield node
    for child in node.get("children", []):
        yield from walk(child)

with open(sys.argv[1], encoding="utf-8") as handle:
    root = json.load(handle)
sys.exit(0 if any(node.get("label") == sys.argv[2] for node in walk(root)) else 1)
PY
    }

    json_status_contains() {
        local json="$1"
        local wanted="$2"
        python3 - "$json" "$wanted" <<'PY'
import json
import sys

def walk(node):
    yield node
    for child in node.get("children", []):
        yield from walk(child)

with open(sys.argv[1], encoding="utf-8") as handle:
    root = json.load(handle)
for node in walk(root):
    label = str(node.get("label", ""))
    if label.startswith("state ") and sys.argv[2] in label:
        raise SystemExit(0)
raise SystemExit(1)
PY
    }

    text_has() {
        local file="$1"
        local wanted="$2"
        grep -Fq "$wanted" "$file"
    }

    send_keys() {
        if ! "$helpers/x11_input" focus "$title" "$@" \
                >"$out/x11-input.log" 2>>"$out/x11-input.err"; then
            record_fail "x11-input" "could not deliver: $*"
        fi
    }

    capture_screen() {
        if "$helpers/x11_capture" "$title" "$out/screenshot.png" \
                >"$out/capture.log" 2>&1; then
            cat "$out/capture.log"
            record_pass "screenshot" "$out/screenshot.png"
        else
            cat "$out/capture.log"
            record_fail "screenshot" "X11 capture failed"
        fi
    }

    openbox --sm-disable >"$out/openbox.log" 2>&1 &
    wm_pid=$!
    sleep 1.5

    "$prefix/usr/bin/speech-dispatcher" -s -l 5 \
        -m "$prefix/usr/lib/speech-dispatcher-modules" \
        -C "$out/config" -S "$out/speechd.sock" -L "$out/log" \
        -P "$out/pid" >"$out/speechd.out" 2>&1 &
    speechd_pid=$!
    if ! wait_until "speech-dispatcher socket" 15 test -S "$out/speechd.sock"; then
        tail -80 "$out/speechd.out" >&2
        return 1
    fi
    sleep 0.5

    python3 "$prefix/usr/bin/orca" --debug --debug-file "$orca_log" \
        >"$out/orca.out" 2>"$out/orca.err" &
    orca_pid=$!
    if ! wait_until "Orca debug log" 20 test -s "$orca_log"; then
        cat "$out/orca.err" >&2
        cat "$out/orca.out" >&2
        return 1
    fi
    expect_speech "startup" "Screen reader on."
    sleep 8

    cd "$out/run"
    NAXUI_NATIVE=gtk "$helpers/$scenario-app" >"$out/app.log" 2>&1 &
    app_pid=$!
    local window=""
    if ! wait_until "window $title" 20 \
            bash -c '[[ -n "$("$1" find "$2" 2>/dev/null || true)" ]]' \
            bash "$helpers/x11_ctl" "$title"; then
        cat "$out/app.log" >&2
        return 1
    fi
    window="$("$helpers/x11_ctl" find "$title")"
    echo "window=$window"
    sleep 2

    if ! "$helpers/x11_input" focus "$title" >"$out/focus-window.log" 2>&1; then
        record_fail "focus-window" "XSetInputFocus failed"
    fi
    sleep 0.8

    case "$scenario" in
        counter)
            expect_speech "frame" "NaxUI Native Counter frame."
            probe_focus initial "" full
            local name
            local index=0
            for name in "−1" "+1" "Reset"; do
                index=$((index + 1))
                send_keys tab
                probe_focus "tab$index" "$name" focused
                expect_speech "tab$index" "$name push button."
            done

            snapshot_json reset-before
            if json_has_label "$out/a11y-reset-before.json" "12"; then
                record_pass "counter-initial-value" "12"
            else
                record_fail "counter-initial-value" "expected label 12"
            fi
            send_keys space
            sleep 1
            snapshot_json reset-after-space
            if json_has_label "$out/a11y-reset-after-space.json" "0"; then
                record_pass "counter-reset-space" "label 12 -> 0"
            else
                record_fail "counter-reset-space" "Space did not reset counter to 0"
                send_keys enter
                sleep 1
                snapshot_json reset-after-enter
                if json_has_label "$out/a11y-reset-after-enter.json" "0"; then
                    record_pass "counter-reset-enter" "label 12 -> 0"
                else
                    record_fail "counter-reset-enter" "Enter did not reset counter to 0"
                fi
            fi

            send_keys tab
            probe_focus checkbox "已完成" focused
            expect_speech "checkbox" "已完成 check box not checked."
            snapshot_json checkbox-before
            send_keys space
            sleep 1
            snapshot_json checkbox-after-space
            if text_has "$out/a11y-checkbox-after-space.txt" "checked:True"; then
                record_pass "counter-checkbox-space" "checked false -> true"
            else
                record_fail "counter-checkbox-space" "Space did not toggle checkbox"
                send_keys enter
                sleep 1
                snapshot_json checkbox-after-enter
                if text_has "$out/a11y-checkbox-after-enter.txt" "checked:True"; then
                    record_pass "counter-checkbox-enter" "checked false -> true"
                else
                    record_fail "counter-checkbox-enter" "Enter did not toggle checkbox"
                fi
            fi

            send_keys tab
            probe_focus entry "你的名字" focused
            expect_speech "entry" "你的名字 entry."
            send_keys a d a
            sleep 1
            snapshot_json entry-value "你的名字"
            if text_has "$out/a11y-entry-value.txt" "value='ada'"; then
                record_pass "counter-entry-input" "value=ada"
            else
                record_fail "counter-entry-input" "expected entry value ada"
            fi

            send_keys tab
            probe_focus multiline "备注（支持多行、Ctrl+C/X/V）" focused
            expect_speech "multiline" "备注（支持多行、Ctrl+C/X/V） entry."
            send_keys h i
            sleep 1
            snapshot_json multiline-value "备注（支持多行、Ctrl+C/X/V）"
            if text_has "$out/a11y-multiline-value.txt" "value='hi'"; then
                record_pass "counter-multiline-input" "value=hi"
            else
                record_fail "counter-multiline-input" "expected multiline value hi"
            fi
            ;;

        form)
            probe_focus initial "" full
            local expected
            local index=0
            for expected in Alpha Notifications Volume Fruit "Search fruit" "Fruit picks" Root "Leaf A" "Leaf B" Alpha; do
                index=$((index + 1))
                send_keys tab
                probe_focus "tab$index" "$expected" focused
            done
            expect_speech "radio-selected" "selected radio button"
            expect_speech "switch" "Notifications toggle button not pressed."
            expect_speech "slider" "Volume slider 40."
            expect_speech "select" "Fruit combo box."
            expect_speech "search-select" "Search fruit combo box."
            expect_speech "multi-select" "Fruit picks combo box."
            expect_speech "tree" "Files tree"
            expect_speech "tree-root" "Root."
            expect_speech "tree-root-state" "expanded."
            expect_speech "tree-leaf" "Leaf A."
            expect_speech "tree-leaf-state" "collapsed."

            snapshot_json radio-alpha
            if text_has "$out/a11y-radio-alpha.txt" "checked:True"; then
                record_pass "form-radio-initial-state" "Alpha checked"
            else
                record_fail "form-radio-initial-state" "Alpha was not checked"
            fi
            send_keys right
            sleep 1
            probe_focus radio-bravo Bravo focused
            snapshot_json radio-bravo
            if json_status_contains "$out/a11y-radio-bravo.json" "radio=1"; then
                record_pass "form-radio-arrow-right" "Alpha -> Bravo selected"
            else
                record_fail "form-radio-arrow-right" "Right did not select Bravo"
            fi
            expect_speech "radio-bravo" "Bravo."

            send_keys right
            sleep 1
            probe_focus radio-charlie Charlie focused
            snapshot_json radio-charlie
            if json_status_contains "$out/a11y-radio-charlie.json" "radio=2"; then
                record_pass "form-radio-arrow-right-again" "Bravo -> Charlie selected"
            else
                record_fail "form-radio-arrow-right-again" "Right did not select Charlie"
            fi
            expect_speech "radio-charlie" "Charlie."

            send_keys tab
            sleep 1
            probe_focus switch Notifications focused
            snapshot_json switch-before
            send_keys space
            sleep 1
            snapshot_json switch-space
            if json_status_contains "$out/a11y-switch-space.json" "switch=on"; then
                record_pass "form-switch-space" "switch on"
            else
                record_fail "form-switch-space" "Space did not toggle switch on"
                send_keys enter
                sleep 1
                snapshot_json switch-enter
                if json_status_contains "$out/a11y-switch-enter.json" "switch=on"; then
                    record_pass "form-switch-enter" "switch on"
                    expect_speech "switch-on" "pressed"
                else
                    record_fail "form-switch-enter" "Enter did not toggle switch on"
                fi
            fi

            send_keys tab
            sleep 1
            probe_focus slider Volume focused
            snapshot_json slider-before
            send_keys right
            sleep 1
            snapshot_json slider-right
            if json_status_contains "$out/a11y-slider-right.json" "slider=45" &&
                    text_has "$out/a11y-slider-right.txt" "value='45'"; then
                record_pass "form-slider-right" "40 -> 45"
            else
                record_fail "form-slider-right" "Right did not move slider from 40 to 45"
            fi
            expect_speech "slider-value-change" "45"
            # Orca announces the slider label and starting value on focus,
            # then only the changed numeric value while adjusting. Requiring
            # the full "Volume slider 45." phrase would test an interaction
            # pattern Orca does not use for native range widgets.

            send_keys tab
            sleep 1
            probe_focus select Fruit focused
            snapshot_json select-before
            send_keys enter
            sleep 1
            send_keys down enter
            sleep 1
            snapshot_json select-banana Fruit
            if json_status_contains "$out/a11y-select-banana.json" "select=Banana" &&
                    text_has "$out/a11y-select-banana.txt" "value='Banana'"; then
                record_pass "form-select-keyboard" "Apple -> Banana"
            else
                record_fail "form-select-keyboard" "Enter/Down/Enter did not select Banana"
            fi
            expect_speech "select-banana" "Banana"

            send_keys tab
            sleep 1
            probe_focus search-select "Search fruit" focused
            send_keys enter
            sleep 1
            send_keys b a n
            sleep 1
            send_keys enter
            sleep 1
            snapshot_json search-banana "Search fruit"
            if json_status_contains "$out/a11y-search-banana.json" "search=Banana" &&
                    text_has "$out/a11y-search-banana.txt" "value='Banana'"; then
                record_pass "form-search-select-keyboard" "Apple -> Banana"
            else
                record_fail "form-search-select-keyboard" "search Enter/ban/Enter did not select Banana"
            fi

            send_keys tab
            sleep 1
            probe_focus multi-select "Fruit picks" focused
            send_keys enter
            sleep 1
            send_keys down
            sleep 1
            send_keys space
            sleep 1
            send_keys enter
            sleep 1
            snapshot_json multi-banana "Fruit picks"
            if json_status_contains "$out/a11y-multi-banana.json" "multi=0,1,2"; then
                record_pass "form-multi-select-keyboard" "0,2 -> 0,1,2"
            else
                record_fail "form-multi-select-keyboard" "multi select did not toggle Banana"
            fi
            expect_speech "multi-value-change" "3 selected"

            send_keys tab
            sleep 1
            probe_focus tree-root Root focused
            send_keys down
            sleep 1
            probe_focus tree-leaf-a-selected "Leaf A" focused
            snapshot_json tree-leaf-a-selected "Leaf A"
            if text_has "$out/a11y-tree-leaf-a-selected.txt" "selected:True"; then
                record_pass "form-tree-down" "Root -> Leaf A selected"
            else
                record_fail "form-tree-down" "Down did not select Leaf A"
            fi
            ;;

        overlay)
            probe_focus initial "" full
            if text_has "$out/focus-initial.log" "name='Overlay lab dialog'"; then
                record_fail "overlay-hidden-dialog" "closed dialog remains in AT-SPI tree"
            else
                record_pass "overlay-hidden-dialog" "not exposed"
            fi
            if text_has "$out/focus-initial.log" "name='Draft saved'"; then
                record_fail "overlay-hidden-toast" "closed toast remains in AT-SPI tree"
            else
                record_pass "overlay-hidden-toast" "not exposed"
            fi
            if text_has "$out/focus-initial.log" "role='unknown' name='Popover'"; then
                record_fail "overlay-popover-role" "Popover maps to ATK_ROLE_UNKNOWN"
            else
                record_pass "overlay-popover-role" "popover role mapped"
            fi

            send_keys tab
            probe_focus open-dialog "Open dialog" focused
            expect_speech "open-dialog" "Open dialog push button."
            send_keys tab
            probe_focus show-toast "Show toast" focused
            expect_speech "show-toast" "Show toast push button."
            send_keys tab
            probe_focus burst-toasts "Burst 4 toasts" focused
            expect_speech "burst-toasts" "Burst 4 toasts push button."
            send_keys tab
            probe_focus toggle-queue "Toggle queue" focused
            expect_speech "toggle-queue" "Toggle queue push button."
            send_keys tab
            probe_focus open-menu "Open menu" focused
            expect_speech "open-menu" "Open menu push button."
            send_keys tab
            probe_focus scrolled-menu "Scrolled menu" focused
            send_keys tab
            probe_focus edge-menu "Edge menu" focused
            send_keys tab
            probe_focus wrap-open-dialog "Open dialog" focused

            send_keys enter
            sleep 2
            snapshot_json dialog-open
            probe_focus dialog-open-focused "" focused
            if json_status_contains "$out/a11y-dialog-open.json" "modal=open"; then
                record_pass "overlay-dialog-open" "modal=open"
            else
                record_fail "overlay-dialog-open" "Enter did not open dialog"
            fi
            if grep -Fq "focused_count=1" "$out/focus-dialog-open-focused.log"; then
                record_pass "overlay-dialog-focus" "focus moved into dialog"
            else
                record_fail "overlay-dialog-focus" "focus did not move into dialog"
            fi
            expect_speech "dialog-save" "Save dialog push button."
            send_keys tab
            sleep 1
            probe_focus dialog-cancel "Cancel dialog" focused
            expect_speech "dialog-cancel" "Cancel dialog push button."
            # Orca may still be draining the dialog's queued speech when the
            # probe sees the AT-SPI focus change. Keep the dialog open long
            # enough for the queued focus event to be spoken before Escape
            # supersedes it.
            sleep 4
            send_keys escape
            sleep 2
            probe_focus dialog-escape "Open dialog" focused
            snapshot_json dialog-escape
            if json_status_contains "$out/a11y-dialog-escape.json" "modal=closed"; then
                record_pass "overlay-dialog-escape" "Escape closed dialog and restored focus"
            else
                record_fail "overlay-dialog-escape" "Escape did not close dialog"
            fi

            send_keys tab
            sleep 1
            probe_focus show-toast-after-dialog "Show toast" focused
            send_keys enter
            sleep 2
            snapshot_json toast-open
            if json_status_contains "$out/a11y-toast-open.json" "toast=open"; then
                record_pass "overlay-toast-open" "toast=open"
            else
                record_fail "overlay-toast-open" "Enter did not open toast"
            fi
            expect_speech "toast-announcement" "Draft saved"
            ;;

        widgets)
            if timeout 90 python3 "$root/tests/smoke/atspi_focus_probe.py" \
                    "$title" >"$out/focus-initial.log" 2>&1; then
                cat "$out/focus-initial.log"
                record_pass "focus-initial" "tree captured"
            else
                cat "$out/focus-initial.log"
                record_fail "focus-initial" "AT-SPI tree probe timed out or failed"
            fi
            expect_speech "widgets-frame" "NaxUI Widgets frame."
            send_keys tab
            if timeout 45 python3 "$root/tests/smoke/atspi_focus_probe.py" \
                    "$title" --focused-only >"$out/focus-tab1.log" 2>&1; then
                cat "$out/focus-tab1.log"
                if grep -Fq "focused_count=1" "$out/focus-tab1.log"; then
                    record_pass "widgets-tab" "focused control reached"
                else
                    record_fail "widgets-tab" "Tab did not set AT-SPI focus"
                fi
            else
                cat "$out/focus-tab1.log"
                record_fail "widgets-tab" "AT-SPI focus probe timed out or failed"
            fi
            if ! text_has "$out/focus-initial.log" "role='frame' name='NaxUI Widgets'"; then
                record_fail "widgets-roles" "AT-SPI tree dump was incomplete"
            elif text_has "$out/focus-initial.log" "role='unknown' name='tablist'"; then
                record_fail "widgets-roles" "tablist/table/list nodes map to ATK_ROLE_UNKNOWN"
            else
                record_pass "widgets-roles" "semantic roles mapped"
            fi
            ;;
    esac

    capture_screen
    sleep 10
    stop_orca
    verify_speech
    if [[ "$scenario" == "form" ]]; then
        # Speech-prefix checks alone can accidentally match a later focus
        # utterance. Assert the actual ATK notification events that carry the
        # combo box value changes.
        verify_announcement "select-banana" "combo box" "Fruit" "Banana"
        verify_announcement "multi-value-change" "combo box" "Fruit picks" "3 selected"
    fi
    stop_speechd
    rg -n "SPEECH OUTPUT|Locus of focus|AXObject:|window:activate|object:state-changed:focused" \
        "$orca_log" >"$out/orca-events.log" || true
    rg "SPEECH OUTPUT:" "$orca_log" >"$out/orca-speech.log" || true
    rg -n "Sending .* samples to audio|Sent to audio" "$speechd_log" \
        >"$out/speechd-audio.log" || true

    if [[ -s "$out/speech.raw" ]]; then
        python3 - "$out/speech.raw" "$out/speech.wav" >"$out/audio-stats.txt" <<'PY'
import array
import sys
import wave

raw_path, wav_path = sys.argv[1], sys.argv[2]
with open(raw_path, "rb") as handle:
    data = handle.read()
samples = array.array("h")
samples.frombytes(data)
with wave.open(wav_path, "wb") as output:
    output.setnchannels(1)
    output.setsampwidth(2)
    output.setframerate(22050)
    output.writeframes(data)
nonzero = sum(1 for sample in samples if sample != 0)
print(
    "samples=%d duration=%.3fs min=%d max=%d nonzero=%d"
    % (len(samples), len(samples) / 22050.0, min(samples), max(samples), nonzero)
)
PY
        cat "$out/audio-stats.txt"
        if grep -q "nonzero=0$" "$out/audio-stats.txt"; then
            record_fail "speech-audio" "audio sink contains only silence"
        else
            record_pass "speech-audio" "$out/speech.wav"
        fi
    else
        record_fail "speech-audio" "speech.raw was not produced"
    fi
    if [[ -s "$out/orca-speech.log" ]]; then
        record_pass "orca-speech-log" "$out/orca-speech.log"
    else
        record_fail "orca-speech-log" "no SPEECH OUTPUT lines"
    fi

    local failure_count
    failure_count="$(wc -l <"$failures" | tr -d ' ')"
    if [[ "$failure_count" == "0" ]]; then
        echo "orca-a11y: status=pass scenario=$scenario evidence=$out"
    else
        echo "orca-a11y: status=partial scenario=$scenario failures=$failure_count evidence=$out"
    fi
    cat "$summaries"
    cat "$failures"
    return 0
}

if [[ "${1:-}" == "--inner" ]]; then
    shift
    inner_main "$@"
    exit $?
fi

source "$ROOT/scripts/lib.sh"
naxui_init_linux_build

ARTIFACT_DIR="${NAXUI_ORCA_ARTIFACT_DIR:-$ROOT/test-results/orca-a11y}"
SCENARIOS="${NAXUI_ORCA_SCENARIOS:-counter,form,overlay}"
PREFIX="${NAXUI_ORCA_PREFIX:-/}"
SYSROOT="${NAXUI_ORCA_SYSROOT:-$PREFIX}"
BUILD="$(mktemp -d "${TMPDIR:-/tmp}/naxui-orca-build.XXXXXX")"
IFS=',' read -r -a SCENARIO_LIST <<<"$SCENARIOS"

cleanup_outer() {
    rm -rf "$BUILD"
}
trap cleanup_outer EXIT

for command in xvfb-run dbus-run-session openbox gcc python3 pkg-config rg; do
    if ! command -v "$command" >/dev/null 2>&1; then
        echo "error: $command is required for the Orca audit" >&2
        exit 2
    fi
done
if command -v pgrep >/dev/null 2>&1 &&
        pgrep -u "$(id -u)" -x orca >/dev/null 2>&1; then
    echo "error: another Orca process is already running for this user" >&2
    echo "       Orca checks pgrep globally; stop other Orca instances before auditing" >&2
    exit 2
fi
if [[ ! -x "$PREFIX/usr/bin/orca" && ! -x /usr/bin/orca ]]; then
    echo "error: Orca was not found under $PREFIX or /usr/bin" >&2
    echo "       prepare a rootless prefix and set NAXUI_ORCA_PREFIX/NAXUI_ORCA_SYSROOT" >&2
    echo "       see docs/a11y-audit.md for the verified Ubuntu 24.04 recipe" >&2
    exit 2
fi
if [[ ! -x "$PREFIX/usr/bin/speech-dispatcher" &&
      ! -x /usr/bin/speech-dispatcher ]]; then
    echo "error: speech-dispatcher was not found under $PREFIX or /usr/bin" >&2
    exit 2
fi
SPEECH_MODULES="$PREFIX/usr/lib/speech-dispatcher-modules"
if [[ ! -x "$SPEECH_MODULES/sd_espeak-ng" ]]; then
    echo "error: the speech-dispatcher espeak-ng module is missing" >&2
    echo "       expected $SPEECH_MODULES/sd_espeak-ng" >&2
    exit 2
fi
if [[ ! -d "$PREFIX/usr/lib/x86_64-linux-gnu/espeak-ng-data" ]]; then
    echo "error: espeak-ng-data is missing under $PREFIX" >&2
    exit 2
fi

TOOLBIN="$BUILD/toolbin"
mkdir -p "$TOOLBIN"
PKG_CONFIG_PATH_EXTRA=""
if ! pkg-config --exists gtk+-3.0 atk 2>/dev/null; then
    PKG_CONFIG_ROOT="$SYSROOT/usr/lib/x86_64-linux-gnu/pkgconfig"
    if [[ ! -f "$PKG_CONFIG_ROOT/gtk+-3.0.pc" ]]; then
        echo "error: GTK3/ATK development metadata is missing" >&2
        echo "       set NAXUI_ORCA_SYSROOT to a rootless extraction with libgtk-3-dev" >&2
        exit 2
    fi
    cat >"$TOOLBIN/pkg-config" <<EOF
#!/usr/bin/env bash
export PKG_CONFIG_PATH="$PKG_CONFIG_ROOT:\${PKG_CONFIG_PATH:-}"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
exec /usr/bin/pkg-config "\$@"
EOF
    chmod +x "$TOOLBIN/pkg-config"
    PKG_CONFIG_PATH_EXTRA="$TOOLBIN:"
fi
if ! PATH="$PKG_CONFIG_PATH_EXTRA$PATH" pkg-config --exists gtk+-3.0 atk 2>/dev/null; then
    echo "error: GTK3/ATK development metadata is still unavailable" >&2
    exit 2
fi

mkdir -p "$ARTIFACT_DIR"
ARTIFACT_DIR="$(cd "$ARTIFACT_DIR" && pwd)"

echo "building native audit binaries under $BUILD"
declare -A SOURCE_FOR_SCENARIO=(
    [counter]="examples/native_counter/native_counter.n"
    [form]="examples/form_widgets/form_widgets.n"
    [overlay]="examples/overlays/overlays.n"
    [widgets]="examples/widgets/widgets.n"
)
for scenario in "${SCENARIO_LIST[@]}"; do
    source_file="${SOURCE_FOR_SCENARIO[$scenario]:-}"
    if [[ -z "$source_file" ]]; then
        echo "error: unknown scenario $scenario" >&2
        exit 2
    fi
    PATH="$PKG_CONFIG_PATH_EXTRA$PATH" \
    NAXUI_LINUX_MULTIWINDOW_OUTPUT="$BUILD/multiwindow" \
        "$ROOT/scripts/build-native.sh" "$ROOT/$source_file" \
        "$BUILD/$scenario-app"
done

gcc -O2 -Wall -Wextra -o "$BUILD/x11_ctl" \
    "$ROOT/tests/smoke/x11_ctl.c" -lX11
gcc -O2 -Wall -Wextra -o "$BUILD/x11_capture" \
    "$ROOT/tests/smoke/x11_capture.c" -lX11 -lpng
gcc -O2 -Wall -Wextra -o "$BUILD/x11_input" \
    "$ROOT/tests/smoke/x11_input.c" -lX11 -lXtst

for scenario in "${SCENARIO_LIST[@]}"; do
    if ! nm "$BUILD/$scenario-app" 2>/dev/null |
            grep -F "nax_gtk_set_a11y_json" >/dev/null; then
        echo "error: $scenario-app was built without the GTK/AT-SPI bridge" >&2
        exit 1
    fi
done

for scenario in "${SCENARIO_LIST[@]}"; do
    case "$scenario" in
        counter) title="NaxUI Native Counter" ;;
        form) title="NaxUI Form Widgets" ;;
        overlay) title="NaxUI Overlays" ;;
        widgets) title="NaxUI Widgets" ;;
        *)
            echo "error: unknown scenario $scenario" >&2
            exit 2
            ;;
    esac
    out="$ARTIFACT_DIR/$scenario"
    rm -rf "$out"
    mkdir -p "$out"
    echo "== Orca audit: $scenario =="
    xvfb-run -a -s "-screen 0 1280x1024x24" \
        dbus-run-session -- \
        bash "$SELF" --inner "$ROOT" "$out" "$PREFIX" "$SYSROOT" \
        "$BUILD" "$scenario" "$title" \
        2>&1 | tee "$out/outer.log"
done

echo "orca-a11y: evidence=$ARTIFACT_DIR"
