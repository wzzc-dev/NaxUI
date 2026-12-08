#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/color_emoji_smoke}"
if [[ "$BIN" != /* ]]; then
    BIN="$ROOT/$BIN"
fi
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/color-emoji-run}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Color Emoji}"
SCREENSHOT="${NAXUI_EMOJI_SCREENSHOT:-$ROOT/docs/screenshots/readme/native-color-emoji.png}"
EXPECTED_W=760
EXPECTED_H=600

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS color-emoji smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: color-emoji smoke binary not found at $BIN" >&2
    echo "       build examples/color_emoji/color_emoji.n with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
    exit 2
fi
for tool in screencapture sips xcrun python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS color-emoji smoke test" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR" "$(dirname "$SCREENSHOT")"
CONTROL="$OUTDIR/controls.txt"
LOG="$OUTDIR/app.log"
EMOJI_LOG="$OUTDIR/emoji-run.log"
WCTL="$OUTDIR/macos_window_ctl"
BMP="$OUTDIR/native-color-emoji.bmp"
SHOT="$OUTDIR/native-color-emoji.png"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
PIXELS="$ROOT/tests/smoke/color_emoji_pixels.py"
A11Y_QUERY="$ROOT/tests/smoke/macos_a11y_query.py"
: > "$CONTROL"
: > "$LOG"
: > "$EMOJI_LOG"

# An interrupted prior manual run must not be mistaken for a fresh window.
while IFS= read -r stale_pid; do
    if [[ -n "$stale_pid" && "$stale_pid" != "$$" ]]; then
        kill "$stale_pid" 2>/dev/null || true
    fi
done < <(pgrep -f "$BIN" 2>/dev/null || true)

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

state_line() {
    grep -F "SMOKE state label=$1" "$LOG" | tail -n 1
}

state_field() {
    sed -n "s/.*$1=\\([^ ]*\\).*/\\1/p" <<<"$2"
}

render_field() {
    sed -n "s/.*$1=\\([0-9][0-9]*\\).*/\\1/p" <<<"$2"
}

bounds_of() {
    local role="$1"
    local label="$2"
    printf '%s' "$A11Y_JSON" | "$PYTHON" "$A11Y_QUERY" bounds "$role" "$label"
}

echo "== launch real Cocoa color-emoji window =="
(
    cd "$OUTDIR"
    exec env NAXUI_MACOS_CONTROL_FILE="$CONTROL" "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!

wait_log "macOS window id=" 20
COCOA_WINDOW_ID="$(sed -n 's/.*cocoa-window=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
if [[ -z "$COCOA_WINDOW_ID" ]]; then
    fail "backend did not report a Cocoa window id"
fi
wait_log "RENDER backend=metal first-frame=1" 20
RENDER_LINE="$(grep '^RENDER backend=metal first-frame=1' "$LOG" | tail -n 1)"
if [[ "$RENDER_LINE" != *"text=glyph-atlas+color-textures"* ]]; then
    fail "Metal text renderer did not report the color-texture path: $RENDER_LINE"
fi
COLOR_GLYPHS="$(render_field color-glyphs "$RENDER_LINE")"
COLOR_QUADS="$(render_field color-quads "$RENDER_LINE")"
if [[ -z "$COLOR_GLYPHS" || "$COLOR_GLYPHS" -lt 2 ]]; then
    fail "expected at least two color glyphs, got: $RENDER_LINE"
fi
if [[ -z "$COLOR_QUADS" || "$COLOR_QUADS" -lt 2 ]]; then
    fail "expected at least two color quads, got: $RENDER_LINE"
fi
printf '%s\n' "$RENDER_LINE" >> "$EMOJI_LOG"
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
echo "PASS window cocoa-window=$COCOA_WINDOW_ID onscreen=1"

control "state initial"
wait_log "SMOKE state label=initial"
INITIAL_STATE="$(state_line initial)"
CONTENT="$(state_field content "$INITIAL_STATE")"
CONTENT_W="${CONTENT%x*}"
CONTENT_H="${CONTENT#*x}"
SCALE="$(state_field scale "$INITIAL_STATE")"
RENDER="$(state_field render "$INITIAL_STATE")"
if [[ "$CONTENT_W" != "$EXPECTED_W" || "$CONTENT_H" != "$EXPECTED_H" ]]; then
    fail "initial content ${CONTENT}, expected ${EXPECTED_W}x${EXPECTED_H}"
fi
if [[ "$SCALE" -lt 1 ]]; then
    fail "invalid backing scale $SCALE"
fi
if [[ "$RENDER" != "metal" ]]; then
    fail "initial present backend '$RENDER', expected metal"
fi
echo "PASS initial state $INITIAL_STATE"

control "a11y initial"
wait_log "SMOKE a11y label=initial json="
A11Y_JSON="$(sed -n 's/^SMOKE a11y label=initial json=//p' "$LOG" | tail -n 1)"
if [[ -z "$A11Y_JSON" ]]; then
    fail "accessibility JSON was empty"
fi

read -r SIMPLE_X SIMPLE_Y SIMPLE_W SIMPLE_H <<<"$(bounds_of text 'Simple emoji: 😀')"
read -r FAMILY_X FAMILY_Y FAMILY_W FAMILY_H <<<"$(bounds_of text 'ZWJ family: 👨‍👩‍👧‍👦')"
read -r SURROUND_X SURROUND_Y SURROUND_W SURROUND_H <<<"$(bounds_of text \
    'Surrounding text stays put: A 😀 B 👨‍👩‍👧‍👦 C')"
read -r WRAP_X WRAP_Y WRAP_W WRAP_H <<<"$(bounds_of text \
    'Wrapped line: before 😀👨‍👩‍👧‍👦 after')"
read -r FALLBACK_X FALLBACK_Y FALLBACK_W FALLBACK_H <<<"$(bounds_of text \
    'Missing-glyph fallback: ▯ / ')"
for dimensions in \
    "$SIMPLE_W $SIMPLE_H" "$FAMILY_W $FAMILY_H" \
    "$SURROUND_W $SURROUND_H" "$WRAP_W $WRAP_H" \
    "$FALLBACK_W $FALLBACK_H"; do
    set -- $dimensions
    if [[ "$1" -le 0 || "$2" -le 0 ]]; then
        fail "accessibility bounds are empty: $dimensions"
    fi
done
echo "PASS accessibility exposes exact emoji text and layout"

screencapture -x -o -l "$COCOA_WINDOW_ID" "$SHOT"
sips -s format bmp "$SHOT" --out "$BMP" >/dev/null
SHOT_STATS="$("$PYTHON" "$STATS" "$BMP")"
SHOT_W="$(state_field width "$SHOT_STATS")"
SHOT_H="$(state_field height "$SHOT_STATS")"
SHOT_COLORS="$(state_field colors "$SHOT_STATS")"
if [[ -z "$SHOT_W" || -z "$SHOT_H" ]]; then
    fail "screenshot dimensions are unknown"
fi
if [[ "$SHOT_COLORS" -lt 20 ]]; then
    fail "screenshot is visually flat: colors=${SHOT_COLORS:-unknown}"
fi
if [[ "$SHOT_W" != "$((CONTENT_W * SCALE))" ]]; then
    fail "screenshot width $SHOT_W, expected $((CONTENT_W * SCALE))"
fi
CONTENT_TOP=$((SHOT_H - CONTENT_H * SCALE))
if [[ "$CONTENT_TOP" -le 0 ]]; then
    fail "screenshot lacks window chrome: ${SHOT_W}x${SHOT_H}"
fi
echo "PASS real Aqua screenshot ${SHOT_W}x${SHOT_H} colors=$SHOT_COLORS chrome=$CONTENT_TOP"

crop() {
    local x="$1"
    local y="$2"
    local width="$3"
    local height="$4"
    printf '%s,%s,%s,%s' \
        "$((x * SCALE))" \
        "$((CONTENT_TOP + y * SCALE))" \
        "$(((x + width) * SCALE))" \
        "$((CONTENT_TOP + (y + height) * SCALE))"
}

PIXEL_STATS="$("$PYTHON" "$PIXELS" "$BMP" \
    simple "$(crop "$SIMPLE_X" "$SIMPLE_Y" "$SIMPLE_W" "$SIMPLE_H")" \
    family "$(crop "$FAMILY_X" "$FAMILY_Y" "$FAMILY_W" "$FAMILY_H")" \
    surrounding "$(crop "$SURROUND_X" "$SURROUND_Y" "$SURROUND_W" "$SURROUND_H")" \
    wrapped "$(crop "$WRAP_X" "$WRAP_Y" "$WRAP_W" "$WRAP_H")" \
    fallback "$(crop "$FALLBACK_X" "$FALLBACK_Y" "$FALLBACK_W" "$FALLBACK_H")")"
printf '%s\n' "$PIXEL_STATS" | tee -a "$EMOJI_LOG"
simple_yellow="$(sed -n 's/^crop=simple .*yellow=\([0-9][0-9]*\).*/\1/p' <<<"$PIXEL_STATS")"
family_blue="$(sed -n 's/^crop=family .*blue=\([0-9][0-9]*\).*/\1/p' <<<"$PIXEL_STATS")"
surround_yellow="$(sed -n 's/^crop=surrounding .*yellow=\([0-9][0-9]*\).*/\1/p' <<<"$PIXEL_STATS")"
surround_blue="$(sed -n 's/^crop=surrounding .*blue=\([0-9][0-9]*\).*/\1/p' <<<"$PIXEL_STATS")"
wrapped_yellow="$(sed -n 's/^crop=wrapped .*yellow=\([0-9][0-9]*\).*/\1/p' <<<"$PIXEL_STATS")"
wrapped_blue="$(sed -n 's/^crop=wrapped .*blue=\([0-9][0-9]*\).*/\1/p' <<<"$PIXEL_STATS")"
fallback_saturated="$(sed -n 's/^crop=fallback .*saturated=\([0-9][0-9]*\).*/\1/p' <<<"$PIXEL_STATS")"
if [[ -z "$simple_yellow" || "$simple_yellow" -lt 100 ]]; then
    fail "simple emoji crop lacks yellow color pixels: $PIXEL_STATS"
fi
if [[ -z "$family_blue" || "$family_blue" -lt 100 ]]; then
    fail "ZWJ family crop lacks colored pixels: $PIXEL_STATS"
fi
if [[ -z "$surround_yellow" || "$surround_yellow" -lt 20 ||
      -z "$surround_blue" || "$surround_blue" -lt 20 ]]; then
    fail "surrounding text crop is missing a visible emoji run: $PIXEL_STATS"
fi
if [[ -z "$wrapped_yellow" || "$wrapped_yellow" -lt 20 ||
      -z "$wrapped_blue" || "$wrapped_blue" -lt 20 ]]; then
    fail "wrapped text crop is missing a visible emoji run: $PIXEL_STATS"
fi
if [[ -z "$fallback_saturated" || "$fallback_saturated" -gt 20 ]]; then
    fail "missing-glyph fallback invented color: $PIXEL_STATS"
fi
echo "PASS color pixels simple-yellow=$simple_yellow family-blue=$family_blue"
echo "PASS layout crops yellow=$surround_yellow/$wrapped_yellow blue=$surround_blue/$wrapped_blue"
echo "PASS fallback saturated=$fallback_saturated"

cp "$SHOT" "$SCREENSHOT"
"$PYTHON" "$STATS" "$BMP" > "$OUTDIR/screenshot.stats.txt"
{
    printf 'binary=%s\n' "$BIN"
    printf 'window=%s\n' "$COCOA_WINDOW_ID"
    printf 'content=%sx%s scale=%s\n' "$CONTENT_W" "$CONTENT_H" "$SCALE"
    printf 'screenshot=%sx%s colors=%s\n' "$SHOT_W" "$SHOT_H" "$SHOT_COLORS"
    printf '%s\n' "$RENDER_LINE"
    printf '%s\n' "$PIXEL_STATS"
} > "$EMOJI_LOG"
echo "PASS saved screenshot $SHOT and $SCREENSHOT"
echo "PASS saved run evidence $LOG and $EMOJI_LOG"
