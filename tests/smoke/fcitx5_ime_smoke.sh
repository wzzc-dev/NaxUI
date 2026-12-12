#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_require_linux_x86_64

ARTIFACT_DIR="${NAXUI_FCITX5_ARTIFACT_DIR:-$ROOT/test-results/linux-runtime}"
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-fcitx5.XXXXXX")"
BIN="$ROOT/native_counter"
CTL="$TMPDIR_SMOKE/x11_ctl"
CAPTURE="$TMPDIR_SMOKE/x11_capture"

cleanup() {
    rm -rf "$TMPDIR_SMOKE"
}
trap cleanup EXIT

if [[ -n "${NAXUI_FCITX5_PREFIX:-}" ]]; then
    PREFIX="$(cd "$NAXUI_FCITX5_PREFIX" && pwd)"
    export PATH="$PREFIX/usr/bin:$PATH"
    export XDG_DATA_DIRS="$PREFIX/usr/share:/usr/share"
    export LD_LIBRARY_PATH="${NAXUI_FCITX5_PATCHED_LIB_DIR:+$NAXUI_FCITX5_PATCHED_LIB_DIR:}$PREFIX/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi

for command in xvfb-run dbus-run-session fcitx5 fcitx5-remote xdotool jq gcc; do
    if ! command -v "$command" >/dev/null 2>&1; then
        echo "error: ${command} is required for the real Fcitx5 smoke" >&2
        exit 2
    fi
done

IM_MODULE=""
if [[ -n "${NAXUI_FCITX5_PREFIX:-}" ]]; then
    IM_MODULE="$(find "$PREFIX/usr/lib" -path '*/gtk-3.0/*/immodules/im-fcitx5.so' -print -quit 2>/dev/null || true)"
fi
if [[ -z "$IM_MODULE" ]]; then
    IM_MODULE="$(find /usr/lib -path '*/gtk-3.0/*/immodules/im-fcitx5.so' -print -quit 2>/dev/null || true)"
fi
if [[ -z "$IM_MODULE" ]]; then
    echo "error: fcitx5-frontend-gtk3 (im-fcitx5.so) is not installed" >&2
    exit 2
fi

mkdir -p "$ARTIFACT_DIR"
ARTIFACT_DIR="$(cd "$ARTIFACT_DIR" && pwd)"
gcc -O2 -Wall -Wextra -o "$CTL" "$ROOT/tests/smoke/x11_ctl.c" -lX11
gcc -O2 -Wall -Wextra -o "$CAPTURE" \
    "$ROOT/tests/smoke/x11_capture.c" -lX11 -lpng
NAXUI_BUILD_SUPPORT_BINARIES=0 \
    bash "$ROOT/scripts/build-native.sh" "$ROOT/examples/native_counter/native_counter.n" "$BIN"

NAXUI_FCITX5_BIN="$BIN" \
NAXUI_FCITX5_CTL="$CTL" \
NAXUI_FCITX5_CAPTURE="$CAPTURE" \
NAXUI_FCITX5_ARTIFACT_DIR="$ARTIFACT_DIR" \
NAXUI_FCITX5_TMP="$TMPDIR_SMOKE" \
NAXUI_FCITX5_IM_MODULE="$IM_MODULE" \
    xvfb-run -a -s "-screen 0 1024x800x24" \
    dbus-run-session -- \
    bash "$ROOT/tests/smoke/fcitx5_ime_smoke_inner.sh"
