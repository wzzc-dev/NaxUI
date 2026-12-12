#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-linux/multiwindow}"
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-linux/smoke/multiwindow}"
CAPTURE_TITLE_A="${NAXUI_SMOKE_TITLE_A:-NaxUI Multi-Window A}"
CAPTURE_TITLE_B="${NAXUI_SMOKE_TITLE_B:-NaxUI Multi-Window B}"

if [[ ! -x "$BIN" ]]; then
    echo "error: multiwindow binary not found at $BIN" >&2
    echo "       build examples/multiwindow/multiwindow.n under X11/GTK first" >&2
    exit 2
fi
if ! command -v xvfb-run >/dev/null 2>&1; then
    echo "error: xvfb-run is required for the Linux multi-window smoke" >&2
    exit 2
fi

mkdir -p "$OUTDIR"

if [[ -z "${DISPLAY:-}" ]]; then
    exec xvfb-run -a -s "-screen 0 1600x1000x24" "$0" "$@"
fi

TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-multiwindow-smoke.XXXXXX")"
APP_PID=""

cleanup() {
    if [[ -n "$APP_PID" ]]; then
        kill "$APP_PID" 2>/dev/null || true
    fi
    rm -rf "$TMPDIR_SMOKE"
}
trap cleanup EXIT

gcc -O2 -Wall -Wextra -o "$TMPDIR_SMOKE/x11_ctl" \
    "$ROOT/tests/smoke/x11_ctl.c" -lX11

NAXUI_GL_DEBUG=1 "$BIN" >"$TMPDIR_SMOKE/app.out" 2>"$TMPDIR_SMOKE/app.err" &
APP_PID=$!

wait_for_title() {
    local title="$1"
    local deadline=$((SECONDS + 30))
    local id=""
    while (( SECONDS < deadline )); do
        id="$("$TMPDIR_SMOKE/x11_ctl" find "$title" 2>/dev/null || true)"
        if [[ -n "$id" ]]; then
            printf '%s\n' "$id"
            return 0
        fi
        sleep 0.1
    done
    return 1
}

wait_for_colors() {
    local id="$1"
    local deadline=$((SECONDS + 20))
    while (( SECONDS < deadline )); do
        if "$TMPDIR_SMOKE/x11_ctl" colors "$id" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

wait_for_close() {
    local title="$1"
    local deadline=$((SECONDS + 15))
    while (( SECONDS < deadline )); do
        if ! "$TMPDIR_SMOKE/x11_ctl" find "$title" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

WINDOW_A="$(wait_for_title "$CAPTURE_TITLE_A")"
WINDOW_B="$(wait_for_title "$CAPTURE_TITLE_B")"
printf 'window-a=%s\nwindow-b=%s\n' "$WINDOW_A" "$WINDOW_B"

"$TMPDIR_SMOKE/x11_ctl" move "$WINDOW_A" 0 0
"$TMPDIR_SMOKE/x11_ctl" move "$WINDOW_B" 520 0
wait_for_colors "$WINDOW_A"
wait_for_colors "$WINDOW_B"
"$TMPDIR_SMOKE/x11_ctl" colors "$WINDOW_A"
"$TMPDIR_SMOKE/x11_ctl" colors "$WINDOW_B"

gcc -O2 -Wall -Wextra -o "$TMPDIR_SMOKE/x11_capture" \
    "$ROOT/tests/smoke/x11_capture.c" -lX11 -lpng
"$TMPDIR_SMOKE/x11_capture" "$WINDOW_A" "$OUTDIR/window-a.png"
"$TMPDIR_SMOKE/x11_capture" "$WINDOW_B" "$OUTDIR/window-b.png"

"$TMPDIR_SMOKE/x11_ctl" close "$WINDOW_A"
wait_for_close "$CAPTURE_TITLE_A"
"$TMPDIR_SMOKE/x11_ctl" colors "$WINDOW_B"
"$TMPDIR_SMOKE/x11_capture" "$WINDOW_B" "$OUTDIR/window-b-after-a-close.png"

"$TMPDIR_SMOKE/x11_ctl" close "$WINDOW_B"
set +e
wait "$APP_PID"
STATUS=$?
set -e
printf 'app_exit=%d\n' "$STATUS"

cp "$TMPDIR_SMOKE/app.out" "$OUTDIR/app.out"
cp "$TMPDIR_SMOKE/app.err" "$OUTDIR/app.err"
if grep -E "GL shader setup failed|glCreateShader failed|GtkGLArea context is not available|BadWindow" \
        "$TMPDIR_SMOKE/app.err" >/dev/null; then
    echo "error: multi-window runtime emitted a GL/GTK error" >&2
    cat "$TMPDIR_SMOKE/app.err" >&2
    exit 1
fi
grep -F "Linux GTK multi-window enabled for window id 1" "$TMPDIR_SMOKE/app.err" >/dev/null

echo "multiwindow-linux-smoke PASS"
echo "artifacts=$OUTDIR"
exit "$STATUS"
