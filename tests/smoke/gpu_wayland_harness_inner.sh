#!/usr/bin/env bash
set -euo pipefail

MODE="${NAXUI_GPU_HARNESS_MODE:?}"
REQUIRE="${NAXUI_GPU_HARNESS_REQUIRE:?}"
BIN="${NAXUI_GPU_HARNESS_BIN:?}"
CAPTURE="${NAXUI_GPU_HARNESS_CAPTURE:?}"
TMPDIR_SMOKE="${NAXUI_GPU_HARNESS_TMP:?}"
ARTIFACT_DIR="${NAXUI_GPU_HARNESS_ARTIFACT_DIR:?}"
NATIVE_LOG="$TMPDIR_SMOKE/native-x11.log"
WESTON_LOG="$TMPDIR_SMOKE/weston.log"
SOCKET="wayland-naxui-gpu-$$"

cleanup() {
    if [[ -n "${APP_PID:-}" ]]; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
    if [[ -n "${WESTON_PID:-}" ]]; then
        kill "$WESTON_PID" 2>/dev/null || true
        wait "$WESTON_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

run_x11_native() {
    local before after renderer distinct
    before="$("$CAPTURE" root "$TMPDIR_SMOKE/before-x11.png")"
    NAXUI_NATIVE=gtk NAXUI_GL_DEBUG=1 "$BIN" >"$NATIVE_LOG" 2>&1 &
    APP_PID=$!
    for _ in $(seq 1 150); do
        grep -q '^native: GL_RENDERER=' "$NATIVE_LOG" && break
        if ! kill -0 "$APP_PID" 2>/dev/null; then
            cat "$NATIVE_LOG" >&2
            echo "error: native X11 app exited before publishing GL renderer" >&2
            exit 1
        fi
        sleep 0.1
    done
    grep -q '^native: GL_RENDERER=' "$NATIVE_LOG"
    sleep 0.5
    after="$("$CAPTURE" root "$TMPDIR_SMOKE/gpu-x11-native.png")"
    distinct="$(sed -n 's/.*distinct=\([0-9][0-9]*\).*/\1/p' <<<"$after")"
    renderer="$(sed -n 's/^native: GL_RENDERER=//p' "$NATIVE_LOG" | tail -n 1)"
    kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    APP_PID=""
    cp "$NATIVE_LOG" "$ARTIFACT_DIR/gpu-x11-native.log"
    cp "$TMPDIR_SMOKE/gpu-x11-native.png" "$ARTIFACT_DIR/gpu-x11-native.png"
    echo "gpu-wayland-inner: x11-before=${before}"
    echo "gpu-wayland-inner: x11-after=${after}"
    echo "gpu-wayland-inner: screenshot-distinct=${distinct:-0}"
    echo "gpu-wayland-inner: renderer=${renderer:-unknown}"
    if [[ -z "$distinct" || "$distinct" -lt 20 ]]; then
        echo "error: native X11 framebuffer was empty or flat" >&2
        exit 1
    fi
}

if [[ "$MODE" == "blocked" ]]; then
    run_x11_native
    if grep -Eqi 'llvmpipe|softpipe|swrast|lavapipe|software' <<<"$(sed -n 's/^native: GL_RENDERER=//p' "$NATIVE_LOG" | tail -n 1)"; then
        echo "gpu-wayland-inner: status=software"
    else
        echo "gpu-wayland-inner: status=unexpected-hardware-without-render-node"
    fi
    exit 0
fi

if ! command -v weston >/dev/null 2>&1; then
    echo "error: weston is required for the hardware Wayland path" >&2
    exit 2
fi

before="$("$CAPTURE" root "$TMPDIR_SMOKE/before-wayland.png")"
XDG_RUNTIME_DIR="$TMPDIR_SMOKE" weston \
    --backend=x11 --renderer=gl --shell=kiosk --socket="$SOCKET" \
    --width=900 --height=700 --no-config --log="$WESTON_LOG" \
    >"$TMPDIR_SMOKE/weston.out" 2>&1 &
WESTON_PID=$!
for _ in $(seq 1 200); do
    [[ -S "$TMPDIR_SMOKE/$SOCKET" ]] && break
    if ! kill -0 "$WESTON_PID" 2>/dev/null; then
        cat "$WESTON_LOG" >&2 2>/dev/null || true
        cat "$TMPDIR_SMOKE/weston.out" >&2 2>/dev/null || true
        echo "error: Weston exited before creating the Wayland socket" >&2
        exit 1
    fi
    sleep 0.1
done
if [[ ! -S "$TMPDIR_SMOKE/$SOCKET" ]]; then
    cat "$WESTON_LOG" >&2 2>/dev/null || true
    echo "error: Weston did not create the Wayland socket" >&2
    exit 1
fi

env -u DISPLAY \
    XDG_RUNTIME_DIR="$TMPDIR_SMOKE" \
    WAYLAND_DISPLAY="$SOCKET" \
    GDK_BACKEND=wayland \
    NAXUI_GL_DEBUG=1 \
    "$BIN" >"$NATIVE_LOG" 2>&1 &
APP_PID=$!
for _ in $(seq 1 200); do
    if grep -q 'GTK3 + GtkGLArea window backend (wayland-' "$NATIVE_LOG" &&
       grep -q '^native: GL_RENDERER=' "$NATIVE_LOG"; then
        break
    fi
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        cat "$NATIVE_LOG" >&2
        echo "error: native Wayland app exited before reporting its renderer" >&2
        exit 1
    fi
    sleep 0.1
done
grep -q 'GTK3 + GtkGLArea window backend (wayland-' "$NATIVE_LOG"
grep -q '^native: GL_RENDERER=' "$NATIVE_LOG"
sleep 1
after="$("$CAPTURE" root "$TMPDIR_SMOKE/gpu-wayland-native.png")"
distinct="$(sed -n 's/.*distinct=\([0-9][0-9]*\).*/\1/p' <<<"$after")"
renderer="$(sed -n 's/^native: GL_RENDERER=//p' "$NATIVE_LOG" | tail -n 1)"

kill "$APP_PID" 2>/dev/null || true
wait "$APP_PID" 2>/dev/null || true
APP_PID=""
kill "$WESTON_PID" 2>/dev/null || true
wait "$WESTON_PID" 2>/dev/null || true
WESTON_PID=""

cp "$NATIVE_LOG" "$ARTIFACT_DIR/gpu-wayland-native.log"
cp "$WESTON_LOG" "$ARTIFACT_DIR/gpu-wayland-weston.log"
cp "$TMPDIR_SMOKE/gpu-wayland-native.png" "$ARTIFACT_DIR/gpu-wayland-native.png"

grep -E 'renderer|EGL|GL ' "$WESTON_LOG" || true
echo "gpu-wayland-inner: wayland-before=${before}"
echo "gpu-wayland-inner: wayland-after=${after}"
echo "gpu-wayland-inner: screenshot-distinct=${distinct:-0}"
echo "gpu-wayland-inner: renderer=${renderer:-unknown}"
if [[ -z "$distinct" || "$distinct" -lt 20 ]]; then
    cat "$NATIVE_LOG" >&2
    echo "error: Wayland framebuffer was empty or flat" >&2
    exit 1
fi
if grep -Eqi 'llvmpipe|softpipe|swrast|lavapipe|software' <<<"$renderer"; then
    echo "gpu-wayland-inner: status=software"
    if [[ "$REQUIRE" == 1 ]]; then
        cat "$NATIVE_LOG" >&2
        echo "error: hardware renderer required, got ${renderer}" >&2
        exit 3
    fi
else
    echo "gpu-wayland-inner: status=hardware"
fi
