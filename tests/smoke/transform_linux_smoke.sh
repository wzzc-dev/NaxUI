#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-linux/transform-probe}"
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-linux/smoke/transform}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Transform Probe}"
CC="${CC:-gcc}"
TOL="${NAXUI_SMOKE_COLOR_TOLERANCE:-24}"

GTK_STATUS="FAIL"
X11_STATUS="FAIL"
CAIRO_STATUS="FAIL"
FAILED=0
APP_PID=""
WID=""
BACKEND_DIR=""
STARTED=0

fail() {
    echo "FAIL: $*"
    FAILED=1
}

pass() {
    echo "PASS: $*"
}

skip() {
    echo "SKIP: $*"
}

cleanup() {
    if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        kill "$APP_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

if [[ ! -x "$BIN" ]]; then
    echo "error: transform probe not found at $BIN" >&2
    echo "       build examples/transform_probe/transform_probe.n first" >&2
    exit 2
fi
if ! command -v xvfb-run >/dev/null 2>&1; then
    echo "error: xvfb-run is required for the Linux transform smoke" >&2
    exit 2
fi
if [[ -z "${DISPLAY:-}" ]]; then
    exec xvfb-run -a -s "-screen 0 1280x1024x24 +extension GLX +render" \
        "$0" "$@"
fi
for tool in xdotool xwininfo; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the Linux transform smoke" >&2
        exit 2
    fi
done

mkdir -p "$OUTDIR"
CAPTURE="$OUTDIR/x11_capture"
if ! "$CC" -O2 -Wall -Wextra -o "$CAPTURE" \
        "$ROOT/tests/smoke/x11_capture.c" -lX11 -lpng; then
    echo "error: could not build x11_capture" >&2
    exit 2
fi

window_id() {
    xdotool search --name "$TITLE" 2>/dev/null | head -1 || true
}

wait_for_window() {
    local deadline=$((SECONDS + 30))
    while (( SECONDS < deadline )); do
        WID="$(window_id)"
        if [[ -n "$WID" ]]; then
            return 0
        fi
        if ! kill -0 "$APP_PID" 2>/dev/null; then
            return 1
        fi
        sleep 0.1
    done
    return 2
}

wait_for_no_window() {
    local deadline=$((SECONDS + 10))
    while (( SECONDS < deadline )); do
        if [[ -z "$(window_id)" ]]; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

stop_backend() {
    if [[ -n "$APP_PID" ]]; then
        kill "$APP_PID" 2>/dev/null || true
        local deadline=$((SECONDS + 5))
        while (( SECONDS < deadline )) && kill -0 "$APP_PID" 2>/dev/null; do
            sleep 0.1
        done
        if kill -0 "$APP_PID" 2>/dev/null; then
            kill -9 "$APP_PID" 2>/dev/null || true
        fi
        wait "$APP_PID" 2>/dev/null || true
        APP_PID=""
    fi
    wait_for_no_window || true
    WID=""
}

start_backend() {
    local backend="$1"
    BACKEND_DIR="$OUTDIR/$backend"
    mkdir -p "$BACKEND_DIR"
    : >"$BACKEND_DIR/app.out"
    : >"$BACKEND_DIR/app.err"
    env DISPLAY="$DISPLAY" NAXUI_NATIVE="$backend" NAXUI_GL_DEBUG=1 \
        "$BIN" >"$BACKEND_DIR/app.out" 2>"$BACKEND_DIR/app.err" &
    APP_PID=$!
    local status=0
    wait_for_window || status=$?
    return "$status"
}

dump_logs() {
    echo "--- stdout ---"
    cat "$BACKEND_DIR/app.out" 2>/dev/null || true
    echo "--- stderr ---"
    cat "$BACKEND_DIR/app.err" 2>/dev/null || true
}

check_marker() {
    local backend="$1"
    local marker="$2"
    local deadline=$((SECONDS + 10))
    while (( SECONDS < deadline )); do
        if grep -Fq "$marker" "$BACKEND_DIR/app.err"; then
            pass "$backend backend marker: $marker"
            return 0
        fi
        if ! kill -0 "$APP_PID" 2>/dev/null; then
            break
        fi
        sleep 0.05
    done
    fail "$backend backend marker missing: $marker"
    dump_logs
}

rgb_hex() {
    local coordinate="$1"
    local samples="$2"
    local x="${coordinate%,*}"
    local y="${coordinate#*,}"
    local line
    line="$(printf '%s\n' "$samples" | grep -F "x=$x y=$y rgb=#" | head -1 || true)"
    if [[ -z "$line" ]]; then
        printf ''
        return 1
    fi
    printf '%s' "${line##*rgb=#}"
}

check_color() {
    local backend="$1"
    local coordinate="$2"
    local expected="$3"
    local label="$4"
    local samples="$5"
    local actual
    if ! actual="$(rgb_hex "$coordinate" "$samples")" || [[ -z "$actual" ]]; then
        fail "$backend $label missing sample at $coordinate"
        return
    fi
    if [[ ! "$actual" =~ ^[0-9a-fA-F]{6}$ ]]; then
        fail "$backend $label malformed sample rgb=#$actual at $coordinate"
        return
    fi
    local er=$((16#${expected:0:2}))
    local eg=$((16#${expected:2:2}))
    local eb=$((16#${expected:4:2}))
    local ar=$((16#${actual:0:2}))
    local ag=$((16#${actual:2:2}))
    local ab=$((16#${actual:4:2}))
    local dr=$((ar - er))
    local dg=$((ag - eg))
    local db=$((ab - eb))
    dr=${dr#-}
    dg=${dg#-}
    db=${db#-}
    if (( dr <= TOL && dg <= TOL && db <= TOL )); then
        pass "$backend $label at $coordinate rgb=#$actual (expected #$expected)"
    else
        fail "$backend $label at $coordinate rgb=#$actual (expected #$expected, tolerance $TOL)"
    fi
}

poll_click() {
    local expected="$1"
    local deadline=$((SECONDS + 10))
    local current=""
    while (( SECONDS < deadline )); do
        current="$(grep -oE 'transform-probe click=[0-9]+' \
            "$BACKEND_DIR/app.out" 2>/dev/null | tail -1 | cut -d= -f2 || true)"
        if [[ -n "$current" ]] && (( current >= expected )); then
            printf '%s\n' "$current"
            return 0
        fi
        if ! kill -0 "$APP_PID" 2>/dev/null; then
            return 1
        fi
        sleep 0.1
    done
    return 1
}

last_click() {
    grep -oE 'transform-probe click=[0-9]+' \
        "$BACKEND_DIR/app.out" 2>/dev/null | tail -1 | cut -d= -f2 || true
}

run_checks() {
    local backend="$1"
    local marker="$2"
    check_marker "$backend" "$marker"

    local geometry
    geometry="$(xwininfo -id "$WID" 2>/dev/null || true)"
    local width height
    width="$(awk '/Width:/{print $2; exit}' <<<"$geometry")"
    height="$(awk '/Height:/{print $2; exit}' <<<"$geometry")"
    if [[ "$width" == "640" && "$height" == "560" ]]; then
        pass "$backend window geometry 640x560"
    else
        fail "$backend window geometry ${width:-unknown}x${height:-unknown} (expected 640x560)"
    fi

    xdotool mousemove 0 0 >/dev/null 2>&1 || true
    sleep 0.2
    if "$CAPTURE" "$TITLE" "$BACKEND_DIR/window.png" \
            >"$BACKEND_DIR/capture.log" 2>"$BACKEND_DIR/capture.err"; then
        pass "$backend screenshot saved"
    else
        fail "$backend screenshot capture failed"
        cat "$BACKEND_DIR/capture.err" 2>/dev/null || true
    fi

    local samples=""
    if samples="$("$CAPTURE" --sample "$TITLE" \
            184,94 94,94 374,94 334,64 114,264 64,234 134,294 \
            144,384 110,350 84,364 34,474 440,410 \
            2>"$BACKEND_DIR/sample.err")"; then
        printf '%s\n' "$samples" >"$BACKEND_DIR/samples.txt"
    else
        fail "$backend pixel sampling failed"
        cat "$BACKEND_DIR/sample.err" 2>/dev/null || true
        samples=""
    fi

    check_color "$backend" "184,94"  "ff4040" "translate target" "$samples"
    check_color "$backend" "94,94"   "141820" "translate original position" "$samples"
    check_color "$backend" "374,94"  "4080ff" "rotate target" "$samples"
    check_color "$backend" "334,64"  "141820" "rotate original orientation" "$samples"
    check_color "$backend" "114,264" "40dc60" "scale target" "$samples"
    check_color "$backend" "64,234"  "141820" "scale original outside fill" "$samples"
    check_color "$backend" "134,294" "141820" "scale outside transformed bounds" "$samples"
    check_color "$backend" "144,384" "ffa020" "nested child transform center" "$samples"
    check_color "$backend" "110,350" "ffa020" "nested child transform near corner" "$samples"
    check_color "$backend" "84,364"  "141820" "nested child outside bounds" "$samples"
    check_color "$backend" "34,474"  "141820" "root background" "$samples"
    check_color "$backend" "440,410" "c040e0" "translated button fill" "$samples"

    if xdotool mousemove --window "$WID" 514 398 click 1 \
            >/dev/null 2>&1; then
        local click
        if click="$(poll_click 1)" && [[ "$click" == "1" ]]; then
            pass "$backend transformed button click=1"
            sleep 0.3
            if [[ "$(last_click)" == "1" ]]; then
                pass "$backend transformed button click=1 settled"
            else
                fail "$backend transformed button first click was not stable"
                dump_logs
            fi
        else
            fail "$backend transformed button first click not observed"
            dump_logs
        fi
    else
        fail "$backend could not click transformed button"
    fi

    if xdotool mousemove --window "$WID" 514 398 click 1 \
            >/dev/null 2>&1; then
        local click
        if click="$(poll_click 2)" && [[ "$click" == "2" ]]; then
            pass "$backend transformed button click=2"
            sleep 0.3
            if [[ "$(last_click)" == "2" ]]; then
                pass "$backend transformed button click=2 settled"
            else
                fail "$backend transformed button second click was not stable"
                dump_logs
            fi
        else
            fail "$backend transformed button second click not observed"
            dump_logs
        fi
    else
        fail "$backend could not click transformed button a second time"
    fi
}

run_backend() {
    local backend="$1"
    local marker="$2"
    echo "== backend $backend =="
    STARTED=0
    local status=0
    start_backend "$backend" || status=$?
    if (( status == 0 )); then
        STARTED=1
        run_checks "$backend" "$marker"
    else
        if (( status == 1 )); then
            fail "$backend backend exited before creating a window"
        else
            fail "$backend timed out waiting for a window"
        fi
        dump_logs
    fi
    stop_backend
}

run_backend "gtk" "native: GTK3 + GtkGLArea window backend"
GTK_STATUS=$([[ "$FAILED" == "0" ]] && echo PASS || echo FAIL)
FAILED_BEFORE_X11=$FAILED

run_backend "x11" "native: EGL/GLES2 window backend"
if [[ "$FAILED" == "$FAILED_BEFORE_X11" ]]; then
    X11_STATUS="PASS"
elif [[ "$STARTED" == "0" ]] && grep -Eq 'EGL|GLES|backend unavailable' \
        "$OUTDIR/x11/app.err" "$OUTDIR/x11/app.out" 2>/dev/null; then
    X11_STATUS="SKIP"
    skip "x11 EGL/GLES2 backend unavailable in this environment"
    FAILED=$FAILED_BEFORE_X11
else
    X11_STATUS="FAIL"
fi

FAILED_BEFORE_CAIRO=$FAILED
run_backend "cairo" "native: Cairo window backend"
if [[ "$FAILED" == "$FAILED_BEFORE_CAIRO" ]]; then
    CAIRO_STATUS="PASS"
else
    CAIRO_STATUS="FAIL"
fi

{
    echo "gtk=$GTK_STATUS"
    echo "x11=$X11_STATUS"
    echo "cairo=$CAIRO_STATUS"
} >"$OUTDIR/summary.txt"
cat "$OUTDIR/summary.txt"

if [[ "$GTK_STATUS" != "PASS" || "$CAIRO_STATUS" != "PASS" || "$FAILED" != "0" ]]; then
    echo "transform-linux-smoke FAIL"
    echo "artifacts=$OUTDIR"
    exit 1
fi

echo "transform-linux-smoke PASS"
echo "artifacts=$OUTDIR"
