#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_require_linux_x86_64

ARTIFACT_DIR="${NAXUI_WAYLAND_ATSPI_ARTIFACT_DIR:-$ROOT/test-results/linux-runtime/wayland-atspi}"
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-wayland-atspi-smoke.XXXXXX")"
GUEST="$TMPDIR_SMOKE/native_a11y_guest"
CAPTURE="$TMPDIR_SMOKE/x11_capture"
BUILD_LOG="$ARTIFACT_DIR/wayland-atspi-build.log"
CAPTURE_LOG="$TMPDIR_SMOKE/x11_capture-build.log"

cleanup() {
    rm -rf "$TMPDIR_SMOKE"
}
trap cleanup EXIT

for command in xvfb-run dbus-run-session weston python3 gcc; do
    if ! command -v "$command" >/dev/null 2>&1; then
        echo "error: ${command} is required for the Wayland AT-SPI smoke" >&2
        exit 2
    fi
done
if [[ ! -x /usr/libexec/at-spi-bus-launcher ]]; then
    echo "error: at-spi2-core at-spi-bus-launcher is required" >&2
    exit 2
fi

if ! python3 -c 'import pyatspi' >/dev/null 2>&1; then
    if [[ -n "${NAXUI_PYATSPI_PATH:-}" ]]; then
        export PYTHONPATH="${NAXUI_PYATSPI_PATH}${PYTHONPATH:+:$PYTHONPATH}"
    fi
fi
if ! python3 -c 'import pyatspi' >/dev/null 2>&1; then
    echo "error: python3-pyatspi is required for the Wayland AT-SPI smoke" >&2
    echo "       set NAXUI_PYATSPI_PATH to an unpacked dist-packages directory if needed" >&2
    exit 2
fi
if ! pkg-config --exists gtk+-3.0 atk 2>/dev/null; then
    echo "error: GTK3/ATK development headers are required for native/atspi.c" >&2
    echo "       install libgtk-3-dev and libatk1.0-dev" >&2
    exit 2
fi

mkdir -p "$ARTIFACT_DIR"
ARTIFACT_DIR="$(cd "$ARTIFACT_DIR" && pwd)"
BUILD_LOG="$ARTIFACT_DIR/wayland-atspi-build.log"

if ! gcc -O2 -Wall -Wextra -o "$CAPTURE" \
        "$ROOT/tests/smoke/x11_capture.c" -lX11 -lpng >"$CAPTURE_LOG" 2>&1; then
    cat "$CAPTURE_LOG" >&2
    echo "error: x11_capture needs X11 and libpng development files" >&2
    exit 2
fi

if ! NAXUI_BUILD_SUPPORT_BINARIES=0 \
        bash "$ROOT/scripts/build-native.sh" \
        "$ROOT/tests/native_a11y_guest/native_a11y_guest.n" "$GUEST" \
        >"$BUILD_LOG" 2>&1; then
    cat "$BUILD_LOG" >&2
    echo "error: native_a11y_guest with the ATK bridge failed to build" >&2
    exit 1
fi

NAXUI_WAYLAND_ATSPI_BIN="$GUEST" \
NAXUI_WAYLAND_ATSPI_CAPTURE="$CAPTURE" \
NAXUI_WAYLAND_ATSPI_ARTIFACT_DIR="$ARTIFACT_DIR" \
NAXUI_WAYLAND_ATSPI_TMP="$TMPDIR_SMOKE" \
    xvfb-run -a -s "-screen 0 1000x800x24" \
    dbus-run-session -- \
    bash "$ROOT/tests/smoke/wayland_atspi_smoke_inner.sh"
