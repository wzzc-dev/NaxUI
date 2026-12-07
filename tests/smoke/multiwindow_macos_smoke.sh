#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/multiwindow_smoke}"
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/multiwindow}"
TITLE_A="NaxUI Multi-Window A"
TITLE_B="NaxUI Multi-Window B"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS multi-window smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: smoke binary not found at $BIN" >&2
    echo "       build examples/multiwindow with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
    exit 2
fi
for tool in screencapture sips xcrun python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS multi-window smoke" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR"
CONTROL="$OUTDIR/controls.txt"
LOG="$OUTDIR/app.log"
WCTL="$OUTDIR/macos_window_ctl"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
A11Y_QUERY="$ROOT/tests/smoke/macos_a11y_query.py"
: >"$CONTROL"
: >"$LOG"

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
        if [[ -n "${APP_PID:-}" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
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
        if [[ -n "${APP_PID:-}" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
            fail "app exited while waiting after line $mark for: $pattern"
        fi
        sleep 0.1
    done
    fail "timed out waiting after line $mark for: $pattern"
}

state_field() {
    field "$1" "$2"
}

state_window() {
    local id="$1"
    local label="$2"
    local line
    control "state-window $id $label"
    wait_log "SMOKE state label=$label window-id=$id"
    line="$(grep -F "SMOKE state label=$label window-id=$id " "$LOG" |
        tail -n 1)"
    [[ -n "$line" ]] || fail "missing state for window $id label $label"
    printf '%s\n' "$line"
}

a11y_window() {
    local id="$1"
    local label="$2"
    local line
    control "a11y-window $id $label"
    wait_log "SMOKE a11y label=$label window-id=$id json="
    line="$(grep -F "SMOKE a11y label=$label window-id=$id json=" "$LOG" |
        tail -n 1)"
    [[ -n "$line" ]] || fail "missing a11y for window $id label $label"
    printf '%s\n' "${line#* json=}"
}

model_field() {
    local key="$1"
    local json="$2"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" field "$key"
}

model_is() {
    local key="$1"
    local expected="$2"
    local json="$3"
    local actual
    actual="$(model_field "$key" "$json")"
    if [[ "$actual" != "$expected" ]]; then
        fail "model $key=$actual, expected $expected"
    fi
}

a11y_bounds() {
    local role="$1"
    local label="$2"
    local json="$3"
    printf '%s' "$json" | "$PYTHON" "$A11Y_QUERY" bounds "$role" "$label"
}

click_window() {
    local id="$1"
    local x="$2"
    local y="$3"
    control "click-window $id $x $y"
    wait_log "SMOKE action=click-window id=$id x=$x y=$y"
    sleep 0.3
}

type_window() {
    local id="$1"
    local text="$2"
    control "type-window $id $text"
    wait_log "SMOKE action=type-window id=$id text=$text"
    sleep 0.3
}

scroll_window() {
    local id="$1"
    local x="$2"
    local y="$3"
    local amount="$4"
    control "scroll-window $id $x $y $amount"
    wait_log "SMOKE action=scroll-window id=$id x=$x y=$y amount=$amount"
    sleep 0.35
}

focus_window() {
    local id="$1"
    control "focus-window $id"
    wait_log "SMOKE action=focus-window id=$id focused=1 key=1"
    sleep 0.15
}

key_window() {
    local id="$1"
    local name="$2"
    control "key-window $id $name"
    wait_log "SMOKE action=key-window id=$id name=$name"
    sleep 0.35
}

capture_png() {
    local name="$1"
    local png="$OUTDIR/$name.png"
    local bmp="$OUTDIR/$name.bmp"
    local stats_file="$OUTDIR/$name.stats.txt"
    local bytes width height colors hash
    shift

    screencapture -x -o "$@" "$png"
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

echo "== launch real Cocoa multi-window app =="
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_CONTROL_FILE="$CONTROL" "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!

wait_log "macOS window id=0 " 25
wait_log "macOS window id=1 " 25
wait_log "RENDER backend=metal first-frame=1" 25
if ! "$WCTL" activate "$APP_PID" >/dev/null; then
    fail "could not activate the multi-window application"
fi
sleep 0.5

control windows
wait_log "SMOKE window-count=2" 15
sleep 0.2
WINDOW_LINES="$(grep '^SMOKE window id=' "$LOG")"
WINDOW_A_LINE="$(printf '%s\n' "$WINDOW_LINES" | grep 'id=0 ' | tail -n 1)"
WINDOW_B_LINE="$(printf '%s\n' "$WINDOW_LINES" | grep 'id=1 ' | tail -n 1)"
[[ -n "$WINDOW_A_LINE" && -n "$WINDOW_B_LINE" ]] ||
    fail "backend did not enumerate two windows"
COCOA_A="$(field cocoa "$WINDOW_A_LINE")"
COCOA_B="$(field cocoa "$WINDOW_B_LINE")"
if [[ -z "$COCOA_A" || -z "$COCOA_B" || "$COCOA_A" == "$COCOA_B" ]]; then
    fail "invalid backend Cocoa window numbers: A=$COCOA_A B=$COCOA_B"
fi

CG_A_LINE="$("$WCTL" find "$APP_PID" "$TITLE_A")"
CG_B_LINE="$("$WCTL" find "$APP_PID" "$TITLE_B")"
CG_A="$(field window "$CG_A_LINE")"
CG_B="$(field window "$CG_B_LINE")"
ONSCREEN_A="$(field onscreen "$CG_A_LINE")"
ONSCREEN_B="$(field onscreen "$CG_B_LINE")"
BOUNDS_A="$(field bounds "$CG_A_LINE")"
BOUNDS_B="$(field bounds "$CG_B_LINE")"
if [[ "$CG_A" != "$COCOA_A" || "$CG_B" != "$COCOA_B" ]]; then
    fail "CGWindow IDs do not match Cocoa windows: A=$CG_A/$COCOA_A B=$CG_B/$COCOA_B"
fi
if [[ "$ONSCREEN_A" != "1" || "$ONSCREEN_B" != "1" ]]; then
    fail "CGWindowList reports an off-screen window: A=$ONSCREEN_A B=$ONSCREEN_B"
fi
echo "PASS real Cocoa windows A=$CG_A B=$CG_B"
echo "PASS window A $CG_A_LINE"
echo "PASS window B $CG_B_LINE"

IFS=',' read -r AX AY AW AH <<<"$BOUNDS_A"
IFS=',' read -r BX BY BW BH <<<"$BOUNDS_B"
OVERLAP_W=$(((AX + AW < BX + BW ? AX + AW : BX + BW) - (AX > BX ? AX : BX)))
OVERLAP_H=$(((AY + AH < BY + BH ? AY + AH : BY + BH) - (AY > BY ? AY : BY)))
if ((OVERLAP_W > 0 && OVERLAP_H > 0)); then
    fail "windows overlap: A=$BOUNDS_A B=$BOUNDS_B"
fi
UNION_X=$((AX < BX ? AX : BX))
UNION_Y=$((AY < BY ? AY : BY))
UNION_RIGHT=$((AX + AW > BX + BW ? AX + AW : BX + BW))
UNION_BOTTOM=$((AY + AH > BY + BH ? AY + AH : BY + BH))
UNION_W=$((UNION_RIGHT - UNION_X))
UNION_H=$((UNION_BOTTOM - UNION_Y))

SHOT_A="$(capture_png initial-a -l "$CG_A")"
SHOT_B="$(capture_png initial-b -l "$CG_B")"
SHOT_BOTH="$(capture_png initial-both -R "$UNION_X,$UNION_Y,$UNION_W,$UNION_H")"
HASH_A_SHOT="$(field hash "$SHOT_A")"
HASH_B_SHOT="$(field hash "$SHOT_B")"
if [[ "$HASH_A_SHOT" == "$HASH_B_SHOT" ]]; then
    fail "window screenshots are identical"
fi
echo "PASS screenshot A $SHOT_A"
echo "PASS screenshot B $SHOT_B"
echo "PASS screenshot both $SHOT_BOTH"

INITIAL_A="$(state_window 0 a-initial)"
INITIAL_B="$(state_window 1 b-initial)"
for state in "$INITIAL_A" "$INITIAL_B"; do
    id="$(state_field window-id "$state")"
    render="$(state_field render "$state")"
    frames="$(state_field present-frames "$state")"
    if [[ "$render" != "metal" || "${frames:-0}" -lt 1 ]]; then
        fail "window $id did not present Metal: $state"
    fi
done
HASH_A="$(state_field framehash "$INITIAL_A")"
HASH_B="$(state_field framehash "$INITIAL_B")"
if [[ "$HASH_A" == "$HASH_B" ]]; then
    fail "independent windows produced the same frame hash"
fi
echo "PASS window A state $INITIAL_A"
echo "PASS window B state $INITIAL_B"

JSON_A="$(a11y_window 0 a-initial)"
JSON_B="$(a11y_window 1 b-initial)"
[[ "$JSON_A" == *"Window A"* ]] || fail "window A a11y JSON lacks A content"
[[ "$JSON_B" == *"Window B"* ]] || fail "window B a11y JSON lacks B content"
[[ "$JSON_A" != *"Window B"* ]] || fail "window A a11y JSON leaked B content"
[[ "$JSON_B" != *"Window A"* ]] || fail "window B a11y JSON leaked A content"
model_is count 0 "$JSON_A"
model_is flag off "$JSON_A"
model_is modal closed "$JSON_A"
model_is count 10 "$JSON_B"
model_is flag on "$JSON_B"
model_is modal closed "$JSON_B"
echo "PASS per-window accessibility models A count=0 flag=off B count=10 flag=on"

read -r A_INC_X A_INC_Y A_INC_W A_INC_H <<<"$(a11y_bounds button 'A increment' "$JSON_A")"
read -r A_NOTE_X A_NOTE_Y A_NOTE_W A_NOTE_H <<<"$(a11y_bounds textbox 'A note' "$JSON_A")"
read -r B_INC_X B_INC_Y B_INC_W B_INC_H <<<"$(a11y_bounds button 'B increment' "$JSON_B")"
read -r B_NOTE_X B_NOTE_Y B_NOTE_W B_NOTE_H <<<"$(a11y_bounds textbox 'B note' "$JSON_B")"
for bounds in \
    "$A_INC_W $A_INC_H" "$A_NOTE_W $A_NOTE_H" \
    "$B_INC_W $B_INC_H" "$B_NOTE_W $B_NOTE_H"; do
    set -- $bounds
    if [[ "$1" -le 0 || "$2" -le 0 ]]; then
        fail "empty accessibility bounds: $bounds"
    fi
done

click_window 0 "$((A_INC_X + A_INC_W / 2))" "$((A_INC_Y + A_INC_H / 2))"
AFTER_A_CLICK_A_JSON="$(a11y_window 0 a-click-model)"
AFTER_A_CLICK_B_JSON="$(a11y_window 1 a-click-model)"
model_is count 1 "$AFTER_A_CLICK_A_JSON"
model_is count 10 "$AFTER_A_CLICK_B_JSON"
echo "PASS A counter isolated"

click_window 1 "$((B_INC_X + B_INC_W / 2))" "$((B_INC_Y + B_INC_H / 2))"
AFTER_B_CLICK_A_JSON="$(a11y_window 0 b-click-model)"
AFTER_B_CLICK_B_JSON="$(a11y_window 1 b-click-model)"
model_is count 1 "$AFTER_B_CLICK_A_JSON"
model_is count 11 "$AFTER_B_CLICK_B_JSON"
echo "PASS B counter isolated"

click_window 0 "$((A_NOTE_X + A_NOTE_W / 2))" "$((A_NOTE_Y + A_NOTE_H / 2))"
type_window 0 alpha-note
AFTER_A_TYPE_A_JSON="$(a11y_window 0 a-type-model)"
AFTER_A_TYPE_B_JSON="$(a11y_window 1 a-type-model)"
model_is note alpha-note "$AFTER_A_TYPE_A_JSON"
model_is note "" "$AFTER_A_TYPE_B_JSON"

click_window 1 "$((B_NOTE_X + B_NOTE_W / 2))" "$((B_NOTE_Y + B_NOTE_H / 2))"
type_window 1 beta-note
AFTER_B_TYPE_A_JSON="$(a11y_window 0 b-type-model)"
AFTER_B_TYPE_B_JSON="$(a11y_window 1 b-type-model)"
model_is note alpha-note "$AFTER_B_TYPE_A_JSON"
model_is note beta-note "$AFTER_B_TYPE_B_JSON"
echo "PASS independent note input A=alpha-note B=beta-note"

focus_window 0
focus_window 1
echo "PASS focus switch controls both real windows"

JSON_A_BEFORE_SCROLL="$(a11y_window 0 a-before-scroll)"
JSON_B_BEFORE_SCROLL="$(a11y_window 1 b-before-scroll)"
read -r _ A_INC_Y_BEFORE _ _ <<<"$(a11y_bounds button 'A increment' "$JSON_A_BEFORE_SCROLL")"
read -r _ B_INC_Y_BEFORE _ _ <<<"$(a11y_bounds button 'B increment' "$JSON_B_BEFORE_SCROLL")"
HASH_A_BEFORE_SCROLL="$(state_field framehash "$(state_window 0 a-scroll-before)")"
HASH_B_BEFORE_SCROLL="$(state_field framehash "$(state_window 1 b-scroll-before)")"

scroll_window 0 40 480 -12
AFTER_SCROLL_A="$(state_window 0 a-scroll-after)"
AFTER_SCROLL_B="$(state_window 1 b-scroll-after)"
HASH_A_AFTER_SCROLL="$(state_field framehash "$AFTER_SCROLL_A")"
HASH_B_AFTER_SCROLL="$(state_field framehash "$AFTER_SCROLL_B")"
[[ "$HASH_A_AFTER_SCROLL" != "$HASH_A_BEFORE_SCROLL" ]] ||
    fail "window A scroll did not repaint A"
[[ "$HASH_B_AFTER_SCROLL" == "$HASH_B_BEFORE_SCROLL" ]] ||
    fail "window A scroll repainted B: $HASH_B_AFTER_SCROLL vs $HASH_B_BEFORE_SCROLL"

JSON_A_AFTER_SCROLL="$(a11y_window 0 a-after-scroll)"
JSON_B_AFTER_SCROLL="$(a11y_window 1 b-after-scroll)"
read -r _ A_INC_Y_AFTER _ _ <<<"$(a11y_bounds button 'A increment' "$JSON_A_AFTER_SCROLL")"
read -r _ B_INC_Y_AFTER _ _ <<<"$(a11y_bounds button 'B increment' "$JSON_B_AFTER_SCROLL")"
if ((A_INC_Y_AFTER >= A_INC_Y_BEFORE)); then
    fail "window A scroll did not move A content: before=$A_INC_Y_BEFORE after=$A_INC_Y_AFTER"
fi
[[ "$B_INC_Y_AFTER" == "$B_INC_Y_BEFORE" ]] ||
    fail "window A scroll moved B content: before=$B_INC_Y_BEFORE after=$B_INC_Y_AFTER"
echo "PASS independent scroll A moved=$((A_INC_Y_BEFORE - A_INC_Y_AFTER)) B unchanged"

read -r A_MODAL_X A_MODAL_Y A_MODAL_W A_MODAL_H <<<"$(a11y_bounds button 'Open A modal' "$JSON_A_AFTER_SCROLL")"
click_window 0 "$((A_MODAL_X + A_MODAL_W / 2))" "$((A_MODAL_Y + A_MODAL_H / 2))"
MODAL_A_JSON="$(a11y_window 0 a-modal-open)"
MODAL_B_JSON="$(a11y_window 1 b-modal-open)"
model_is modal open "$MODAL_A_JSON"
model_is modal closed "$MODAL_B_JSON"
focus_window 0
key_window 0 escape
MODAL_CLOSED_A_JSON="$(a11y_window 0 a-modal-closed)"
MODAL_CLOSED_B_JSON="$(a11y_window 1 b-modal-closed)"
model_is modal closed "$MODAL_CLOSED_A_JSON"
model_is modal closed "$MODAL_CLOSED_B_JSON"
echo "PASS A modal ownership open/close independent of B"

B_BEFORE_CLOSE_JSON="$(a11y_window 1 b-before-close)"
B_COUNT_BEFORE_CLOSE="$(model_field count "$B_BEFORE_CLOSE_JSON")"
control "close-window 0"
wait_log "SMOKE action=close-window id=0 requested"
sleep 0.6
control window-count
wait_log "SMOKE window-count=1" 15
sleep 0.2
control "window-info 0"
wait_log "SMOKE window id=0 found=0" 15
control "window-info 1"
wait_log "SMOKE window id=1 title=$TITLE_B content=420x520" 15
if "$WCTL" find "$APP_PID" "$TITLE_A" >/dev/null 2>&1; then
    fail "CGWindowList still reports closed window A on screen"
fi
"$WCTL" info "$CG_B" >/dev/null
MARK="$(wc -l <"$LOG")"
control windows
wait_log_after "$MARK" "SMOKE window id=1 " 15
wait_log_after "$MARK" "SMOKE window-count=1" 15
sleep 0.2
NEW_WINDOWS="$(sed -n "$((MARK + 1)),\$p" "$LOG")"
if printf '%s\n' "$NEW_WINDOWS" | grep -Eq '^SMOKE window id=0 '; then
    fail "window A remains in the live window list"
fi
if ! printf '%s\n' "$NEW_WINDOWS" | grep -Eq '^SMOKE window id=1 '; then
    fail "window B disappeared when A closed"
fi

JSON_B_AFTER_CLOSE="$(a11y_window 1 b-after-close)"
read -r B_INC_X B_INC_Y B_INC_W B_INC_H <<<"$(a11y_bounds button 'B increment' "$JSON_B_AFTER_CLOSE")"
click_window 1 "$((B_INC_X + B_INC_W / 2))" "$((B_INC_Y + B_INC_H / 2))"
B_AFTER_CLOSE_JSON="$(a11y_window 1 b-after-close-click)"
model_is count "$((B_COUNT_BEFORE_CLOSE + 1))" "$B_AFTER_CLOSE_JSON"
control "state-window 0 a-after-close"
wait_log "SMOKE action=state-window id=0 found=0" 15
echo "PASS close-one kept B responsive count=$((B_COUNT_BEFORE_CLOSE + 1))"

control "close-window 1"
wait_log "SMOKE action=close-window id=1 requested" 15
for ((i = 0; i < 100; i += 1)); do
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if kill -0 "$APP_PID" 2>/dev/null; then
    fail "closing the last window did not terminate the event loop"
fi
set +e
wait "$APP_PID"
APP_STATUS=$?
set -e
APP_PID=""
if [[ "$APP_STATUS" -ne 0 ]]; then
    fail "app exit status $APP_STATUS after closing the last window"
fi
for cg in "$CG_A" "$CG_B"; do
    if "$WCTL" info "$cg" >/dev/null 2>&1; then
        fail "CGWindowList still reports window $cg after last close"
    fi
done
echo "PASS last close exited status=0 and removed both Cocoa windows"

echo "SUMMARY PASS"
echo "multiwindow-macos-smoke artifact-dir=$OUTDIR"
echo "multiwindow-macos-smoke screenshots: initial-a.png initial-b.png initial-both.png"
