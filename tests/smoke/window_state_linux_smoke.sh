#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-linux/window-state-probe}"
OUTDIR="${NAXUI_SMOKE_OUTDIR:-$ROOT/build-linux/smoke/window-state}"
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Window State Probe}"
BACKEND="${NAXUI_SMOKE_BACKEND:-gtk}"

if ! command -v xvfb-run >/dev/null 2>&1; then
    echo "error: xvfb-run is required for the Linux window-state smoke" >&2
    exit 2
fi
for tool in xdotool xprop xwininfo openbox; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the Linux window-state smoke" >&2
        exit 2
    fi
done

mkdir -p "$OUTDIR"

if [[ -z "${DISPLAY:-}" ]]; then
    exec xvfb-run -a -s "-screen 0 1024x768x24" "$0" "$@"
fi

if [[ ! -x "$BIN" ]]; then
    NAXUI_BUILD_SUPPORT_BINARIES=0 "$ROOT/scripts/build-native.sh" \
        "$ROOT/examples/window_state_probe/window_state_probe.n" "$BIN"
fi

TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-window-state-smoke.XXXXXX")"
PROBE_PID=""
WM_PID=""

cleanup() {
    if [[ -n "$PROBE_PID" ]]; then
        kill "$PROBE_PID" 2>/dev/null || true
        wait "$PROBE_PID" 2>/dev/null || true
    fi
    if [[ -n "$WM_PID" ]]; then
        kill "$WM_PID" 2>/dev/null || true
        wait "$WM_PID" 2>/dev/null || true
    fi
    echo "artifacts=$TMPDIR_SMOKE"
}
trap cleanup EXIT

if ! xprop -root _NET_SUPPORTING_WM_CHECK 2>/dev/null | grep -q 'window id'; then
    openbox --sm-disable >"$TMPDIR_SMOKE/openbox.log" 2>&1 &
    WM_PID=$!
    sleep 0.8
fi

PROBE_ENV=()
if [[ "$BACKEND" == "x11" ]]; then
    PROBE_ENV=(NAXUI_NATIVE=x11)
fi
env "${PROBE_ENV[@]}" NAXUI_GL_DEBUG=1 "$BIN" \
    >"$TMPDIR_SMOKE/probe.out" 2>"$TMPDIR_SMOKE/probe.err" &
PROBE_PID=$!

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

WINDOW="$(wait_for_window)" || {
    echo "error: window '$TITLE' never appeared" >&2
    cat "$TMPDIR_SMOKE/probe.err" >&2
    exit 1
}
printf 'window=%s\n' "$WINDOW"
printf 'backend=%s\n' "$BACKEND"
focus_window "$WINDOW"
sleep 0.5

geometry() {
    xwininfo -id "$WINDOW" 2>/dev/null
}

geom_field() {
    geometry | sed -n "s/^  $1: //p"
}

window_state() {
    xprop -id "$WINDOW" _NET_WM_STATE 2>/dev/null || true
}

probe_line() {
    grep -F "window-state-probe action=$1 " "$TMPDIR_SMOKE/probe.out"
}

press_key() {
    xdotool key --clearmodifiers "$1"
    sleep 0.7
}

fail() {
    echo "error: $*" >&2
    echo "--- probe.out ---" >&2
    cat "$TMPDIR_SMOKE/probe.out" >&2 || true
    echo "--- probe.err ---" >&2
    cat "$TMPDIR_SMOKE/probe.err" >&2 || true
    echo "--- window state ---" >&2
    window_state >&2
    echo "--- geometry ---" >&2
    geometry >&2
    exit 1
}

expect_state() {
    local pattern="$1"
    local label="$2"
    if ! window_state | grep -E "$pattern" >/dev/null; then
        fail "$label: _NET_WM_STATE did not match /$pattern/"
    fi
    printf 'window-state %s state=%s\n' "$label" \
        "$(window_state | sed -n 's/.*= //p' | tr '\n' ',')"
}

expect_geometry() {
    local x="$1"
    local y="$2"
    local w="$3"
    local h="$4"
    local tolerance="$5"
    local label="$6"
    local gx gy gw gh
    gx="$(geom_field 'Absolute upper-left X')"
    gy="$(geom_field 'Absolute upper-left Y')"
    gw="$(geom_field 'Width')"
    gh="$(geom_field 'Height')"
    if (( gx < x - tolerance || gx > x + tolerance ||
          gy < y - tolerance || gy > y + tolerance ||
          gw < w - tolerance || gw > w + tolerance ||
          gh < h - tolerance || gh > h + tolerance )); then
        fail "$label: geometry ${gx},${gy} ${gw}x${gh} is outside ${x},${y} ${w}x${h} +/-${tolerance}"
    fi
    printf 'window-state %s geometry=%s,%s %sx%s\n' "$label" "$gx" "$gy" "$gw" "$gh"
}

expect_probe() {
    local action="$1"
    local label="$2"
    shift 2
    if ! probe_line "$action" >/dev/null; then
        fail "$label: probe never reported action=$action"
    fi
    local line
    line="$(probe_line "$action")"
    if ! printf '%s\n' "$line" | grep -F 'result=ok' >/dev/null; then
        fail "$label: native setter did not confirm success: $line"
    fi
    if ! printf '%s\n' "$line" | grep -F 'verified=1' >/dev/null; then
        fail "$label: backend runtime was not verified: $line"
    fi
    if [[ "$BACKEND" == "x11" ]]; then
        if ! printf '%s\n' "$line" |
                grep -E 'backend=linux-x11-(egl|cairo) present=x11-(egl|cairo)' \
                >/dev/null; then
            fail "$label: X11 backend identity is wrong: $line"
        fi
    else
        if ! printf '%s\n' "$line" |
                grep -F 'backend=linux-gtk3-opengl present=gtk3-opengl' \
                >/dev/null; then
            fail "$label: GTK3 backend identity is wrong: $line"
        fi
    fi
    local pattern
    for pattern in "$@"; do
        if ! printf '%s\n' "$line" | grep -E "$pattern" >/dev/null; then
            fail "$label: probe line did not match /$pattern/: $line"
        fi
    done
    printf 'window-state %s probe=%s\n' "$label" "$line"
}

# Initial geometry: the window_spec_t x/y request is 120,90.
# The client origin includes openbox frame extents; the frame itself is at
# 120,90 (the probe reports that position after subtracting the extents).
expect_geometry 121 110 420 360 20 initial-position

# Tab focuses the probe button; every subsequent key reaches the native API.
press_key Tab
press_key Right
expect_state 'MAXIMIZED_(VERT|HORZ)' maximize
expect_probe maximize maximize 'mode=1 '
expect_geometry 0 19 1024 749 30 maximize-geometry

press_key Home
expect_state '^_NET_WM_STATE\(ATOM\) = *$' restore
expect_probe restore restore 'mode=0 '
expect_geometry 121 110 420 360 20 restore-geometry

press_key End
expect_state 'FULLSCREEN' fullscreen
expect_probe fullscreen fullscreen 'mode=3 '
expect_geometry 0 0 1024 768 40 fullscreen-geometry

press_key Home
expect_state '^_NET_WM_STATE\(ATOM\) = *$' restore-after-fullscreen
expect_probe restore restore-after-fullscreen 'mode=0 '

press_key Down
expect_probe move move 'known=1 x=40 y=60 '
expect_geometry 41 80 420 360 20 move-geometry

press_key Page_Up
expect_probe borderless-on borderless-on 'borderless=1 '
if [[ "$BACKEND" == "x11" ]]; then
    if ! xwininfo -id "$WINDOW" 2>/dev/null |
            grep -E 'Override Redirect State: yes' >/dev/null; then
        fail "borderless-on: X11 override_redirect was not enabled"
    fi
    printf 'window-state borderless-on override-redirect=yes\n'
else
    if ! xprop -id "$WINDOW" _MOTIF_WM_HINTS 2>/dev/null |
            grep -E '^_MOTIF_WM_HINTS.*= 0x2, 0x0, 0x0(,|$)' >/dev/null; then
        fail "borderless-on: _MOTIF_WM_HINTS did not remove decorations"
    fi
    printf 'window-state borderless-on motif=%s\n' \
        "$(xprop -id "$WINDOW" _MOTIF_WM_HINTS 2>/dev/null | tr '\n' ' ')"
fi

press_key Page_Down
expect_probe borderless-off borderless-off 'borderless=0 '
if [[ "$BACKEND" == "x11" ]]; then
    if xwininfo -id "$WINDOW" 2>/dev/null |
            grep -E 'Override Redirect State: yes' >/dev/null; then
        fail "borderless-off: X11 override_redirect is still enabled"
    fi
    printf 'window-state borderless-off override-redirect=no\n'
else
    if xprop -id "$WINDOW" _MOTIF_WM_HINTS 2>/dev/null |
            grep -E '^_MOTIF_WM_HINTS.*= 0x2, 0x0, 0x0(,|$)' >/dev/null; then
        fail "borderless-off: _MOTIF_WM_HINTS still removes decorations"
    fi
    printf 'window-state borderless-off motif=%s\n' \
        "$(xprop -id "$WINDOW" _MOTIF_WM_HINTS 2>/dev/null | tr '\n' ' ')"
fi

press_key Left
expect_probe report-left report-left 'mode=0 '

# Minimize last: the window becomes unmapped and loses keyboard focus.
press_key Up
expect_state 'HIDDEN' minimize
expect_probe minimize minimize 'mode=2 '

if grep -E "GL shader setup failed|glCreateShader failed|BadWindow|could not apply" \
        "$TMPDIR_SMOKE/probe.err" >/dev/null; then
    fail "runtime emitted a GL/X11/window-state error"
fi

cp "$TMPDIR_SMOKE/probe.out" "$OUTDIR/probe.out"
cp "$TMPDIR_SMOKE/probe.err" "$OUTDIR/probe.err"
cp "$TMPDIR_SMOKE/openbox.log" "$OUTDIR/openbox.log" 2>/dev/null || true

echo "window-state-linux-smoke PASS"
