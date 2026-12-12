#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_ATSPI_BIN:?}"
CAPTURE="${NAXUI_ATSPI_CAPTURE:?}"
SELECTION_PROBE="${NAXUI_ATSPI_SELECTION_PROBE:?}"
ARTIFACT_DIR="${NAXUI_ATSPI_ARTIFACT_DIR:?}"
TMPDIR_SMOKE="${NAXUI_ATSPI_TMP:?}"
TITLE="NaxUI A11y Runtime Probe"
SELECTION_TITLE="NaxUI AT-SPI Selection Probe"
APP_LOG="$ARTIFACT_DIR/atspi-native.log"
TREE_LOG="$ARTIFACT_DIR/atspi-tree.log"
PNG="$ARTIFACT_DIR/atspi-native.png"
SELECTION_LOG="$ARTIFACT_DIR/atspi-selection-native.log"
SELECTION_QUERY_LOG="$ARTIFACT_DIR/atspi-selection.log"
WRITE_LOG="$ARTIFACT_DIR/atspi-text-write.log"
SELECTION_EXIT="$TMPDIR_SMOKE/selection-exit"

cleanup() {
    if [[ -n "${APP_PID:-}" ]]; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
    if [[ -n "${SELECTION_PID:-}" ]]; then
        kill "$SELECTION_PID" 2>/dev/null || true
        wait "$SELECTION_PID" 2>/dev/null || true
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

python3 "$ROOT/tests/smoke/atspi_text_write_probe.py" "$TITLE" \
    | tee "$WRITE_LOG"
grep -F "atspi-write: PASS" "$WRITE_LOG"
printf 'atspi-smoke write=%s\n' "$WRITE_LOG"

NO_AT_BRIDGE=0 NAXUI_SELECTION_TITLE="$SELECTION_TITLE" \
NAXUI_SELECTION_EXIT_FILE="$SELECTION_EXIT" \
    "$SELECTION_PROBE" >"$SELECTION_LOG" 2>&1 &
SELECTION_PID=$!
for _ in $(seq 1 300); do
    if grep -Fq "selection-probe: phase=reverse" "$SELECTION_LOG"; then
        break
    fi
    if ! kill -0 "$SELECTION_PID" 2>/dev/null; then
        cat "$SELECTION_LOG" >&2
        echo "error: AT-SPI selection probe exited before becoming ready" >&2
        exit 1
    fi
    sleep 0.1
done
if ! grep -Fq "selection-probe: phase=reverse" "$SELECTION_LOG"; then
    cat "$SELECTION_LOG" >&2
    echo "error: AT-SPI selection probe did not publish its first state" >&2
    exit 1
fi

python3 "$ROOT/tests/smoke/atspi_selection_probe.py" "$SELECTION_TITLE" \
    | tee "$SELECTION_QUERY_LOG"
grep -F "atspi-selection: PASS" "$SELECTION_QUERY_LOG"
touch "$SELECTION_EXIT"
for _ in $(seq 1 100); do
    if ! kill -0 "$SELECTION_PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if ! wait "$SELECTION_PID"; then
    cat "$SELECTION_LOG" >&2
    echo "error: AT-SPI selection probe exited with a failure status" >&2
    exit 1
fi
SELECTION_PID=""
grep -E 'selection-probe: phase=' "$SELECTION_LOG"
printf 'atspi-selection-smoke native=%s query=%s\n' \
    "$SELECTION_LOG" "$SELECTION_QUERY_LOG"
