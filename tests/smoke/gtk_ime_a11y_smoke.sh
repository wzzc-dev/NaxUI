#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_require_linux_x86_64
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-ime-a11y-smoke.XXXXXX")"
PROBE="${TMPDIR_SMOKE}/gtk_ime_a11y_probe"
CTL="${TMPDIR_SMOKE}/x11_ctl"
A11Y_BIN="${TMPDIR_SMOKE}/native_a11y_guest"

cleanup() {
    rm -rf "${TMPDIR_SMOKE}"
}
trap cleanup EXIT

if ! command -v xvfb-run >/dev/null 2>&1; then
    echo "error: xvfb-run is required for the IME/a11y smoke" >&2
    exit 2
fi
LIBCAIRO="$(naxui_resolve_library libcairo.so.2 NAXUI_LIBCAIRO)"
LIBX11_XCB="$(naxui_resolve_library libX11-xcb.so.1 NAXUI_LIBX11_XCB)"

gcc -O2 -Wall -Wextra -o "${CTL}" "${ROOT}/tests/smoke/x11_ctl.c" -lX11
gcc -O2 -Wall -Wextra -fPIC -DNAXUI_TEST_HOOKS -DNAXUI_TEST_NO_DSO_HANDLE \
    -c "${ROOT}/native/shim.c" -o "${TMPDIR_SMOKE}/shim-test.o"
gcc -O2 -Wall -Wextra -fPIC -c "${ROOT}/native/gl.c" -o "${TMPDIR_SMOKE}/gl.o"
gcc -O2 -Wall -Wextra -fPIC -c "${ROOT}/native/image.c" -o "${TMPDIR_SMOKE}/image.o"
gcc -O2 -Wall -Wextra -fPIC -c "${ROOT}/native/text.c" -o "${TMPDIR_SMOKE}/text.o"
gcc -O2 -Wall -Wextra -fPIC -c "${ROOT}/native/platform.c" -o "${TMPDIR_SMOKE}/platform.o"
gcc -O2 -Wall -Wextra -fPIC -c "${ROOT}/native/diagnostics.c" -o "${TMPDIR_SMOKE}/diagnostics.o"
gcc -O2 -Wall -Wextra \
    "${TMPDIR_SMOKE}/shim-test.o" "${TMPDIR_SMOKE}/gl.o" \
    "${TMPDIR_SMOKE}/image.o" \
    "${TMPDIR_SMOKE}/text.o" "${TMPDIR_SMOKE}/platform.o" \
    "${TMPDIR_SMOKE}/diagnostics.o" \
    "${ROOT}/tests/smoke/gtk_ime_a11y_probe.c" \
    -o "${PROBE}" -ldl -lm -lX11 -lxcb "${LIBX11_XCB}" "${LIBCAIRO}"

bash "${ROOT}/scripts/build-native.sh" \
    "${ROOT}/tests/native_a11y_guest/native_a11y_guest.n" "${A11Y_BIN}" >/dev/null

NAXUI_IME_PROBE="${PROBE}" \
NAXUI_A11Y_BIN="${A11Y_BIN}" \
NAXUI_SMOKE_CTL="${CTL}" \
NAXUI_SMOKE_TMP="${TMPDIR_SMOKE}" \
    xvfb-run -a -s "-screen 0 900x700x24" \
    bash "${ROOT}/tests/smoke/gtk_ime_a11y_smoke_inner.sh"
