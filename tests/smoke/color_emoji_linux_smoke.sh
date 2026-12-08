#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_SMOKE_BIN:-$ROOT/build-linux/color_emoji}"
if [[ "$BIN" != /* ]]; then
    BIN="$ROOT/$BIN"
fi
TITLE="${NAXUI_SMOKE_TITLE:-NaxUI Color Emoji}"
OUTDIR="${NAXUI_EMOJI_OUTDIR:-$ROOT/build-linux/color-emoji-run}"
SCREENSHOT="${NAXUI_EMOJI_SCREENSHOT:-$ROOT/docs/screenshots/linux/linux-color-emoji.png}"
SESSION="${NAXUI_EMOJI_SESSION:-$ROOT/docs/evidence/linux-color-emoji/session.txt}"

if [[ "${1:-}" == "--inner" ]]; then
    BIN="${NAXUI_SMOKE_BIN:?}"
    TITLE="${NAXUI_SMOKE_TITLE:?}"
    OUTDIR="${NAXUI_EMOJI_OUTDIR:?}"
    CTL="${NAXUI_EMOJI_CTL:?}"
    CAPTURE_BIN="${NAXUI_EMOJI_CAPTURE_BIN:?}"
    CAPTURE="${NAXUI_EMOJI_CAPTURE:?}"
    COLOR_LOG="$OUTDIR/color-app.log"
    MONO_LOG="$OUTDIR/monochrome-app.log"
    SESSION_OUT="$OUTDIR/session.txt"
    FONT_LIST="$OUTDIR/font-list.txt"
    MONO_CONFIG="${NAXUI_EMOJI_MONO_CONFIG:?}"
    COLOR_CONFIG="${NAXUI_EMOJI_COLOR_CONFIG:-}"
    APP_PID=""

    cleanup() {
        if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
            kill "$APP_PID" 2>/dev/null || true
            wait "$APP_PID" 2>/dev/null || true
        fi
    }
    trap cleanup EXIT

    wait_window() {
        local window=""
        for _ in $(seq 1 100); do
            if window="$("$CTL" find "$TITLE" 2>/dev/null)"; then
                printf '%s\n' "$window"
                return 0
            fi
            if [[ -n "$APP_PID" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
                return 1
            fi
            sleep 0.1
        done
        return 1
    }

    wait_state() {
        local log="$1"
        local state="$2"
        for _ in $(seq 1 150); do
            if grep -Fq "native: color-emoji state=$state" "$log"; then
                return 0
            fi
            if [[ -n "$APP_PID" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
                return 1
            fi
            sleep 0.1
        done
        return 1
    }

    wait_log() {
        local log="$1"
        local pattern="$2"
        for _ in $(seq 1 150); do
            if grep -Fq "$pattern" "$log"; then
                return 0
            fi
            if [[ -n "$APP_PID" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
                return 1
            fi
            sleep 0.1
        done
        return 1
    }

    wait_frame() {
        local window="$1"
        local output=""
        for _ in $(seq 1 100); do
            if output="$("$CTL" colors "$window" 2>/dev/null)"; then
                printf '%s\n' "$output"
                return 0
            fi
            sleep 0.1
        done
        return 1
    }

    if [[ -n "$COLOR_CONFIG" ]]; then
        export FONTCONFIG_FILE="$COLOR_CONFIG"
    else
        unset FONTCONFIG_FILE
    fi
    NAXUI_GL_DEBUG=1 "$BIN" >"$COLOR_LOG" 2>&1 &
    APP_PID=$!
    WINDOW="$(wait_window)" || {
        cat "$COLOR_LOG" >&2
        echo "error: color-emoji window did not appear" >&2
        exit 1
    }
    wait_state "$COLOR_LOG" color || {
        cat "$COLOR_LOG" >&2
        echo "error: text stack did not report color emoji state=color" >&2
        exit 1
    }
    wait_log "$COLOR_LOG" "GL_VERSION=" || {
        cat "$COLOR_LOG" >&2
        echo "error: GTK3/GL runtime lines did not appear" >&2
        exit 1
    }
    GEOMETRY="$("$CTL" geometry "$WINDOW")"
    COLORS="$(wait_frame "$WINDOW")" || {
        cat "$COLOR_LOG" >&2
        echo "error: color-emoji framebuffer stayed empty" >&2
        exit 1
    }
    if [[ "$GEOMETRY" != "760x600" ]]; then
        echo "error: color window geometry ${GEOMETRY}, expected 760x600" >&2
        exit 1
    fi
    if ! grep -Fq "GTK3 + GtkGLArea window backend" "$COLOR_LOG" ||
       ! grep -Fq "GL_VERSION=" "$COLOR_LOG"; then
        echo "error: GTK3/GL runtime lines are missing" >&2
        cat "$COLOR_LOG" >&2
        exit 1
    fi
    sleep 0.5
    CAPTURE_INFO="$("$CAPTURE_BIN" "$WINDOW" "$CAPTURE")"
    COLOR_STATE="$(grep -F 'native: color-emoji state=' "$COLOR_LOG" | tail -n 1)"
    kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    APP_PID=""
    sleep 0.3

    {
        echo "date=$(date -Is)"
        echo "host=$(uname -srvmo)"
        echo "display=$DISPLAY"
        echo "title=$TITLE"
        echo "window=$WINDOW"
        echo "geometry=$GEOMETRY"
        echo "colors=$COLORS"
        echo "capture=$CAPTURE_INFO"
        echo "color_state=$COLOR_STATE"
        if [[ -n "$COLOR_CONFIG" ]]; then
            echo "fontconfig_file=$COLOR_CONFIG"
        else
            echo "fontconfig_file=<system default>"
        fi
        echo "font_list_begin"
        cat "$FONT_LIST"
        echo "font_list_end"
        echo "app_log_begin"
        cat "$COLOR_LOG"
        echo "app_log_end"
    } >"$SESSION_OUT"

    export FONTCONFIG_FILE="$MONO_CONFIG"
    NAXUI_GL_DEBUG=1 "$BIN" >"$MONO_LOG" 2>&1 &
    APP_PID=$!
    MONO_WINDOW="$(wait_window)" || {
        cat "$MONO_LOG" >&2
        echo "error: monochrome probe window did not appear" >&2
        exit 1
    }
    wait_state "$MONO_LOG" monochrome || {
        cat "$MONO_LOG" >&2
        echo "error: no-color fontconfig did not report state=monochrome" >&2
        exit 1
    }
    wait_log "$MONO_LOG" "GL_VERSION=" || {
        cat "$MONO_LOG" >&2
        echo "error: monochrome GTK3/GL runtime lines did not appear" >&2
        exit 1
    }
    wait_frame "$MONO_WINDOW" >/dev/null || {
        cat "$MONO_LOG" >&2
        echo "error: monochrome framebuffer stayed empty" >&2
        exit 1
    }
    MONO_STATE="$(grep -F 'native: color-emoji state=' "$MONO_LOG" | tail -n 1)"
    kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    APP_PID=""
    {
        echo "monochrome_window=$MONO_WINDOW"
        echo "monochrome_state=$MONO_STATE"
        echo "monochrome_app_log_begin"
        cat "$MONO_LOG"
        echo "monochrome_app_log_end"
    } >>"$SESSION_OUT"
    exit 0
fi

if [[ ! -x "$BIN" && "${NAXUI_SMOKE_SKIP_BUILD:-0}" == "1" ]]; then
    echo "error: color-emoji smoke binary not found at $BIN" >&2
    exit 2
fi
for tool in xvfb-run gcc fc-list python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is required for the Linux color-emoji smoke test" >&2
        exit 2
    fi
done
PYTHON="$(command -v python3)"

mkdir -p "$OUTDIR" "$(dirname "$SCREENSHOT")" "$(dirname "$SESSION")"

if [[ "${NAXUI_SMOKE_SKIP_BUILD:-0}" != "1" ]]; then
    source "$ROOT/scripts/lib.sh"
    naxui_init_linux_build
    "$ROOT/scripts/build-native.sh" \
        "$ROOT/examples/color_emoji/color_emoji.n" "$BIN"
fi

TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-color-emoji.XXXXXX")"
FONT_DOWNLOAD_DIR=""
cleanup() {
    if [[ -n "$FONT_DOWNLOAD_DIR" ]]; then
        rm -rf "$FONT_DOWNLOAD_DIR"
    fi
    rm -rf "$TMPDIR_SMOKE"
}
trap cleanup EXIT

gcc -O2 -Wall -Wextra -o "$TMPDIR_SMOKE/x11_ctl" \
    "$ROOT/tests/smoke/x11_ctl.c" -lX11
gcc -O2 -Wall -Wextra -o "$TMPDIR_SMOKE/x11_capture" \
    "$ROOT/tests/smoke/x11_capture.c" -lX11 -lpng

COLOR_CONFIG=""
if [[ -n "${FONTCONFIG_FILE:-}" ]]; then
    if [[ ! -f "$FONTCONFIG_FILE" ]]; then
        echo "error: FONTCONFIG_FILE=$FONTCONFIG_FILE does not exist" >&2
        exit 2
    fi
    COLOR_CONFIG="$FONTCONFIG_FILE"
elif fc-list ':color=true' family file 2>/dev/null | grep -q .; then
    COLOR_CONFIG=""
elif [[ -f /tmp/naxui-emoji-font/fonts.conf ]]; then
    COLOR_CONFIG=/tmp/naxui-emoji-font/fonts.conf
else
    if ! command -v apt-get >/dev/null 2>&1 || ! command -v dpkg-deb >/dev/null 2>&1; then
        echo "error: no color emoji font is available and apt-get/dpkg-deb are missing" >&2
        echo "       install fonts-noto-color-emoji or set FONTCONFIG_FILE" >&2
        exit 2
    fi
    FONT_DOWNLOAD_DIR="$(mktemp -d "$OUTDIR/font.XXXXXX")"
    (
        cd "$FONT_DOWNLOAD_DIR"
        apt-get download fonts-noto-color-emoji
    )
    DEB="$(find "$FONT_DOWNLOAD_DIR" -maxdepth 1 -name 'fonts-noto-color-emoji*.deb' -print -quit)"
    if [[ -z "$DEB" ]]; then
        echo "error: apt-get download produced no fonts-noto-color-emoji .deb" >&2
        exit 2
    fi
    dpkg-deb -x "$DEB" "$FONT_DOWNLOAD_DIR/root"
    FONT_FILE="$(find "$FONT_DOWNLOAD_DIR/root" -name 'NotoColorEmoji.ttf' -print -quit)"
    if [[ -z "$FONT_FILE" ]]; then
        echo "error: extracted fonts-noto-color-emoji package has no NotoColorEmoji.ttf" >&2
        exit 2
    fi
    mkdir -p "$FONT_DOWNLOAD_DIR/cache"
    printf '%s\n' \
        '<?xml version="1.0"?>' \
        '<!DOCTYPE fontconfig SYSTEM "fonts.dtd">' \
        '<fontconfig>' \
        '  <dir>/usr/share/fonts</dir>' \
        '  <dir>/usr/local/share/fonts</dir>' \
        "  <dir>${HOME}/.local/share/fonts</dir>" \
        "  <dir>${HOME}/.fonts</dir>" \
        "  <dir>$(dirname "$FONT_FILE")</dir>" \
        "  <cachedir>$FONT_DOWNLOAD_DIR/cache</cachedir>" \
        '  <include ignore_missing="yes">/etc/fonts/conf.d</include>' \
        '</fontconfig>' >"$FONT_DOWNLOAD_DIR/fonts.conf"
    COLOR_CONFIG="$FONT_DOWNLOAD_DIR/fonts.conf"
fi

if [[ -n "$COLOR_CONFIG" ]]; then
    FONTCONFIG_FILE="$COLOR_CONFIG" fc-list ':color=true' family file style \
        >"$OUTDIR/font-list.txt"
else
    fc-list ':color=true' family file style >"$OUTDIR/font-list.txt"
fi
if [[ ! -s "$OUTDIR/font-list.txt" ]]; then
    echo "error: fontconfig reported no color emoji font" >&2
    cat "$OUTDIR/font-list.txt" >&2
    exit 2
fi

mkdir -p "$TMPDIR_SMOKE/empty-fonts" "$TMPDIR_SMOKE/empty-cache"
printf '%s\n' \
    '<?xml version="1.0"?>' \
    '<!DOCTYPE fontconfig SYSTEM "fonts.dtd">' \
    '<fontconfig>' \
    "  <dir>$TMPDIR_SMOKE/empty-fonts</dir>" \
    "  <cachedir>$TMPDIR_SMOKE/empty-cache</cachedir>" \
    '</fontconfig>' >"$TMPDIR_SMOKE/no-color-fonts.conf"

NAXUI_SMOKE_BIN="$BIN" \
NAXUI_SMOKE_TITLE="$TITLE" \
NAXUI_EMOJI_OUTDIR="$OUTDIR" \
NAXUI_EMOJI_CTL="$TMPDIR_SMOKE/x11_ctl" \
NAXUI_EMOJI_CAPTURE_BIN="$TMPDIR_SMOKE/x11_capture" \
NAXUI_EMOJI_CAPTURE="$OUTDIR/color-emoji.png" \
NAXUI_EMOJI_COLOR_CONFIG="$COLOR_CONFIG" \
NAXUI_EMOJI_MONO_CONFIG="$TMPDIR_SMOKE/no-color-fonts.conf" \
    xvfb-run -a -s "-screen 0 900x700x24" bash "$0" --inner

PIXEL_STATS="$("$PYTHON" "$ROOT/tests/smoke/linux_color_emoji_pixels.py" \
    "$OUTDIR/color-emoji.png")"
printf 'pixel_stats=%s\n' "$PIXEL_STATS" >>"$OUTDIR/session.txt"
SATURATED="$(sed -n 's/.*saturated=\([0-9][0-9]*\).*/\1/p' <<<"$PIXEL_STATS")"
YELLOW="$(sed -n 's/.*yellow=\([0-9][0-9]*\).*/\1/p' <<<"$PIXEL_STATS")"
YELLOW_LARGE="$(sed -n 's/.*yellow_large=\([0-9][0-9]*\).*/\1/p' <<<"$PIXEL_STATS")"
LARGEST_YELLOW="$(sed -n 's/.*largest_yellow=\([0-9][0-9]*\).*/\1/p' <<<"$PIXEL_STATS")"
if [[ -z "$SATURATED" || "$SATURATED" -lt 500 ]]; then
    echo "error: capture lacks saturated pixels: $PIXEL_STATS" >&2
    exit 1
fi
if [[ -z "$YELLOW" || "$YELLOW" -lt 500 ]]; then
    echo "error: capture lacks yellow emoji pixels: $PIXEL_STATS" >&2
    exit 1
fi
if [[ -z "$YELLOW_LARGE" || "$YELLOW_LARGE" -lt 3 ]]; then
    echo "error: capture lacks three visible yellow emoji components: $PIXEL_STATS" >&2
    exit 1
fi
if [[ -z "$LARGEST_YELLOW" || "$LARGEST_YELLOW" -lt 100 ]]; then
    echo "error: yellow emoji component is too small: $PIXEL_STATS" >&2
    exit 1
fi

if [[ "$(realpath -m "$OUTDIR/color-emoji.png")" != "$(realpath -m "$SCREENSHOT")" ]]; then
    cp "$OUTDIR/color-emoji.png" "$SCREENSHOT"
fi
if [[ "$(realpath -m "$OUTDIR/session.txt")" != "$(realpath -m "$SESSION")" ]]; then
    cp "$OUTDIR/session.txt" "$SESSION"
fi
echo "PASS $PIXEL_STATS"
echo "PASS screenshot=$SCREENSHOT"
echo "PASS session=$SESSION"
grep -F 'native: color-emoji state=color' "$OUTDIR/color-app.log" | tail -n 1
grep -F 'native: color-emoji state=monochrome' "$OUTDIR/monochrome-app.log" | tail -n 1
