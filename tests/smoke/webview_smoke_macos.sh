#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REQUIRE=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        -Require|--require)
            REQUIRE=1
            ;;
        -h|--help)
            echo "usage: $0 [-Require|--require]"
            exit 0
            ;;
        *)
            echo "error: unknown argument: $1" >&2
            exit 2
            ;;
    esac
    shift
done

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: the macOS WebView smoke must run on macOS" >&2
    exit 2
fi

OUTDIR="${NAXUI_WEBVIEW_SMOKE_OUTDIR:-$ROOT/build-macos/smoke/webview}"
if [[ -n "${NAXUI_WEBVIEW_SMOKE_ARTIFACT_DIR:-}" ]]; then
    OUTDIR="${NAXUI_WEBVIEW_SMOKE_ARTIFACT_DIR}"
fi
mkdir -p "$OUTDIR"
OUTDIR="$(cd "$OUTDIR" && pwd -P)"
BIN="$OUTDIR/webview_runtime_smoke"
WCTL="$OUTDIR/macos_window_ctl"
LOG="$OUTDIR/webview.log"
PNG="$OUTDIR/webview-runtime.png"
BMP="$OUTDIR/webview-runtime.bmp"
STATS="$OUTDIR/webview-runtime.stats.txt"
CAPTURE_ERR="$OUTDIR/screencapture.err"
EXIT_FILE="$OUTDIR/exit.$$"
DOWNLOAD_ROOT="$OUTDIR/downloads"
PRINT_ROOT="$OUTDIR/print"
DROP_ROOT="$OUTDIR/drops"
PROTOCOL_ROOT="$OUTDIR/protocols"
OUTSIDE_ROOT="$OUTDIR/outside"
HTTP_PORT_FILE="$OUTDIR/http.port"
HTTP_LOG="$OUTDIR/http.log"
PDF="$PRINT_ROOT/typed-smoke.pdf"
TITLE="NaxUI Typed WebView Runtime Smoke"
unlink "$EXIT_FILE" 2>/dev/null || true
mkdir -p "$DOWNLOAD_ROOT" "$PRINT_ROOT" "$DROP_ROOT" "$PROTOCOL_ROOT" \
    "$OUTSIDE_ROOT"
cp "$ROOT/tests/webview_runtime/typed_smoke.html" "$PROTOCOL_ROOT/index.html"
printf 'protocol-ok\n' >"$PROTOCOL_ROOT/data.txt"
printf 'allowed-drop\n' >"$DROP_ROOT/allowed.txt"
printf 'outside-secret\n' >"$OUTSIDE_ROOT/secret.txt"
ln -sfn "$OUTSIDE_ROOT/secret.txt" "$DROP_ROOT/link.txt"
unlink "$PDF" 2>/dev/null || true
unlink "$DOWNLOAD_ROOT/ok.bin" 2>/dev/null || true
unlink "$DOWNLOAD_ROOT/large.bin" 2>/dev/null || true
unlink "$DOWNLOAD_ROOT/slow.bin" 2>/dev/null || true
unlink "$HTTP_PORT_FILE" 2>/dev/null || true
PROTOCOL_ROOT_B64="$(printf '%s' "$PROTOCOL_ROOT" | base64 |
    tr -d '\n' | tr '+/' '-_' | tr -d '=')"

for tool in screencapture sips xcrun python3 stat base64; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the macOS WebView smoke" >&2
        exit 2
    fi
done

cleanup() {
    if [[ -n "${APP_PID:-}" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
    if [[ -n "${HTTP_PID:-}" ]] && kill -0 "$HTTP_PID" 2>/dev/null; then
        kill "$HTTP_PID" 2>/dev/null || true
        wait "$HTTP_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

fail() {
    echo "FAIL $*" >&2
    echo "---- webview.log ----" >&2
    cat "$LOG" >&2 || true
    if [[ -s "$CAPTURE_ERR" ]]; then
        echo "---- screencapture.err ----" >&2
        cat "$CAPTURE_ERR" >&2
    fi
    exit 1
}

skip_environmental() {
    local reason="$1"
    if [[ "$REQUIRE" == "1" ]]; then
        fail "$reason (required run)"
    fi
    echo "SKIP macOS WebView runtime evidence: $reason"
    echo "     Re-run with -Require/--require on a logged-in Aqua session with Screen Recording access."
    exit 0
}

echo "== build WebView target =="
bash "$ROOT/scripts/build-webview.sh" \
    "$ROOT/tests/webview_runtime/webview_runtime.n" "$BIN"
echo "== compile Cocoa window probe =="
xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
    "$ROOT/tests/smoke/macos_window_ctl.m" \
    -framework Cocoa -framework CoreGraphics -o "$WCTL"

file "$BIN"
file "$BIN" | grep -F "Mach-O 64-bit executable arm64"
strings "$BIN" | grep -F "webview-macos-wkwebview" >/dev/null

: >"$LOG"
: >"$CAPTURE_ERR"
: >"$HTTP_LOG"
python3 "$ROOT/tests/smoke/webview_typed_http_server.py" \
    --port-file "$HTTP_PORT_FILE" >"$HTTP_LOG" 2>&1 &
HTTP_PID=$!
for _ in $(seq 1 200); do
    [[ -s "$HTTP_PORT_FILE" ]] && break
    if ! kill -0 "$HTTP_PID" 2>/dev/null; then
        cat "$HTTP_LOG" >&2
        fail "typed HTTP fixture server exited before publishing its port"
    fi
    sleep 0.05
done
if [[ ! -s "$HTTP_PORT_FILE" ]]; then
    fail "typed HTTP fixture server did not publish a port"
fi
HTTP_PORT="$(python3 -c \
    'import json,sys; print(json.load(open(sys.argv[1]))["port"])' \
    "$HTTP_PORT_FILE")"
if [[ ! "$HTTP_PORT" =~ ^[0-9]+$ ]]; then
    fail "typed HTTP fixture server returned an invalid port"
fi
echo "PASS typed HTTP fixture origin=http://127.0.0.1:$HTTP_PORT"
echo "== launch real WKWebView window =="
(
    cd "$OUTDIR"
    exec env \
        NAXUI_WEBVIEW_EXIT_FILE="$EXIT_FILE" \
        NAXUI_WEBVIEW_REQUIRE_EVAL_RESULT=1 \
        NAXUI_WEBVIEW_SMOKE_TYPED=1 \
        NAXUI_WEBVIEW_SMOKE_HTTP_PORT="$HTTP_PORT" \
        NAXUI_WEBVIEW_SMOKE_DOWNLOAD_ROOT="$DOWNLOAD_ROOT" \
        NAXUI_WEBVIEW_SMOKE_PRINT_ROOT="$PRINT_ROOT" \
        NAXUI_WEBVIEW_SMOKE_DROP_ROOT="$DROP_ROOT" \
        NAXUI_WEBVIEW_SMOKE_DROP_SYMLINK="$DROP_ROOT/link.txt" \
        NAXUI_WEBVIEW_SMOKE_OUTSIDE_ROOT="$OUTSIDE_ROOT" \
        NAXUI_WEBVIEW_SMOKE_PROTOCOL_ROOT="$PROTOCOL_ROOT" \
        NAXUI_WEBVIEW_SMOKE_PROTOCOL_ROOT_B64="$PROTOCOL_ROOT_B64" \
        "$BIN" >"$LOG" 2>&1
) &
APP_PID=$!

for _ in $(seq 1 600); do
    grep -Fq '[webview-smoke] ready' "$LOG" && break
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        cat "$LOG" >&2
        if grep -Fq 'No active CoreGraphics display' "$LOG"; then
            skip_environmental "no active CoreGraphics/Aqua display"
        fi
        fail "WebView smoke exited before reporting ready"
    fi
    sleep 0.1
done
if ! grep -Fq '[webview-smoke] ready' "$LOG"; then
    fail "WebView smoke did not report ready"
fi

WINDOW_ID="$(sed -n 's/.*macOS .* window id=\([0-9][0-9]*\).*/\1/p' "$LOG" |
    tail -n 1)"
if [[ -z "$WINDOW_ID" ]]; then
    fail "backend did not report a real NSWindow id"
fi

WINDOW_LINE=""
for _ in $(seq 1 50); do
    if WINDOW_LINE="$("$WCTL" find "$APP_PID" "$TITLE" 2>/dev/null)"; then
        break
    fi
    sleep 0.1
done
if [[ -z "$WINDOW_LINE" ]]; then
    fail "CGWindowList did not find the on-screen WebView window"
fi
WINDOW_FOUND="$(sed -n 's/.*window=\([0-9][0-9]*\).*/\1/p' <<<"$WINDOW_LINE")"
WINDOW_ONSCREEN="$(sed -n 's/.*onscreen=\([0-9][0-9]*\).*/\1/p' <<<"$WINDOW_LINE")"
if [[ "$WINDOW_FOUND" != "$WINDOW_ID" || "$WINDOW_ONSCREEN" != "1" ]]; then
    fail "CGWindowList mismatch: ${WINDOW_LINE}"
fi
echo "PASS window id=$WINDOW_ID onscreen=1 $WINDOW_LINE"

sleep 0.5
if ! screencapture -x -o -l "$WINDOW_ID" "$PNG" 2>"$CAPTURE_ERR"; then
    if grep -Eiq 'not authorized|permission|screen recording|display' "$CAPTURE_ERR"; then
        skip_environmental "screencapture could not access the real window"
    fi
    fail "screencapture -l $WINDOW_ID failed"
fi
if [[ ! -s "$PNG" ]] || ! file "$PNG" | grep -q 'PNG image data'; then
    fail "real-window screenshot is not a non-empty PNG"
fi
PNG_BYTES="$(stat -f%z "$PNG")"
if [[ "$PNG_BYTES" -lt 10000 ]]; then
    fail "real-window screenshot is too small: ${PNG_BYTES} bytes"
fi
PNG_W="$(sips -g pixelWidth "$PNG" | awk '/pixelWidth/{print $2}')"
PNG_H="$(sips -g pixelHeight "$PNG" | awk '/pixelHeight/{print $2}')"
if [[ -z "$PNG_W" || -z "$PNG_H" || "$PNG_W" -lt 560 || "$PNG_H" -lt 480 ]]; then
    fail "real-window screenshot dimensions are weak: ${PNG_W:-unknown}x${PNG_H:-unknown}"
fi
sips -s format bmp "$PNG" --out "$BMP" >/dev/null
python3 "$ROOT/tests/smoke/macos_bmp_stats.py" "$BMP" >"$STATS"
COLORS="$(sed -n 's/^colors=//p' "$STATS")"
PIXEL_HASH="$(sed -n 's/^sha256=//p' "$STATS")"
PNG_HASH="$(shasum -a 256 "$PNG" | awk '{print $1}')"
if [[ -z "$COLORS" || "$COLORS" -lt 20 ]]; then
    fail "real-window screenshot is visually flat: colors=${COLORS:-unknown}"
fi
if [[ -z "$PIXEL_HASH" || ${#PIXEL_HASH} -ne 64 ||
      -z "$PNG_HASH" || ${#PNG_HASH} -ne 64 ]]; then
    fail "real-window screenshot hashes were not produced"
fi
echo "PASS screenshot bytes=$PNG_BYTES width=$PNG_W height=$PNG_H colors=$COLORS" \
    "pixel-sha256=$PIXEL_HASH png-sha256=$PNG_HASH path=$PNG"

for _ in $(seq 1 1200); do
    grep -Fq '[webview-smoke] typed=complete' "$LOG" && break
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        cat "$LOG" >&2
        fail "typed WebView smoke exited before completing"
    fi
    sleep 0.1
done
if ! grep -Fq '[webview-smoke] typed=complete' "$LOG"; then
    cat "$LOG" >&2
    fail "typed WebView smoke did not complete"
fi

for marker in \
    '[webview-smoke] runtime=ready visible=1' \
    '[webview-smoke] window-visible=1' \
    '[webview-smoke] page->native=page-ready' \
    '[webview-smoke] eval=eval:42' \
    '[webview-smoke] last-eval=42' \
    '[webview-smoke] native->page=ack:native->page' \
    '[webview-smoke] native->page-2=ack:native->page-2' \
    '[webview-smoke] listener=naxui-message detail=native->page' \
    '[webview-smoke] typed-echo=typed' \
    '[webview-smoke] typed-event-page-to-host=host.event' \
    '[webview-smoke] typed-host-ping=pong' \
    '[webview-smoke] typed-event-host-to-page=7' \
    '[webview-smoke] typed-event-after-unsubscribe=denied' \
    '[webview-smoke] typed-event-unsubscribe=no-extra' \
    '[webview-smoke] typed-permission=camera:allow microphone:deny absent:deny' \
    '[webview-smoke] typed-protocol=served denied-missing' \
    '[webview-smoke] typed-print=ok' \
    '[webview-smoke] typed-download=allow deny cancel' \
    '[webview-smoke] typed-drop-outside=denied' \
    '[webview-smoke] typed-drop-symlink=denied' \
    '[webview-smoke] typed-drop=allow outside-deny symlink-deny' \
    '[webview-smoke] typed-navigation=allowlisted deny malformed window-blocked' \
    '[webview-smoke] typed-navigation-loaded=http://127.0.0.1:'"$HTTP_PORT"'/allowed.html' \
    '[webview-smoke] typed=complete'; do
    if ! grep -Fq "$marker" "$LOG"; then
        fail "missing WebView marker: $marker"
    fi
done

if [[ ! -s "$PDF" ]]; then
    fail "print.pdf did not create a non-empty PDF"
fi
if ! head -c 5 "$PDF" | grep -Fq '%PDF-'; then
    fail "print.pdf output does not start with a PDF header"
fi
DOWNLOAD_BYTES="$(stat -f%z "$DOWNLOAD_ROOT/ok.bin" 2>/dev/null || echo 0)"
if [[ "$DOWNLOAD_BYTES" -ne 12 ]]; then
    fail "allowed download has unexpected size: $DOWNLOAD_BYTES"
fi
if [[ -e "$DOWNLOAD_ROOT/large.bin" || -e "$DOWNLOAD_ROOT/slow.bin" ]]; then
    fail "rejected or cancelled downloads left destination files"
fi
if [[ "$(cat "$PROTOCOL_ROOT/data.txt")" != "protocol-ok" ]]; then
    fail "custom protocol fixture was not served intact"
fi
echo "PASS artifacts pdf=$(stat -f%z "$PDF") download=$DOWNLOAD_BYTES" \
    "protocol=$(wc -c <"$PROTOCOL_ROOT/data.txt" | tr -d ' ') bytes"

touch "$EXIT_FILE"
for _ in $(seq 1 100); do
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if ! wait "$APP_PID"; then
    cat "$LOG" >&2
    fail "WebView smoke exited with a failure status"
fi
APP_PID=""
if ! grep -Fq '[webview-smoke] clean-exit' "$LOG"; then
    fail "WebView smoke did not report a clean destroy"
fi

grep -F 'webview: webview-macos-wkwebview ' "$LOG"
grep -E '^\[webview-smoke\]' "$LOG"
echo "SUMMARY PASS: real WKWebView window, typed request/response, host callbacks," \
    "events, navigation policy, downloads, permissions, print, custom protocol," \
    "dropped files, legacy compatibility, screenshot validated, clean-exit"
