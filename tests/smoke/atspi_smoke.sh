#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_require_linux_x86_64

ARTIFACT_DIR="${NAXUI_ATSPI_ARTIFACT_DIR:-$ROOT/test-results/linux-runtime}"
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-atspi-smoke.XXXXXX")"
GUEST="$TMPDIR_SMOKE/native_a11y_guest"
CAPTURE="$TMPDIR_SMOKE/x11_capture"

cleanup() {
    rm -rf "$TMPDIR_SMOKE"
}
trap cleanup EXIT

for command in xvfb-run dbus-run-session xdotool python3; do
    if ! command -v "$command" >/dev/null 2>&1; then
        echo "error: ${command} is required for the AT-SPI smoke" >&2
        exit 2
    fi
done
if ! python3 -c 'import pyatspi' >/dev/null 2>&1; then
    echo "error: python3-pyatspi is required for the AT-SPI smoke" >&2
    exit 2
fi
if ! pkg-config --exists gtk+-3.0 atk 2>/dev/null; then
    echo "error: GTK3/ATK development headers are required for native/atspi.c" >&2
    echo "       install libgtk-3-dev and libatk1.0-dev" >&2
    exit 2
fi
if ! command -v /usr/libexec/at-spi-bus-launcher >/dev/null 2>&1; then
    echo "error: at-spi2-core at-spi-bus-launcher is required" >&2
    exit 2
fi

mkdir -p "$ARTIFACT_DIR"
ARTIFACT_DIR="$(cd "$ARTIFACT_DIR" && pwd)"
gcc -O2 -Wall -Wextra -o "$CAPTURE" \
    "$ROOT/tests/smoke/x11_capture.c" -lX11 -lpng
bash "$ROOT/scripts/build-native.sh" \
    "$ROOT/tests/native_a11y_guest/native_a11y_guest.n" "$GUEST"

NAXUI_ATSPI_BIN="$GUEST" \
NAXUI_ATSPI_CAPTURE="$CAPTURE" \
NAXUI_ATSPI_ARTIFACT_DIR="$ARTIFACT_DIR" \
NAXUI_ATSPI_TMP="$TMPDIR_SMOKE" \
    xvfb-run -a -s "-screen 0 900x700x24" \
    dbus-run-session -- \
    bash "$ROOT/tests/smoke/atspi_smoke_inner.sh"
