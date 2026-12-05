#!/usr/bin/env bash
set -euo pipefail

BIN="${NAXUI_SMOKE_BIN:?}"
CTL="${NAXUI_SMOKE_CTL:?}"
CAPTURE="${NAXUI_SMOKE_CAPTURE:?}"
TMPDIR_SMOKE="${NAXUI_SMOKE_TMP:?}"
EXIT_FILE="${NAXUI_WEBVIEW_EXIT_FILE:?}"
PNG="${NAXUI_SMOKE_PNG:?}"
TITLE="NaxUI WebView Runtime Smoke"
LOG="${TMPDIR_SMOKE}/webview.log"

NAXUI_WEBVIEW_EXIT_FILE="${EXIT_FILE}" "${BIN}" >"${LOG}" 2>&1 &
APP_PID=$!
cleanup() {
    kill "${APP_PID}" 2>/dev/null || true
    wait "${APP_PID}" 2>/dev/null || true
}
trap cleanup EXIT

for _ in $(seq 1 600); do
    grep -Fq '[webview-smoke] ready' "${LOG}" && break
    if ! kill -0 "${APP_PID}" 2>/dev/null; then
        cat "${LOG}" >&2
        echo "error: WebView smoke exited before reporting ready" >&2
        exit 1
    fi
    sleep 0.1
done
if ! grep -Fq '[webview-smoke] ready' "${LOG}"; then
    cat "${LOG}" >&2
    echo "error: WebView smoke did not become ready" >&2
    exit 1
fi

WINDOW=""
for _ in $(seq 1 50); do
    if WINDOW="$("${CTL}" find "${TITLE}" 2>/dev/null)"; then
        break
    fi
    sleep 0.1
done
if [[ -z "${WINDOW}" ]]; then
    cat "${LOG}" >&2
    echo "error: WebView window '${TITLE}' did not appear" >&2
    exit 1
fi

sleep 0.3
capture_out="$("${CAPTURE}" "${WINDOW}" "${PNG}")"
printf '%s\n' "${capture_out}"
distinct="$(sed -n 's/.*distinct=\([0-9][0-9]*\).*/\1/p' <<<"${capture_out}")"
if [[ -z "${distinct}" || "${distinct}" -lt 20 ]]; then
    cat "${LOG}" >&2
    echo "error: WebView screenshot was empty or flat (${capture_out})" >&2
    exit 1
fi
if [[ ! -s "${PNG}" ]]; then
    echo "error: WebView screenshot ${PNG} is empty" >&2
    exit 1
fi

touch "${EXIT_FILE}"
for _ in $(seq 1 100); do
    if ! kill -0 "${APP_PID}" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if ! wait "${APP_PID}"; then
    cat "${LOG}" >&2
    echo "error: WebView smoke exited with a failure status" >&2
    exit 1
fi

for marker in \
    '[webview-smoke] page->native=page-ready' \
    '[webview-smoke] eval=eval:42' \
    '[webview-smoke] native->page=ack:native->page' \
    '[webview-smoke] listener=naxui-message detail=native->page'; do
    if ! grep -Fq "${marker}" "${LOG}"; then
        cat "${LOG}" >&2
        echo "error: missing WebView marker: ${marker}" >&2
        exit 1
    fi
done

grep -F 'webview: GTK3 + WebKitGTK 4.1 (' "${LOG}"
grep -E '^\[webview-smoke\]' "${LOG}"
echo "webview-smoke backend=x11 capture=${capture_out}"
