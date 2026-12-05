#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_REAL_IME_BIN:?}"
CTL="${NAXUI_REAL_IME_CTL:?}"
CAPTURE="${NAXUI_REAL_IME_CAPTURE:?}"
ARTIFACT_DIR="${NAXUI_REAL_IME_ARTIFACT_DIR:?}"
TMPDIR_SMOKE="${NAXUI_REAL_IME_TMP:?}"
TITLE="NaxUI Native Counter"
APP_LOG="$ARTIFACT_DIR/real-ime-native.log"
IBUS_LOG="$ARTIFACT_DIR/real-ime-ibus.log"
ENGINE_LOG="$ARTIFACT_DIR/real-ime-engine.txt"
A11Y_LOG="$ARTIFACT_DIR/real-ime-a11y.json"
APP_PNG="$ARTIFACT_DIR/real-ime-commit.png"
PREEDIT_PNG="$ARTIFACT_DIR/real-ime-preedit.png"
PREEDIT_SCREEN_PNG="$ARTIFACT_DIR/real-ime-preedit-screen.png"
SELECTION_PNG="$ARTIFACT_DIR/real-ime-selection.png"
FINAL_PNG="$ARTIFACT_DIR/real-ime-after-cut.png"

cleanup() {
    if [[ -n "${APP_PID:-}" ]]; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
    if [[ -n "${IBUS_PID:-}" ]]; then
        kill "$IBUS_PID" 2>/dev/null || true
        wait "$IBUS_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

export XDG_RUNTIME_DIR="$TMPDIR_SMOKE/runtime"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
export NO_AT_BRIDGE=1
export IBUS_ENABLE_SYNC_HANDLER=1
export GTK_IM_MODULE=ibus
export XMODIFIERS=@im=ibus

ibus-daemon -r -x --verbose >"$IBUS_LOG" 2>&1 &
IBUS_PID=$!
for _ in $(seq 1 200); do
    if ibus engine >/dev/null 2>&1; then
        break
    fi
    if ! kill -0 "$IBUS_PID" 2>/dev/null; then
        cat "$IBUS_LOG" >&2
        echo "error: ibus-daemon exited before becoming ready" >&2
        exit 1
    fi
    sleep 0.1
done
ibus list-engine >"$ENGINE_LOG"
if ! grep -i 'libpinyin' "$ENGINE_LOG"; then
    echo "error: ibus-libpinyin is not installed or not registered" >&2
    exit 1
fi
ibus engine libpinyin >/dev/null 2>&1 || true
if [[ "$(ibus engine 2>/dev/null)" != "libpinyin" ]]; then
    echo "error: IBus did not activate the libpinyin engine" >&2
    ibus engine >&2 || true
    exit 1
fi
printf '%s\n' "$(ibus engine)" >"$ARTIFACT_DIR/real-ime-selected-engine.txt"

mkdir -p "$TMPDIR_SMOKE/app"
cd "$TMPDIR_SMOKE/app"
NAXUI_NATIVE=gtk NAXUI_IME_TRACE=1 "$BIN" >"$APP_LOG" 2>&1 &
APP_PID=$!
WINDOW=""
for _ in $(seq 1 200); do
    WINDOW="$(xdotool search --onlyvisible --name "$TITLE" 2>/dev/null | head -n 1 || true)"
    if [[ -n "$WINDOW" ]]; then
        break
    fi
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        cat "$APP_LOG" >&2
        echo "error: native counter exited before creating its window" >&2
        exit 1
    fi
    sleep 0.1
done
if [[ -z "$WINDOW" ]]; then
    cat "$APP_LOG" >&2
    echo "error: native counter window did not appear" >&2
    exit 1
fi
WINDOW_ID="$(printf '0x%x' "$WINDOW")"
focused=0
for _ in $(seq 1 100); do
    if xdotool windowfocus --sync "$WINDOW" 2>/dev/null; then
        focused=1
        break
    fi
    sleep 0.1
done
if [[ "$focused" != 1 ]]; then
    echo "error: could not focus the native counter window" >&2
    exit 1
fi

json=""
for _ in $(seq 1 150); do
    if json="$("$CTL" a11y "$WINDOW_ID" 2>/dev/null)"; then
        break
    fi
    sleep 0.1
done
if [[ -z "$json" ]]; then
    cat "$APP_LOG" >&2
    echo "error: native counter did not publish _NAXUI_A11Y" >&2
    exit 1
fi
bounds="$(jq -r '[.. | objects | select(.role == "textbox")][0] | "\(.x) \(.y) \(.w) \(.h)"' <<<"$json")"
if [[ -z "$bounds" || "$bounds" == "null null null null" ]]; then
    echo "$json" >&2
    echo "error: native counter did not expose textbox bounds" >&2
    exit 1
fi
read -r box_x box_y box_w box_h <<<"$bounds"
click_x=$((box_x + box_w / 2))
click_y=$((box_y + box_h / 2))
xdotool mousemove --window "$WINDOW" "$click_x" "$click_y" click 1
sleep 0.4

xdotool type --clearmodifiers --delay 120 nihao
preedit=""
for _ in $(seq 1 150); do
    preedit="$(grep 'naxui-ime: preedit active=1' "$APP_LOG" | tail -n 1 || true)"
    if [[ -n "$preedit" ]]; then
        break
    fi
    sleep 0.1
done
if [[ -z "$preedit" ]]; then
    cat "$APP_LOG" >&2
    echo "error: real IBus engine did not produce a preedit" >&2
    exit 1
fi
"$CAPTURE" "$WINDOW_ID" "$PREEDIT_PNG"
"$CAPTURE" root "$PREEDIT_SCREEN_PNG"

xdotool key --clearmodifiers space
commit=""
for _ in $(seq 1 150); do
    commit="$(grep 'naxui-ime: commit text=你好' "$APP_LOG" | tail -n 1 || true)"
    if [[ -n "$commit" ]]; then
        break
    fi
    sleep 0.1
done
if [[ -z "$commit" ]]; then
    cat "$APP_LOG" >&2
    echo "error: IBus candidate space did not commit 你好" >&2
    exit 1
fi

value=""
for _ in $(seq 1 150); do
    json="$("$CTL" a11y "$WINDOW_ID" 2>/dev/null || true)"
    value="$(jq -r '[.. | objects | select(.role == "textbox")][0].value // ""' <<<"$json" 2>/dev/null || true)"
    if [[ "$value" == "你好" ]]; then
        break
    fi
    sleep 0.1
done
if [[ "$value" != "你好" ]]; then
    cat "$APP_LOG" >&2
    echo "error: committed Chinese text did not reach the native textbox (${value})" >&2
    exit 1
fi
printf '%s\n' "$json" >"$A11Y_LOG"
"$CAPTURE" "$WINDOW_ID" "$APP_PNG"

xdotool key --clearmodifiers Left
sleep 0.2
xdotool key --clearmodifiers shift+Right
sleep 0.3
"$CAPTURE" "$WINDOW_ID" "$SELECTION_PNG"
xdotool key --clearmodifiers ctrl+x
value_after_cut=""
for _ in $(seq 1 100); do
    json="$("$CTL" a11y "$WINDOW_ID" 2>/dev/null || true)"
    value_after_cut="$(jq -r '[.. | objects | select(.role == "textbox")][0].value // ""' <<<"$json" 2>/dev/null || true)"
    if [[ "$value_after_cut" == "你" ]]; then
        break
    fi
    sleep 0.1
done
if [[ "$value_after_cut" != "你" ]]; then
    cat "$APP_LOG" >&2
    echo "error: caret/selection edit did not cut 好 (${value_after_cut})" >&2
    exit 1
fi
printf '%s\n' "$json" >"$ARTIFACT_DIR/real-ime-after-cut.json"
"$CAPTURE" "$WINDOW_ID" "$FINAL_PNG"

grep 'naxui-ime: preedit active=1' "$APP_LOG"
grep 'naxui-ime: commit text=你好' "$APP_LOG"
grep -i 'libpinyin' "$ENGINE_LOG"
printf 'real-ime: engine=%s preedit=%s commit=%s value=%s\n' \
    "$(ibus engine)" "$preedit" "$commit" "$value"
printf 'real-ime: caret-selection=verified Left+ShiftRight+CtrlX value=%s\n' "$value_after_cut"
printf 'real-ime: evidence=%s,%s,%s,%s,%s\n' \
    "$PREEDIT_PNG" "$APP_PNG" "$SELECTION_PNG" "$FINAL_PNG" "$A11Y_LOG"
