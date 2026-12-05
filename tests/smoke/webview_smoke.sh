#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-webview-smoke.XXXXXX")"
BIN="${TMPDIR_SMOKE}/webview_runtime_smoke"
CTL="${TMPDIR_SMOKE}/x11_ctl"
CAPTURE="${TMPDIR_SMOKE}/x11_capture"
PNG="${TMPDIR_SMOKE}/webview-runtime.png"
EXIT_FILE="${TMPDIR_SMOKE}/exit"

cleanup() {
    rm -rf "${TMPDIR_SMOKE}"
}
trap cleanup EXIT

if ! command -v xvfb-run >/dev/null 2>&1; then
    echo "error: xvfb-run is required for the WebView runtime smoke" >&2
    exit 2
fi
if ! command -v gcc >/dev/null 2>&1; then
    echo "error: gcc is required to build the X11 smoke helpers" >&2
    exit 2
fi
if [[ -n "${NAXUI_WEBVIEW_SMOKE_ARTIFACT_DIR:-}" ]]; then
    artifact_dir="$(mkdir -p "${NAXUI_WEBVIEW_SMOKE_ARTIFACT_DIR}" &&
        cd "${NAXUI_WEBVIEW_SMOKE_ARTIFACT_DIR}" && pwd)"
    PNG="${artifact_dir}/linux-webview-runtime.png"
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

if command -v dbus-run-session >/dev/null 2>&1; then
    RUNNER=(dbus-run-session -- xvfb-run -a -s "-screen 0 900x700x24")
else
    RUNNER=(xvfb-run -a -s "-screen 0 900x700x24")
fi

NAXUI_SMOKE_BIN="${BIN}" \
NAXUI_SMOKE_CTL="${CTL}" \
NAXUI_SMOKE_CAPTURE="${CAPTURE}" \
NAXUI_SMOKE_TMP="${TMPDIR_SMOKE}" \
NAXUI_WEBVIEW_EXIT_FILE="${EXIT_FILE}" \
NAXUI_SMOKE_PNG="${PNG}" \
    "${RUNNER[@]}" bash "${ROOT}/tests/smoke/webview_smoke_inner.sh"
