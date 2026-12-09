#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/markdown_smoke}"
if [[ "$BIN" != /* ]]; then
    BIN="$ROOT/$BIN"
fi
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/markdown}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Markdown}"
SCREENSHOT="${NAXUI_MARKDOWN_SCREENSHOT:-$ROOT/docs/screenshots/readme/native-markdown.png}"
EVIDENCE="${NAXUI_MARKDOWN_EVIDENCE:-$ROOT/docs/evidence/markdown}"
INITIAL_W=720
INITIAL_H=960

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: macOS Markdown smoke must run on macOS" >&2
    exit 2
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: Markdown smoke binary not found at $BIN" >&2
    echo "       build examples/markdown/native.n with NAXUI_MACOS_SMOKE_OUTPUT first" >&2
    exit 2
fi
for tool in screencapture sips xcrun python3 shasum; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS Markdown smoke test" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR" "$(dirname "$SCREENSHOT")" "$EVIDENCE"
CONTROL="$OUTDIR/controls.txt"
LOG="$OUTDIR/app.log"
WCTL="$OUTDIR/macos_window_ctl"
STATS="$ROOT/tests/smoke/macos_bmp_stats.py"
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

shot_stats() {
    local png="$1"
    local bmp="$OUTDIR/initial.bmp"
    local stats_file="$OUTDIR/initial.stats.txt"
    local bytes width height colors hash png_hash

    bytes="$(stat -f%z "$png")"
    if [[ "$bytes" -lt 10000 ]]; then
        fail "screenshot is too small: $bytes bytes"
    fi
    if ! file "$png" | grep -q 'PNG image data'; then
        fail "screenshot is not a PNG"
    fi
    width="$(sips -g pixelWidth "$png" | awk '/pixelWidth/{print $2}')"
    height="$(sips -g pixelHeight "$png" | awk '/pixelHeight/{print $2}')"
    if [[ -z "$width" || -z "$height" ]]; then
        fail "screenshot dimensions are unknown"
    fi
    sips -s format bmp "$png" --out "$bmp" >/dev/null
    "$PYTHON" "$STATS" "$bmp" > "$stats_file"
    colors="$(awk -F= '/^colors=/{print $2}' "$stats_file")"
    hash="$(awk -F= '/^sha256=/{print $2}' "$stats_file")"
    png_hash="$(shasum -a 256 "$png" | awk '{print $1}')"
    printf 'png_sha256=%s\n' "$png_hash" >> "$stats_file"
    if [[ -z "$colors" || "$colors" -lt 24 ]]; then
        fail "screenshot is visually flat: colors=${colors:-unknown}"
    fi
    printf 'bytes=%s width=%s height=%s colors=%s hash=%s png_hash=%s\n' \
        "$bytes" "$width" "$height" "$colors" "$hash" "$png_hash"
}

echo "== launch real Cocoa Markdown window =="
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

printf 'state initial\n' >> "$CONTROL"
wait_log "SMOKE state label=initial"
INITIAL_STATE="$(grep -F 'SMOKE state label=initial' "$LOG" | tail -n 1)"
CONTENT="$(state_field content "$INITIAL_STATE")"
CONTENT_W="${CONTENT%x*}"
CONTENT_H="${CONTENT#*x}"
SCALE="$(state_field scale "$INITIAL_STATE")"
INITIAL_RENDER="$(state_field render "$INITIAL_STATE")"
if [[ "$CONTENT_W" != "$INITIAL_W" ]]; then
    fail "initial content width ${CONTENT_W}, expected ${INITIAL_W}"
fi
if [[ "$CONTENT_H" -lt "$((INITIAL_H - 64))" || "$CONTENT_H" -gt "$INITIAL_H" ]]; then
    fail "initial content height ${CONTENT_H}, expected ${INITIAL_H} or a small Aqua visible-frame clamp"
fi
if [[ "$SCALE" -lt 1 ]]; then
    fail "invalid backing scale $SCALE"
fi
if [[ "$INITIAL_RENDER" != "$RENDER_EXPECTED" ]]; then
    fail "initial present backend '$INITIAL_RENDER', expected '$RENDER_EXPECTED'"
fi
echo "PASS initial state $INITIAL_STATE"

printf 'a11y initial\n' >> "$CONTROL"
wait_log "SMOKE a11y label=initial json="
A11Y_JSON="$(sed -n 's/^SMOKE a11y label=initial json=//p' "$LOG" | tail -n 1)"
if [[ -z "$A11Y_JSON" ]]; then
    fail "accessibility snapshot initial is empty"
fi
if [[ "$A11Y_JSON" != *"NaxUI Markdown"* ]]; then
    fail "accessibility snapshot initial lacks the Markdown heading"
fi
echo "PASS a11y initial contains Markdown heading"

screencapture -x -o -l "$COCOA_WINDOW_ID" "$OUTDIR/initial.png"
INITIAL_SHOT="$(shot_stats "$OUTDIR/initial.png")"
INITIAL_SHOT_W="$(state_field width "$INITIAL_SHOT")"
INITIAL_SHOT_H="$(state_field height "$INITIAL_SHOT")"
if [[ "$INITIAL_SHOT_W" != "$((CONTENT_W * SCALE))" ]]; then
    fail "screenshot width $INITIAL_SHOT_W, expected $((CONTENT_W * SCALE))"
fi
if [[ "$INITIAL_SHOT_H" -le "$((CONTENT_H * SCALE))" ]]; then
    fail "screenshot lacks window chrome"
fi
cp "$OUTDIR/initial.png" "$SCREENSHOT"
echo "PASS screenshot $INITIAL_SHOT saved=$SCREENSHOT"

for artifact in initial.png initial.stats.txt app.log controls.txt; do
    cp "$OUTDIR/$artifact" "$EVIDENCE/$artifact"
done
{
    printf 'platform=macOS arm64\n'
    printf 'title=%s\n' "$TITLE"
    printf 'render=%s\n' "$INITIAL_RENDER"
    printf 'content=%s\n' "$CONTENT"
    printf 'scale=%s\n' "$SCALE"
    printf '%s\n' "$INITIAL_SHOT"
    printf 'png_sha256=%s\n' "$(shasum -a 256 "$OUTDIR/initial.png" | awk '{print $1}')"
    printf 'a11y_initial_contains_heading=1\n'
} > "$EVIDENCE/summary.txt"

printf 'close\n' >> "$CONTROL"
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
echo "macos-markdown-smoke artifact-dir=$OUTDIR"
echo "macos-markdown-smoke screenshot=$SCREENSHOT"
echo "macos-markdown-smoke evidence=$EVIDENCE"
