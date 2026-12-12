#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-linux/event-probe}"
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-linux/smoke/events}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Event Probe}"

if ! command -v xvfb-run >/dev/null 2>&1; then
    echo "error: xvfb-run is required for the Linux event smoke" >&2
    exit 2
fi
if ! command -v xdotool >/dev/null 2>&1; then
    echo "error: xdotool is required for the Linux event smoke" >&2
    exit 2
fi

mkdir -p "$OUTDIR"

if [[ -z "${DISPLAY:-}" ]]; then
    exec xvfb-run -a -s "-screen 0 900x700x24" "$0" "$@"
fi

if [[ ! -x "$BIN" ]]; then
    NAXUI_BUILD_SUPPORT_BINARIES=0 "$ROOT/scripts/build-native.sh" \
        "$ROOT/examples/event_probe/event_probe.n" "$BIN"
fi

TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-event-smoke.XXXXXX")"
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
    local backend_env="$2"
    local out="$TMPDIR_SMOKE/$name.out"
    local err="$TMPDIR_SMOKE/$name.err"

    env $backend_env "$BIN" >"$out" 2>"$err" &
    APP_PID=$!
    local window
    window="$(wait_for_window)"
    printf '%s-window=%s\n' "$name" "$window"
    focus_window "$window"
    sleep 0.4

    # Normal button: capture -> local -> bubble. Blocked button: capture only.
    xdotool mousemove --window "$window" 120 100 click 1
    sleep 0.5
    xdotool mousemove --window "$window" 120 170 click 1
    sleep 0.5

    kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    APP_PID=""

    if grep -E "GL shader setup failed|glCreateShader failed|BadWindow|Segmentation fault" \
            "$err" >/dev/null; then
        echo "error: $name emitted a runtime error" >&2
        cat "$err" >&2
        return 1
    fi
    grep -F '[event-probe] capture path=0.0.0 ' "$out" >/dev/null
    grep -F '[event-probe] local normal' "$out" >/dev/null
    grep -F '[event-probe] bubble path=0.0.0' "$out" >/dev/null
    grep -F '[event-probe] capture path=0.0.1 ' "$out" >/dev/null
    if grep -F '[event-probe] local blocked' "$out" >/dev/null; then
        echo "error: $name executed the blocked button after capture stop" >&2
        cat "$out" >&2
        return 1
    fi
    if grep -F '[event-probe] bubble path=0.0.1' "$out" >/dev/null; then
        echo "error: $name bubbled the stopped event" >&2
        cat "$out" >&2
        return 1
    fi
    if [[ "$(grep -c -F '[event-probe] capture path=' "$out")" != "2" ]]; then
        echo "error: $name expected exactly two capture callbacks" >&2
        cat "$out" >&2
        return 1
    fi

    awk '
        /\[event-probe\] capture path=0\.0\.0 / { if (step != 0) bad = 1; step = 1; next }
        /\[event-probe\] local normal/          { if (step != 1) bad = 1; step = 2; next }
        /\[event-probe\] bubble path=0\.0\.0/  { if (step != 2) bad = 1; step = 3; next }
        /\[event-probe\] capture path=0\.0\.1 / { if (step != 3) bad = 1; step = 4; next }
        END { if (step != 4) bad = 1; exit bad }
    ' "$out"

    cp "$out" "$OUTDIR/$name.out"
    cp "$err" "$OUTDIR/$name.err"
    printf '%s-event-propagation=PASS\n' "$name"
}

run_backend gtk ""
run_backend x11 "NAXUI_NATIVE=x11"

echo "event-linux-smoke PASS"
echo "artifacts=$OUTDIR"
