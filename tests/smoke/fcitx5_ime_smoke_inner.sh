#!/usr/bin/env bash
set -euo pipefail

BIN="${NAXUI_FCITX5_BIN:?}"
CTL="${NAXUI_FCITX5_CTL:?}"
CAPTURE="${NAXUI_FCITX5_CAPTURE:?}"
ARTIFACT_DIR="${NAXUI_FCITX5_ARTIFACT_DIR:?}"
TMPDIR_SMOKE="${NAXUI_FCITX5_TMP:?}"
IM_MODULE="${NAXUI_FCITX5_IM_MODULE:?}"
TITLE="NaxUI Native Counter"
APP_LOG="$ARTIFACT_DIR/fcitx5-native.log"
FCITX_LOG="$ARTIFACT_DIR/fcitx5-daemon.log"
A11Y_LOG="$ARTIFACT_DIR/fcitx5-a11y.json"
PREEDIT_PNG="$ARTIFACT_DIR/fcitx5-preedit.png"
PREEDIT_SCREEN_PNG="$ARTIFACT_DIR/fcitx5-preedit-screen.png"
COMMIT_PNG="$ARTIFACT_DIR/fcitx5-commit.png"

cleanup() {
    if [[ -n "${APP_PID:-}" ]]; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
    if [[ -n "${FCITX_PID:-}" ]]; then
        kill "$FCITX_PID" 2>/dev/null || true
        wait "$FCITX_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

export XDG_RUNTIME_DIR="$TMPDIR_SMOKE/runtime"
export XDG_CONFIG_HOME="$TMPDIR_SMOKE/config"
mkdir -p "$XDG_RUNTIME_DIR" "$XDG_CONFIG_HOME/fcitx5"
chmod 700 "$XDG_RUNTIME_DIR"
export NO_AT_BRIDGE=1
export GTK_IM_MODULE=fcitx
export GTK_IM_MODULE_FILE="$TMPDIR_SMOKE/immodules.cache"
export XMODIFIERS=@im=fcitx

cat >"$XDG_CONFIG_HOME/fcitx5/profile" <<'PROFILE'
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=pinyin
[Groups/0/Items/0]
Name=keyboard-us
[Groups/0/Items/1]
Name=pinyin
[GroupOrder]
0=Default
PROFILE
cat >"$XDG_CONFIG_HOME/fcitx5/config" <<'CONF'
[Behavior]
ActiveByDefault=True
CONF
cat >"$GTK_IM_MODULE_FILE" <<CACHE
# GTK+ Input Method Modules file
"$IM_MODULE"
"fcitx" "Fcitx5 (Flexible Input Method Framework5)" "fcitx5" "/usr/locale" "ja:ko:zh:*"
CACHE

fcitx5 -D --replace >"$FCITX_LOG" 2>&1 &
FCITX_PID=$!
ready=0
for _ in $(seq 1 200); do
    if fcitx5-remote >/dev/null 2>&1; then
        ready=1
        break
    fi
    if ! kill -0 "$FCITX_PID" 2>/dev/null; then
        cat "$FCITX_LOG" >&2
        echo "error: fcitx5 exited before becoming ready" >&2
        exit 1
    fi
    sleep 0.1
done
if [[ "$ready" != 1 ]]; then
    cat "$FCITX_LOG" >&2
    echo "error: fcitx5-remote did not become ready" >&2
    exit 1
fi
fcitx5-remote -o >/dev/null 2>&1 || true
fcitx5-remote -s pinyin >/dev/null 2>&1 || true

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
xdotool mousemove --window "$WINDOW" $((box_x + box_w / 2)) $((box_y + box_h / 2)) click 1
sleep 0.4
im_name=""
for _ in $(seq 1 100); do
    fcitx5-remote -o >/dev/null 2>&1 || true
    fcitx5-remote -s pinyin >/dev/null 2>&1 || true
    im_name="$(fcitx5-remote -n 2>/dev/null || true)"
    if [[ "$im_name" == "pinyin" ]]; then
        break
    fi
    sleep 0.2
done
if [[ "$im_name" != "pinyin" ]]; then
    cat "$FCITX_LOG" >&2
    echo "error: Fcitx5 did not activate pinyin (${im_name})" >&2
    exit 1
fi
printf '%s\n' "$im_name" >"$ARTIFACT_DIR/fcitx5-selected-im.txt"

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
    echo "error: Fcitx5 did not produce a preedit" >&2
    exit 1
fi
"$CAPTURE" "$WINDOW_ID" "$PREEDIT_PNG"
"$CAPTURE" root "$PREEDIT_SCREEN_PNG"

xdotool key --clearmodifiers 2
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
    echo "error: Fcitx5 candidate 2 did not commit 你好" >&2
    exit 1
fi
if ! kill -0 "$APP_PID" 2>/dev/null; then
    cat "$APP_LOG" >&2
    echo "error: native counter crashed after the Fcitx5 commit callback" >&2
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
"$CAPTURE" "$WINDOW_ID" "$COMMIT_PNG"

grep 'naxui-ime: preedit active=1' "$APP_LOG"
grep 'naxui-ime: commit text=你好' "$APP_LOG"
printf 'fcitx5-ime: engine=%s preedit=%s commit=%s value=%s\n' \
    "$(fcitx5-remote -n)" "$preedit" "$commit" "$value"
printf 'fcitx5-ime: evidence=%s,%s,%s,%s\n' \
    "$PREEDIT_PNG" "$PREEDIT_SCREEN_PNG" "$COMMIT_PNG" "$A11Y_LOG"
