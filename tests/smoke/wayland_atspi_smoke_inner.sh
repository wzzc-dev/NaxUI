#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_WAYLAND_ATSPI_BIN:?}"
CAPTURE="${NAXUI_WAYLAND_ATSPI_CAPTURE:?}"
ARTIFACT_DIR="${NAXUI_WAYLAND_ATSPI_ARTIFACT_DIR:?}"
TMPDIR_SMOKE="${NAXUI_WAYLAND_ATSPI_TMP:?}"
TITLE="NaxUI A11y Runtime Probe"
SOCKET="wayland-naxui-atspi-$$"
WESTON_LOG="$ARTIFACT_DIR/wayland-atspi-weston.log"
APP_LOG="$ARTIFACT_DIR/wayland-atspi-native.log"
TREE_LOG="$ARTIFACT_DIR/wayland-atspi-tree.log"
WRITE_LOG="$ARTIFACT_DIR/wayland-atspi-text-write.log"
FOCUS_LOG="$ARTIFACT_DIR/wayland-atspi-focus.log"
PNG="$ARTIFACT_DIR/wayland-atspi.png"
BEFORE_PNG="$TMPDIR_SMOKE/before-atspi.png"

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

mkdir -p "$TMPDIR_SMOKE/runtime"
chmod 700 "$TMPDIR_SMOKE/runtime"
export XDG_RUNTIME_DIR="$TMPDIR_SMOKE/runtime"

weston \
    --backend=x11 --renderer=pixman --shell=kiosk --socket="$SOCKET" \
    --width=900 --height=700 --no-config --log="$WESTON_LOG" \
    >"$ARTIFACT_DIR/wayland-atspi-weston.out" 2>&1 &
WESTON_PID=$!
for _ in $(seq 1 200); do
    [[ -S "$XDG_RUNTIME_DIR/$SOCKET" ]] && break
    if ! kill -0 "$WESTON_PID" 2>/dev/null; then
        cat "$WESTON_LOG" >&2 2>/dev/null || true
        echo "error: Weston exited before creating $SOCKET" >&2
        exit 1
    fi
    sleep 0.1
done
if [[ ! -S "$XDG_RUNTIME_DIR/$SOCKET" ]]; then
    cat "$WESTON_LOG" >&2 2>/dev/null || true
    echo "error: Weston did not create the Wayland socket $SOCKET" >&2
    exit 1
fi

before_out="$("$CAPTURE" root "$BEFORE_PNG")"
before_distinct="$(sed -n 's/.*distinct=\([0-9][0-9]*\).*/\1/p' <<<"$before_out")"

env -u DISPLAY \
    XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
    WAYLAND_DISPLAY="$SOCKET" \
    XDG_SESSION_TYPE=wayland \
    GDK_BACKEND=wayland \
    NAXUI_NATIVE=gtk \
    NO_AT_BRIDGE=0 \
    "$BIN" >"$APP_LOG" 2>&1 &
APP_PID=$!
for _ in $(seq 1 300); do
    grep -Fq 'GTK3 + GtkGLArea window backend (wayland-' "$APP_LOG" && break
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        cat "$APP_LOG" >&2
        echo "error: AT-SPI guest exited before showing the Wayland backend" >&2
        exit 1
    fi
    sleep 0.1
done
if ! grep -Fq 'GTK3 + GtkGLArea window backend (wayland-' "$APP_LOG"; then
    cat "$APP_LOG" >&2
    echo "error: AT-SPI guest did not report a Wayland display" >&2
    exit 1
fi
if grep -Eq 'native: (Cairo|EGL/GLES2) window backend' "$APP_LOG"; then
    cat "$APP_LOG" >&2
    echo "error: AT-SPI guest fell back to a non-Wayland backend" >&2
    exit 1
fi

for _ in $(seq 1 100); do
    if dbus-send --session --print-reply --dest=org.a11y.Bus \
        /org/a11y/bus org.a11y.Bus.GetAddress \
        >"$ARTIFACT_DIR/wayland-atspi-bus-address" \
        2>"$ARTIFACT_DIR/wayland-atspi-bus.err"; then
        break
    fi
    sleep 0.1
done
if [[ ! -s "$ARTIFACT_DIR/wayland-atspi-bus-address" ]]; then
    cat "$ARTIFACT_DIR/wayland-atspi-bus.err" >&2 2>/dev/null || true
    echo "error: AT-SPI D-Bus did not become available" >&2
    exit 1
fi

python3 "$ROOT/tests/smoke/atspi_a11y_probe.py" "$TITLE" "你好 41" "你好 42" \
    | tee "$TREE_LOG"
grep -F "atspi: PASS" "$TREE_LOG"
grep -F "atspi: textbox role='entry' name='名字' value='你好 42'" "$TREE_LOG"
grep -F "atspi: action-result before='你好 41' after='你好 42'" "$TREE_LOG"

python3 "$ROOT/tests/smoke/atspi_focus_action_probe.py" "$TITLE" entry "名字" \
    | tee "$FOCUS_LOG"
grep -F "atspi-focus-action: PASS" "$FOCUS_LOG"

python3 "$ROOT/tests/smoke/atspi_text_write_probe.py" "$TITLE" \
    | tee "$WRITE_LOG"
grep -F "atspi-write: PASS" "$WRITE_LOG"

after_out="$("$CAPTURE" root "$PNG")"
after_distinct="$(sed -n 's/.*distinct=\([0-9][0-9]*\).*/\1/p' <<<"$after_out")"
if [[ -z "$after_distinct" || "$after_distinct" -le "${before_distinct:-0}" ]]; then
    cat "$APP_LOG" >&2
    echo "error: Wayland AT-SPI framebuffer did not render (${before_out} -> ${after_out})" >&2
    exit 1
fi
if cmp -s "$BEFORE_PNG" "$PNG"; then
    cat "$APP_LOG" >&2
    echo "error: Wayland AT-SPI screenshot did not change from the empty compositor" >&2
    exit 1
fi

grep -F 'GTK3 + GtkGLArea window backend (wayland-' "$APP_LOG"
echo "wayland-atspi-smoke compositor=weston backend=x11-renderer=pixman shell=kiosk client-backend=wayland"
echo "wayland-atspi-smoke tree=$TREE_LOG"
echo "wayland-atspi-smoke focus=$FOCUS_LOG"
echo "wayland-atspi-smoke text-write=$WRITE_LOG"
echo "wayland-atspi-smoke screenshot=$after_out"
