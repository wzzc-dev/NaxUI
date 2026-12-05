#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-wayland-smoke.XXXXXX")"
BIN="${TMPDIR_SMOKE}/webview_runtime_smoke"
CTL="${TMPDIR_SMOKE}/x11_ctl"
CAPTURE="${TMPDIR_SMOKE}/x11_capture"
NATIVE_BIN="${NAXUI_NATIVE_BIN:-$ROOT/native_counter}"
ARTIFACT_PNG="${TMPDIR_SMOKE}/linux-wayland-kiosk.png"
NATIVE_ARTIFACT_PNG="${TMPDIR_SMOKE}/linux-wayland-native.png"

cleanup() {
    rm -rf "${TMPDIR_SMOKE}"
}
trap cleanup EXIT

for tool in xvfb-run weston gcc; do
    if ! command -v "${tool}" >/dev/null 2>&1; then
        echo "error: ${tool} is required for the Wayland smoke" >&2
        echo "       install weston, xvfb and build-essential; no Wayland claim is possible without a compositor" >&2
        exit 2
    fi
done
if [[ ! -x "${NATIVE_BIN}" ]]; then
    echo "error: native binary not found at ${NATIVE_BIN}" >&2
    echo "       run scripts/build-native.sh first" >&2
    exit 2
fi
if [[ -n "${NAXUI_WAYLAND_SMOKE_ARTIFACT_DIR:-}" ]]; then
    artifact_dir="$(mkdir -p "${NAXUI_WAYLAND_SMOKE_ARTIFACT_DIR}" &&
        cd "${NAXUI_WAYLAND_SMOKE_ARTIFACT_DIR}" && pwd)"
    ARTIFACT_PNG="${artifact_dir}/linux-wayland-kiosk.png"
    NATIVE_ARTIFACT_PNG="${artifact_dir}/linux-wayland-native.png"
fi

gcc -O2 -Wall -Wextra -o "${CTL}" "${ROOT}/tests/smoke/x11_ctl.c" -lX11
if ! gcc -O2 -Wall -Wextra -o "${CAPTURE}" "${ROOT}/tests/smoke/x11_capture.c" \
        -lX11 -lpng -lz 2>"${TMPDIR_SMOKE}/capture-build.log"; then
    echo "error: x11_capture needs X11 and libpng development files" >&2
    cat "${TMPDIR_SMOKE}/capture-build.log" >&2
    exit 2
fi
bash "${ROOT}/scripts/build-webview.sh" \
    "${ROOT}/tests/webview_runtime/webview_runtime.n" "${BIN}" >/dev/null

NAXUI_SMOKE_BIN="${BIN}" \
NAXUI_NATIVE_BIN="${NATIVE_BIN}" \
NAXUI_SMOKE_CTL="${CTL}" \
NAXUI_SMOKE_CAPTURE="${CAPTURE}" \
NAXUI_SMOKE_TMP="${TMPDIR_SMOKE}" \
NAXUI_SMOKE_PNG="${ARTIFACT_PNG}" \
NAXUI_WAYLAND_NATIVE_PNG="${NATIVE_ARTIFACT_PNG}" \
    xvfb-run -a -s "-screen 0 1000x800x24" \
    bash "${ROOT}/tests/smoke/wayland_smoke_inner.sh"
