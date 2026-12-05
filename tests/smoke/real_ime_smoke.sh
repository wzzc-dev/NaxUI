#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_require_linux_x86_64

ARTIFACT_DIR="${NAXUI_REAL_IME_ARTIFACT_DIR:-$ROOT/test-results/linux-runtime}"
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-real-ime.XXXXXX")"
BIN="$ROOT/native_counter"
CTL="$TMPDIR_SMOKE/x11_ctl"
CAPTURE="$TMPDIR_SMOKE/x11_capture"

cleanup() {
    rm -rf "$TMPDIR_SMOKE"
}
trap cleanup EXIT

for command in xvfb-run dbus-run-session ibus-daemon ibus xdotool jq gcc; do
    if ! command -v "$command" >/dev/null 2>&1; then
        echo "error: ${command} is required for the real IBus smoke" >&2
        exit 2
    fi
done

mkdir -p "$ARTIFACT_DIR"
ARTIFACT_DIR="$(cd "$ARTIFACT_DIR" && pwd)"
gcc -O2 -Wall -Wextra -o "$CTL" "$ROOT/tests/smoke/x11_ctl.c" -lX11
gcc -O2 -Wall -Wextra -o "$CAPTURE" \
    "$ROOT/tests/smoke/x11_capture.c" -lX11 -lpng
bash "$ROOT/scripts/build-native.sh" "$ROOT/examples/native_counter/native_counter.n" "$BIN"

NAXUI_REAL_IME_BIN="$BIN" \
NAXUI_REAL_IME_CTL="$CTL" \
NAXUI_REAL_IME_CAPTURE="$CAPTURE" \
NAXUI_REAL_IME_ARTIFACT_DIR="$ARTIFACT_DIR" \
NAXUI_REAL_IME_TMP="$TMPDIR_SMOKE" \
    xvfb-run -a -s "-screen 0 1024x800x24" \
    dbus-run-session -- \
    bash "$ROOT/tests/smoke/real_ime_smoke_inner.sh"
