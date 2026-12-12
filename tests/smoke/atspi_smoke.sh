#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_require_linux_x86_64

ARTIFACT_DIR="${NAXUI_ATSPI_ARTIFACT_DIR:-$ROOT/test-results/linux-runtime}"
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-atspi-smoke.XXXXXX")"
GUEST="$TMPDIR_SMOKE/native_a11y_guest"
CAPTURE="$TMPDIR_SMOKE/x11_capture"
SELECTION_PROBE="$TMPDIR_SMOKE/gtk_a11y_selection_probe"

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
LIBCAIRO="$(naxui_resolve_library libcairo.so.2 NAXUI_LIBCAIRO)"
LIBX11_XCB="$(naxui_resolve_library libX11-xcb.so.1 NAXUI_LIBX11_XCB)"
GTK_CFLAGS="$(pkg-config --cflags gtk+-3.0 atk)"
GTK_LIBS="$(pkg-config --libs gtk+-3.0 atk)"
gcc -O2 -Wall -Wextra -fPIC -DNAXUI_GTK_A11Y -DNAXUI_TEST_NO_DSO_HANDLE \
    -c "$ROOT/native/shim.c" -o "$TMPDIR_SMOKE/shim-atspi.o"
gcc -O2 -Wall -Wextra -fPIC -DNAXUI_GTK_A11Y $GTK_CFLAGS \
    -c "$ROOT/native/atspi.c" -o "$TMPDIR_SMOKE/atspi.o"
gcc -O2 -Wall -Wextra -fPIC -c "$ROOT/native/gl.c" -o "$TMPDIR_SMOKE/gl.o"
gcc -O2 -Wall -Wextra -fPIC -c "$ROOT/native/image.c" -o "$TMPDIR_SMOKE/image.o"
gcc -O2 -Wall -Wextra -fPIC -c "$ROOT/native/text.c" -o "$TMPDIR_SMOKE/text.o"
gcc -O2 -Wall -Wextra -fPIC -c "$ROOT/native/platform.c" -o "$TMPDIR_SMOKE/platform.o"
gcc -O2 -Wall -Wextra -fPIC -c "$ROOT/native/diagnostics.c" -o "$TMPDIR_SMOKE/diagnostics.o"
gcc -O2 -Wall -Wextra \
    "$TMPDIR_SMOKE/shim-atspi.o" "$TMPDIR_SMOKE/atspi.o" \
    "$TMPDIR_SMOKE/gl.o" "$TMPDIR_SMOKE/image.o" "$TMPDIR_SMOKE/text.o" \
    "$TMPDIR_SMOKE/platform.o" "$TMPDIR_SMOKE/diagnostics.o" \
    "$ROOT/tests/smoke/gtk_a11y_selection_probe.c" \
    -o "$SELECTION_PROBE" \
    -ldl -lm -lX11 -lxcb "$LIBX11_XCB" "$LIBCAIRO" $GTK_LIBS
bash "$ROOT/scripts/build-native.sh" \
    "$ROOT/tests/native_a11y_guest/native_a11y_guest.n" "$GUEST"

NAXUI_ATSPI_BIN="$GUEST" \
NAXUI_ATSPI_CAPTURE="$CAPTURE" \
NAXUI_ATSPI_SELECTION_PROBE="$SELECTION_PROBE" \
NAXUI_ATSPI_ARTIFACT_DIR="$ARTIFACT_DIR" \
NAXUI_ATSPI_TMP="$TMPDIR_SMOKE" \
    xvfb-run -a -s "-screen 0 900x700x24" \
    dbus-run-session -- \
    bash "$ROOT/tests/smoke/atspi_smoke_inner.sh"
