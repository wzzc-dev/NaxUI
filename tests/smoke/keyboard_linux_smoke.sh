#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-linux/keyboard-probe}"
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-linux/smoke/keyboard}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Keyboard Probe}"

if ! command -v xvfb-run >/dev/null 2>&1; then
    echo "error: xvfb-run is required for the Linux keyboard smoke" >&2
    exit 2
fi
if ! command -v xdotool >/dev/null 2>&1; then
    echo "error: xdotool is required for the Linux keyboard smoke" >&2
    exit 2
fi

mkdir -p "$OUTDIR"

if [[ -z "${DISPLAY:-}" ]]; then
    exec xvfb-run -a -s "-screen 0 900x700x24" "$0" "$@"
fi

if [[ ! -x "$BIN" ]]; then
    NAXUI_BUILD_SUPPORT_BINARIES=0 "$ROOT/scripts/build-native.sh" \
        "$ROOT/examples/keyboard_probe/keyboard_probe.n" "$BIN"
fi

TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-keyboard-smoke.XXXXXX")"
APP_PID=""

cleanup() {
    if [[ -n "$APP_PID" ]]; then
        kill "$APP_PID" 2>/dev/null || true
    fi
    rm -rf "$TMPDIR_SMOKE"
}
trap cleanup EXIT

wait_for_window() {
    local deadline=$((SECONDS + 30))
    local id=""
    while (( SECONDS < deadline )); do
        id="$(xdotool search --onlyvisible --name "$TITLE" 2>/dev/null | tail -1 || true)"
        if [[ -n "$id" ]]; then
            printf '%s\n' "$id"
            return 0
        fi
        sleep 0.1
    done
    return 1
}

focus_window() {
    local window="$1"
    local deadline=$((SECONDS + 10))
    while (( SECONDS < deadline )); do
        if xdotool windowfocus --sync "$window" 2>/dev/null; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

run_backend() {
    local name="$1"
    local out="$TMPDIR_SMOKE/$name.out"
    local err="$TMPDIR_SMOKE/$name.err"
    local backend_env="$2"

    env $backend_env "$BIN" >"$out" 2>"$err" &
    APP_PID=$!
    local window
    window="$(wait_for_window)"
    printf '%s-window=%s\n' "$name" "$window"
    focus_window "$window"
    sleep 0.3
    xdotool key Tab
    sleep 0.4
    xdotool key Return
    sleep 1
    kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    APP_PID=""

    if grep -E "GL shader setup failed|glCreateShader failed|BadWindow" \
            "$err" >/dev/null; then
        echo "error: $name emitted a GL/X11 runtime error" >&2
        cat "$err" >&2
        return 1
    fi
    grep -F 'keyboard-probe down=1 ups=0 clicks=0 last=13 direction=down' \
        "$out" >/dev/null
    grep -F 'keyboard-probe down=1 ups=1 clicks=0 last=13 direction=up' \
        "$out" >/dev/null
    cp "$out" "$OUTDIR/$name.out"
    cp "$err" "$OUTDIR/$name.err"
    printf '%s-key-bridge=PASS\n' "$name"
}

run_backend gtk ""
run_backend x11 "NAXUI_NATIVE=x11"

echo "keyboard-linux-smoke PASS"
echo "artifacts=$OUTDIR"
