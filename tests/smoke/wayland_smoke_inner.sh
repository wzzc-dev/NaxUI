#!/usr/bin/env bash
set -euo pipefail

BIN="${NAXUI_SMOKE_BIN:?}"
NATIVE_BIN="${NAXUI_NATIVE_BIN:?}"
CTL="${NAXUI_SMOKE_CTL:?}"
CAPTURE="${NAXUI_SMOKE_CAPTURE:?}"
TMPDIR_SMOKE="${NAXUI_SMOKE_TMP:?}"
PNG="${NAXUI_SMOKE_PNG:?}"
NATIVE_PNG="${NAXUI_WAYLAND_NATIVE_PNG:?}"
SOCKET="wayland-naxui-smoke-$$"
WESTON_LOG="${TMPDIR_SMOKE}/weston.log"
NATIVE_LOG="${TMPDIR_SMOKE}/native-wayland.log"
WEBVIEW_LOG="${TMPDIR_SMOKE}/webview-wayland.log"

cleanup() {
    if [[ -n "${NATIVE_PID:-}" ]]; then
        kill "${NATIVE_PID}" 2>/dev/null || true
        wait "${NATIVE_PID}" 2>/dev/null || true
    fi
    if [[ -n "${WEBVIEW_PID:-}" ]]; then
        kill "${WEBVIEW_PID}" 2>/dev/null || true
        wait "${WEBVIEW_PID}" 2>/dev/null || true
    fi
    if [[ -n "${WESTON_PID:-}" ]]; then
        kill "${WESTON_PID}" 2>/dev/null || true
        wait "${WESTON_PID}" 2>/dev/null || true
    fi
}
trap cleanup EXIT

XDG_RUNTIME_DIR="${TMPDIR_SMOKE}" weston \
    --backend=x11 --renderer=pixman --shell=kiosk --socket="${SOCKET}" \
    --width=900 --height=700 --no-config --log="${WESTON_LOG}" \
    >"${TMPDIR_SMOKE}/weston.out" 2>&1 &
WESTON_PID=$!
for _ in $(seq 1 200); do
    [[ -S "${TMPDIR_SMOKE}/${SOCKET}" ]] && break
    if ! kill -0 "${WESTON_PID}" 2>/dev/null; then
        cat "${WESTON_LOG}" >&2 2>/dev/null || true
        echo "error: Weston exited before creating ${SOCKET}" >&2
        exit 1
    fi
    sleep 0.1
done
if [[ ! -S "${TMPDIR_SMOKE}/${SOCKET}" ]]; then
    cat "${WESTON_LOG}" >&2 2>/dev/null || true
    echo "error: Weston did not create the Wayland socket ${SOCKET}" >&2
    exit 1
fi
before_out="$("${CAPTURE}" root "${TMPDIR_SMOKE}/before-native.png")"
before_distinct="$(sed -n 's/.*distinct=\([0-9][0-9]*\).*/\1/p' <<<"${before_out}")"

cd "${TMPDIR_SMOKE}"
env -u DISPLAY \
    XDG_RUNTIME_DIR="${TMPDIR_SMOKE}" \
    WAYLAND_DISPLAY="${SOCKET}" \
    GDK_BACKEND=wayland \
    NAXUI_NATIVE=gtk \
    "${NATIVE_BIN}" >"${NATIVE_LOG}" 2>&1 &
NATIVE_PID=$!
for _ in $(seq 1 150); do
    grep -Fq 'GTK3 + GtkGLArea window backend (wayland-' "${NATIVE_LOG}" && break
    if ! kill -0 "${NATIVE_PID}" 2>/dev/null; then
        cat "${NATIVE_LOG}" >&2
        echo "error: GTK3 native app exited before showing the Wayland backend" >&2
        exit 1
    fi
    sleep 0.1
done
if ! grep -Fq 'GTK3 + GtkGLArea window backend (wayland-' "${NATIVE_LOG}"; then
    cat "${NATIVE_LOG}" >&2
    echo "error: GTK3 native app did not report a Wayland display" >&2
    exit 1
fi
if grep -Eq 'native: (Cairo|EGL/GLES2) window backend' "${NATIVE_LOG}"; then
    cat "${NATIVE_LOG}" >&2
    echo "error: GTK3 native app fell back to an X11 backend under Wayland" >&2
    exit 1
fi
sleep 2
native_capture="$("${CAPTURE}" root "${NATIVE_PNG}")"
native_distinct="$(sed -n 's/.*distinct=\([0-9][0-9]*\).*/\1/p' <<<"${native_capture}")"
if [[ -z "${native_distinct}" || "${native_distinct}" -lt 20 ||
      "${native_distinct}" -le "${before_distinct:-0}" ]]; then
    cat "${NATIVE_LOG}" >&2
    echo "error: Wayland native framebuffer did not render (${before_out} -> ${native_capture})" >&2
    exit 1
fi
if cmp -s "${TMPDIR_SMOKE}/before-native.png" "${NATIVE_PNG}"; then
    cat "${NATIVE_LOG}" >&2
    echo "error: Wayland native screenshot did not change from the empty compositor" >&2
    exit 1
fi
kill "${NATIVE_PID}" 2>/dev/null || true
wait "${NATIVE_PID}" 2>/dev/null || true
NATIVE_PID=""

env -u DISPLAY \
    XDG_RUNTIME_DIR="${TMPDIR_SMOKE}" \
    WAYLAND_DISPLAY="${SOCKET}" \
    GDK_BACKEND=wayland \
    NAXUI_WEBVIEW_EXIT_FILE="${TMPDIR_SMOKE}/webview-exit" \
    "${BIN}" >"${WEBVIEW_LOG}" 2>&1 &
WEBVIEW_PID=$!
for _ in $(seq 1 600); do
    grep -Fq '[webview-smoke] ready' "${WEBVIEW_LOG}" && break
    if ! kill -0 "${WEBVIEW_PID}" 2>/dev/null; then
        cat "${WEBVIEW_LOG}" >&2
        echo "error: WebView smoke exited before reporting ready under Wayland" >&2
        exit 1
    fi
    sleep 0.1
done
if ! grep -Fq '[webview-smoke] ready' "${WEBVIEW_LOG}"; then
    cat "${WEBVIEW_LOG}" >&2
    echo "error: WebView smoke did not become ready under Wayland" >&2
    exit 1
fi
if ! grep -Fq 'webview: GTK3 + WebKitGTK 4.1 (wayland-' "${WEBVIEW_LOG}"; then
    cat "${WEBVIEW_LOG}" >&2
    echo "error: WebView did not report a Wayland display" >&2
    exit 1
fi
for marker in \
    '[webview-smoke] page->native=page-ready' \
    '[webview-smoke] eval=eval:42' \
    '[webview-smoke] native->page=ack:native->page' \
    '[webview-smoke] listener=naxui-message detail=native->page'; do
    if ! grep -Fq "${marker}" "${WEBVIEW_LOG}"; then
        cat "${WEBVIEW_LOG}" >&2
        echo "error: missing WebView Wayland marker: ${marker}" >&2
        exit 1
    fi
done

sleep 0.3
webview_capture="$("${CAPTURE}" root "${PNG}")"
webview_distinct="$(sed -n 's/.*distinct=\([0-9][0-9]*\).*/\1/p' <<<"${webview_capture}")"
if [[ -z "${webview_distinct}" || "${webview_distinct}" -lt 20 ]]; then
    cat "${WEBVIEW_LOG}" >&2
    echo "error: Wayland WebView screenshot was empty or flat (${webview_capture})" >&2
    exit 1
fi
if cmp -s "${TMPDIR_SMOKE}/before-native.png" "${PNG}"; then
    cat "${WEBVIEW_LOG}" >&2
    echo "error: Wayland WebView screenshot did not change from the empty compositor" >&2
    exit 1
fi
touch "${TMPDIR_SMOKE}/webview-exit"
for _ in $(seq 1 100); do
    if ! kill -0 "${WEBVIEW_PID}" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if ! wait "${WEBVIEW_PID}"; then
    cat "${WEBVIEW_LOG}" >&2
    echo "error: WebView smoke failed under Wayland" >&2
    exit 1
fi
WEBVIEW_PID=""

grep -F 'GTK3 + GtkGLArea window backend (wayland-' "${NATIVE_LOG}"
grep -F 'webview: GTK3 + WebKitGTK 4.1 (wayland-' "${WEBVIEW_LOG}"
grep -F '[webview-smoke] native->page=ack:native->page' "${WEBVIEW_LOG}"
echo "wayland-smoke compositor=weston backend=x11-renderer=pixman shell=kiosk client-backend=wayland"
echo "wayland-smoke native=${native_capture}"
echo "wayland-smoke webview=${webview_capture}"
