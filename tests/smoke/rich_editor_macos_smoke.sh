#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/rich_editor_smoke}"
if [[ "$BIN" != /* ]]; then
    BIN="$ROOT/$BIN"
fi
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/rich_editor}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Rich Editor}"
SCREENSHOT="${NAXUI_RICH_EDITOR_SCREENSHOT:-$ROOT/docs/screenshots/readme/native-rich-editor.png}"
INITIAL_W=640
INITIAL_H=720
INITIAL_TEXT="Hello bold and italic plus primary text."
EXPECTED_AFTER_IME="Hi
世界日本"
PASTE_TEXT="PASTE <b>x</b> & 世界"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS rich-editor smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: rich-editor smoke binary not found at $BIN" >&2
    echo "       build examples/rich_editor/native.n with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
    exit 2
fi
for tool in screencapture sips xcrun python3 pbcopy pbpaste; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS rich-editor smoke test" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR" "$(dirname "$SCREENSHOT")"
CONTROL="$OUTDIR/controls.txt"
LOG="$OUTDIR/app.log"
WCTL="$OUTDIR/macos_window_ctl"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
A11Y_QUERY="$ROOT/tests/smoke/macos_a11y_query.py"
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

state_field() {
    sed -n "s/.*$1=\\([^ ]*\\).*/\\1/p" <<<"$2"
}

state_after() {
    local label="$1"
    control "state $label"
    wait_log "SMOKE state label=$label"
    grep -F "SMOKE state label=$label" "$LOG" | tail -n 1
}

a11y_json() {
    sed -n "s/^SMOKE a11y label=$1 json=//p" "$LOG" | tail -n 1
}

a11y_after() {
    local label="$1"
    control "a11y $label"
    wait_log "SMOKE a11y label=$label"
    a11y_json "$label"
}

native_after() {
    local label="$1"
    control "a11y-native $label"
    wait_log "SMOKE a11y-native label=$label"
}

native_editor_line() {
    grep -F "role=AXTextArea label=Rich message" "$LOG" | tail -n 1 || true
}

node_field() {
    local key="$1"
    local json="$2"
    printf '%s' "$json" |
        "$PYTHON" "$A11Y_QUERY" node-field textbox "Rich message" "$key"
}

state_value() {
    local key="$1"
    local json="$2"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" field "$key"
}

expect_eq() {
    local actual="$1"
    local expected="$2"
    local label="$3"
    if [[ "$actual" != "$expected" ]]; then
        fail "$label actual=[$actual] expected=[$expected]"
    fi
}

expect_state() {
    local key="$1"
    local expected="$2"
    local json="$3"
    local actual
    actual="$(state_value "$key" "$json"; printf x)"
    actual="${actual%x}"
    actual="${actual%$'\n'}"
    expect_eq "$actual" "$expected" "state $key"
}

expect_editor() {
    local key="$1"
    local expected="$2"
    local json="$3"
    local actual
    actual="$(node_field "$key" "$json"; printf x)"
    actual="${actual%x}"
    actual="${actual%$'\n'}"
    expect_eq "$actual" "$expected" "editor $key"
}

expect_native_sel() {
    local label="$1"
    local expected_start="$2"
    local expected_length="$3"
    local line
    local actual_start
    local actual_length
    native_after "$label"
    line="$(native_editor_line)"
    if [[ -z "$line" ]]; then
        fail "native accessibility tree has no AXTextArea labelled Rich message"
    fi
    actual_start="$(sed -n 's/.* sel=\([0-9][0-9]*\),\([0-9][0-9]*\).*/\1/p' <<<"$line")"
    actual_length="$(sed -n 's/.* sel=\([0-9][0-9]*\),\([0-9][0-9]*\).*/\2/p' <<<"$line")"
    expect_eq "$actual_start" "$expected_start" "native selection start ($label)"
    expect_eq "$actual_length" "$expected_length" "native selection length ($label)"
}

bounds_of() {
    local role="$1"
    local label="$2"
    local json="$3"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" bounds "$role" "$label"
}

click_at() {
    local x="$1"
    local y="$2"
    control "click $x $y"
    wait_log "SMOKE action=click x=$x y=$y"
    sleep 0.3
}

click_node() {
    local role="$1"
    local label="$2"
    local json="$3"
    local x
    local y
    local w
    local h
    read -r x y w h <<<"$(bounds_of "$role" "$label" "$json")"
    if [[ -z "$x" || "$w" -le 0 || "$h" -le 0 ]]; then
        fail "missing usable bounds for $role $label: $x $y $w $h"
    fi
    click_at "$((x + w / 2))" "$((y + h / 2))"
}

press_key() {
    local name="$1"
    control "key $name"
    wait_log "SMOKE action=key name=$name"
    sleep 0.25
}

type_exact() {
    local text="$1"
    control "type-exact $text"
    wait_log "SMOKE action=type-exact text=$text"
    sleep 0.3
}

ime_mark() {
    local text="$1"
    control "ime-mark $text"
    wait_log "SMOKE ime-state event=mark active=1"
    sleep 0.2
}

ime_commit() {
    local text="$1"
    control "ime-commit $text"
    wait_log "SMOKE ime-state event=commit active=0"
    sleep 0.3
}

drag_between() {
    local x1="$1"
    local y1="$2"
    local x2="$3"
    local y2="$4"
    control "drag $x1 $y1 $x2 $y2"
    wait_log "SMOKE action=drag x1=$x1 y1=$y1 x2=$x2 y2=$y2"
    sleep 0.4
}

shot() {
    local name="$1"
    local png="$OUTDIR/$name.png"
    local bmp="$OUTDIR/$name.bmp"
    local stats_file="$OUTDIR/$name.stats.txt"
    local bytes
    local width
    local height
    local colors
    local hash

    screencapture -x -o -l "$COCOA_WINDOW_ID" "$png"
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

echo "== launch real Cocoa rich-editor window =="
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_CONTROL_FILE="$CONTROL" "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!

wait_log "macOS window id=" 20
WINDOW_ID="$(sed -n 's/.*macOS window id=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
COCOA_WINDOW_ID="$(sed -n 's/.*cocoa-window=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
if [[ -z "$WINDOW_ID" || -z "$COCOA_WINDOW_ID" ]]; then
    fail "backend did not report both logical and Cocoa window ids"
fi

wait_log "RENDER backend=" 20
RENDER_LINE="$(grep '^RENDER backend=' "$LOG" | tail -n 1)"
if [[ "$RENDER_LINE" == *"backend=metal first-frame=1"* ]]; then
    RENDER_EXPECTED="metal"
elif [[ "${NAXUI_SMOKE_ALLOW_COREGRAPHICS:-0}" == "1" &&
        "$RENDER_LINE" == *"backend=coregraphics"* ]]; then
    RENDER_EXPECTED="coregraphics"
else
    fail "no drawable first frame: $RENDER_LINE"
fi
echo "PASS render $RENDER_LINE"

if ! "$WCTL" activate "$APP_PID" >/dev/null; then
    fail "could not activate the smoke application"
fi
WINDOW_LINE="$("$WCTL" find "$APP_PID" "$TITLE")"
WINDOW_FOUND="$(state_field window "$WINDOW_LINE")"
WINDOW_ONSCREEN="$(state_field onscreen "$WINDOW_LINE")"
if [[ "$WINDOW_FOUND" != "$COCOA_WINDOW_ID" || "$WINDOW_ONSCREEN" != "1" ]]; then
    fail "CGWindowList did not find the on-screen window: $WINDOW_LINE"
fi
echo "PASS window id=$WINDOW_ID cocoa-window=$COCOA_WINDOW_ID onscreen=1 $WINDOW_LINE"

INITIAL_STATE="$(state_after initial)"
CONTENT="$(state_field content "$INITIAL_STATE")"
CONTENT_W="${CONTENT%x*}"
CONTENT_H="${CONTENT#*x}"
SCALE="$(state_field scale "$INITIAL_STATE")"
INITIAL_RENDER="$(state_field render "$INITIAL_STATE")"
if [[ "$CONTENT_W" != "$INITIAL_W" || "$CONTENT_H" != "$INITIAL_H" ]]; then
    fail "initial content ${CONTENT}, expected ${INITIAL_W}x${INITIAL_H}"
fi
if [[ "$SCALE" -lt 1 ]]; then
    fail "invalid backing scale $SCALE"
fi
if [[ "$INITIAL_RENDER" != "$RENDER_EXPECTED" ]]; then
    fail "initial present backend '$INITIAL_RENDER', expected '$RENDER_EXPECTED'"
fi
echo "PASS initial state $INITIAL_STATE"

INITIAL_JSON="$(a11y_after initial)"
expect_editor value "$INITIAL_TEXT" "$INITIAL_JSON"
expect_editor multiline "True" "$INITIAL_JSON"
expect_editor selectionStart "0" "$INITIAL_JSON"
expect_editor selectionEnd "0" "$INITIAL_JSON"
expect_editor focused "False" "$INITIAL_JSON"
expect_editor hint "Edit styled text with the keyboard or the toolbar." "$INITIAL_JSON"
expect_state runs "7" "$INITIAL_JSON"
expect_state plain_len "40" "$INITIAL_JSON"
expect_state anchor "0" "$INITIAL_JSON"
expect_state caret "0" "$INITIAL_JSON"
expect_native_sel initial 0 0
echo "PASS initial semantic textbox/multiline/value/hint and zero selection"

INITIAL_SHOT="$(shot initial)"
INITIAL_SHOT_W="$(state_field width "$INITIAL_SHOT")"
INITIAL_SHOT_H="$(state_field height "$INITIAL_SHOT")"
if [[ "$INITIAL_SHOT_W" != "$((CONTENT_W * SCALE))" ]]; then
    fail "initial screenshot width $INITIAL_SHOT_W, expected $((CONTENT_W * SCALE))"
fi
if [[ "$INITIAL_SHOT_H" -le "$((CONTENT_H * SCALE))" ]]; then
    fail "initial screenshot lacks window chrome"
fi
cp "$OUTDIR/initial.png" "$SCREENSHOT"
echo "PASS initial screenshot $INITIAL_SHOT saved=$SCREENSHOT"

read -r EDITOR_X EDITOR_Y EDITOR_W EDITOR_H <<<"$(bounds_of textbox "Rich message" "$INITIAL_JSON")"
if [[ "$EDITOR_W" -le 0 || "$EDITOR_H" -le 0 ]]; then
    fail "editor bounds are empty: $EDITOR_X $EDITOR_Y $EDITOR_W $EDITOR_H"
fi

drag_between "$((EDITOR_X + EDITOR_W - 4))" "$((EDITOR_Y + 15))" \
    "$((EDITOR_X + 2))" "$((EDITOR_Y + 15))"
SELECT_JSON="$(a11y_after selection)"
expect_editor selectionStart "0" "$SELECT_JSON"
expect_editor selectionEnd "40" "$SELECT_JSON"
expect_state anchor "40" "$SELECT_JSON"
expect_state caret "0" "$SELECT_JSON"
expect_native_sel selection 0 40
echo "PASS reverse drag selected all 40 bytes across seven style runs"

click_node button "Bold" "$SELECT_JSON"
click_node button "Italic" "$SELECT_JSON"
click_node button "Red" "$SELECT_JSON"
click_node button "Size 24" "$SELECT_JSON"
STYLED_JSON="$(a11y_after styled)"
expect_editor value "$INITIAL_TEXT" "$STYLED_JSON"
expect_state runs "1" "$STYLED_JSON"
expect_state plain_len "40" "$STYLED_JSON"
expect_state anchor "40" "$STYLED_JSON"
expect_state caret "0" "$STYLED_JSON"
STYLES="$(state_value styles "$STYLED_JSON")"
expect_eq "$STYLES" "40:1:1:24:1:0:214:40:40;" "canonical styled run"
expect_native_sel styled 0 40
echo "PASS bold/italic/literal red/size 24 split and merged selection into one canonical run"
STYLED_SHOT="$(shot styled)"
echo "PASS styled screenshot $STYLED_SHOT"

click_node button "Clear" "$STYLED_JSON"
EMPTY_JSON="$(a11y_after cleared)"
expect_editor value "" "$EMPTY_JSON"
expect_editor focused "False" "$EMPTY_JSON"
expect_editor selectionStart "0" "$EMPTY_JSON"
expect_editor selectionEnd "0" "$EMPTY_JSON"
expect_state runs "0" "$EMPTY_JSON"
expect_state plain_len "0" "$EMPTY_JSON"
expect_state styles "-" "$EMPTY_JSON"
expect_native_sel cleared 0 0
echo "PASS Clear produced empty value, zero runs, zero selection, and editor blur"

click_node textbox "Rich message" "$EMPTY_JSON"
FOCUS_JSON="$(a11y_after focused)"
expect_editor focused "True" "$FOCUS_JSON"
expect_native_sel focused 0 0
expect_eq "$(node_field value "$FOCUS_JSON")" "" "empty editor value after refocus"
type_exact "Hi"
press_key enter
type_exact "世界"
TYPED_JSON="$(a11y_after typed)"
expect_editor value "Hi
世界" "$TYPED_JSON"
expect_state runs "1" "$TYPED_JSON"
expect_state plain_len "9" "$TYPED_JSON"
expect_state anchor "9" "$TYPED_JSON"
expect_state caret "9" "$TYPED_JSON"
expect_native_sel typed 5 0
echo "PASS real text/Enter/CJK typing produced Hi\\n世界 with UTF-8 caret 9 and UTF-16 a11y caret 5"

press_key left
press_key shift-right
SHIFT_JSON="$(a11y_after shift-selection)"
expect_editor selectionStart "6" "$SHIFT_JSON"
expect_editor selectionEnd "9" "$SHIFT_JSON"
expect_state anchor "6" "$SHIFT_JSON"
expect_state caret "9" "$SHIFT_JSON"
expect_native_sel shift-selection 4 1
press_key backspace
BACKSPACE_JSON="$(a11y_after after-backspace)"
expect_editor value "Hi
世" "$BACKSPACE_JSON"
expect_state plain_len "6" "$BACKSPACE_JSON"
expect_state caret "6" "$BACKSPACE_JSON"
expect_native_sel after-backspace 4 0
echo "PASS Left/Shift+Right/Backspace removed one UTF-8 codepoint across the CJK boundary"

press_key home
press_key delete
DELETE_JSON="$(a11y_after after-delete)"
expect_editor value "Hi
" "$DELETE_JSON"
expect_state plain_len "3" "$DELETE_JSON"
expect_state caret "3" "$DELETE_JSON"
expect_native_sel after-delete 3 0
echo "PASS Home/Delete removed the first codepoint of the current line"

type_exact "世界"
END_JSON="$(a11y_after restored)"
expect_editor value "Hi
世界" "$END_JSON"
press_key end
ime_mark "日本"
MARK_JSON="$(a11y_after ime-mark)"
expect_editor value "Hi
世界" "$MARK_JSON"
ime_commit "日本"
IME_JSON="$(a11y_after ime-commit)"
expect_editor value "$EXPECTED_AFTER_IME" "$IME_JSON"
expect_state plain_len "15" "$IME_JSON"
expect_state caret "15" "$IME_JSON"
expect_native_sel ime-commit 7 0
echo "PASS IME preedit stayed uncommitted and commit 日本 appended at the caret"

press_key cmd-a
ALL_JSON="$(a11y_after all)"
expect_editor selectionStart "0" "$ALL_JSON"
expect_editor selectionEnd "15" "$ALL_JSON"
expect_native_sel all 0 7
press_key cmd-c
if [[ "$(pbpaste)" != "$EXPECTED_AFTER_IME" ]]; then
    fail "Cmd+C clipboard mismatch: [$(pbpaste)]"
fi
press_key backspace
COPY_CLEAR_JSON="$(a11y_after copy-backspace)"
expect_editor value "" "$COPY_CLEAR_JSON"
expect_state runs "0" "$COPY_CLEAR_JSON"
press_key cmd-v
COPY_PASTE_JSON="$(a11y_after copy-paste)"
expect_editor value "$EXPECTED_AFTER_IME" "$COPY_PASTE_JSON"
expect_state runs "1" "$COPY_PASTE_JSON"
echo "PASS Cmd+A/Cmd+C/Backspace/Cmd+V round-tripped plain text with newline and CJK"

press_key cmd-a
press_key cmd-x
CUT_JSON="$(a11y_after cut)"
expect_editor value "" "$CUT_JSON"
expect_state runs "0" "$CUT_JSON"
if [[ "$(pbpaste)" != "$EXPECTED_AFTER_IME" ]]; then
    fail "Cmd+X clipboard mismatch: [$(pbpaste)]"
fi
press_key cmd-v
CUT_PASTE_JSON="$(a11y_after cut-paste)"
expect_editor value "$EXPECTED_AFTER_IME" "$CUT_PASTE_JSON"
echo "PASS Cmd+A/Cmd+X moved plain text to the clipboard and Cmd+V restored it"

printf '%s' "$PASTE_TEXT" | pbcopy
press_key cmd-a
press_key cmd-v
PLAIN_PASTE_JSON="$(a11y_after plain-paste)"
expect_editor value "$PASTE_TEXT" "$PLAIN_PASTE_JSON"
expect_state runs "1" "$PLAIN_PASTE_JSON"
expect_state plain_len "23" "$PLAIN_PASTE_JSON"
echo "PASS external plain-text paste preserved literal markup characters and Unicode"

click_node button "Bold" "$PLAIN_PASTE_JSON"
FOCUS_OUT_JSON="$(a11y_after focus-out)"
expect_editor focused "False" "$FOCUS_OUT_JSON"
expect_editor value "$PASTE_TEXT" "$FOCUS_OUT_JSON"
click_node textbox "Rich message" "$FOCUS_OUT_JSON"
FOCUS_BACK_JSON="$(a11y_after focus-back)"
expect_editor focused "True" "$FOCUS_BACK_JSON"
expect_editor value "$PASTE_TEXT" "$FOCUS_BACK_JSON"
echo "PASS toolbar click blurred the textbox and clicking it restored a11y focus without losing value"

press_key cmd-a
press_key backspace
FINAL_JSON="$(a11y_after final-empty)"
expect_editor value "" "$FINAL_JSON"
expect_editor focused "True" "$FINAL_JSON"
expect_editor selectionStart "0" "$FINAL_JSON"
expect_editor selectionEnd "0" "$FINAL_JSON"
expect_state runs "0" "$FINAL_JSON"
expect_state plain_len "0" "$FINAL_JSON"
expect_state anchor "0" "$FINAL_JSON"
expect_state caret "0" "$FINAL_JSON"
expect_state styles "-" "$FINAL_JSON"
expect_native_sel final-empty 0 0
echo "PASS select-all/backspace left a focused empty document with legal zero selection"
EMPTY_SHOT="$(shot empty)"
echo "PASS empty/placeholder evidence screenshot $EMPTY_SHOT"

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
if "$WCTL" info "$COCOA_WINDOW_ID" >/dev/null 2>&1; then
    fail "CGWindowList still reports the window after close"
fi
echo "PASS close event-loop exit=0 window-removed"

echo "SUMMARY PASS"
echo "macos-rich-editor-smoke artifact-dir=$OUTDIR"
echo "macos-rich-editor-smoke screenshot=$SCREENSHOT"
