#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_ATSPI_BIN:?}"
CAPTURE="${NAXUI_ATSPI_CAPTURE:?}"
ARTIFACT_DIR="${NAXUI_ATSPI_ARTIFACT_DIR:?}"
TMPDIR_SMOKE="${NAXUI_ATSPI_TMP:?}"
TITLE="NaxUI A11y Runtime Probe"
APP_LOG="$ARTIFACT_DIR/atspi-native.log"
TREE_LOG="$ARTIFACT_DIR/atspi-tree.log"
PNG="$ARTIFACT_DIR/atspi-native.png"

cleanup() {
    if [[ -n "${APP_PID:-}" ]]; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

for _ in $(seq 1 100); do
    if dbus-send --session --print-reply --dest=org.a11y.Bus \
        /org/a11y/bus org.a11y.Bus.GetAddress >"$TMPDIR_SMOKE/bus-address" 2>"$TMPDIR_SMOKE/bus.err"; then
        break
    fi
    sleep 0.1
done
if [[ ! -s "$TMPDIR_SMOKE/bus-address" ]]; then
    cat "$TMPDIR_SMOKE/bus.err" >&2
    echo "error: AT-SPI D-Bus did not become available" >&2
    exit 1
fi

NO_AT_BRIDGE=0 NAXUI_NATIVE=gtk "$BIN" >"$APP_LOG" 2>&1 &
APP_PID=$!
WINDOW=""
for _ in $(seq 1 150); do
    WINDOW="$(xdotool search --name "$TITLE" 2>/dev/null | head -n 1 || true)"
    if [[ -n "$WINDOW" ]]; then
        break
    fi
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        cat "$APP_LOG" >&2
        echo "error: AT-SPI guest exited before creating its window" >&2
        exit 1
    fi
    sleep 0.1
done
if [[ -z "$WINDOW" ]]; then
    cat "$APP_LOG" >&2
    echo "error: AT-SPI guest window did not appear" >&2
    exit 1
fi
WINDOW_ID="$(printf '0x%x' "$WINDOW")"

python3 "$ROOT/tests/smoke/atspi_a11y_probe.py" "$TITLE" "你好 41" "你好 42" \
    | tee "$TREE_LOG"
grep -F "atspi: PASS" "$TREE_LOG"
grep -F "atspi: textbox role='entry' name='名字' value='你好 42'" "$TREE_LOG"
grep -F "atspi: action-result before='你好 41' after='你好 42'" "$TREE_LOG"
"$CAPTURE" "$WINDOW_ID" "$PNG"
printf 'atspi-smoke tree=%s screenshot=%s\n' "$TREE_LOG" "$PNG"
