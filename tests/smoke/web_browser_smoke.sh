#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PORT="${NAXUI_WEB_SMOKE_PORT:-8090}"
CDP_PORT="${NAXUI_CDP_PORT:-9223}"
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-browser-smoke.XXXXXX")"

cleanup() {
    if [[ -n "${SERVER_PID:-}" ]]; then
        kill "${SERVER_PID}" 2>/dev/null || true
        wait "${SERVER_PID}" 2>/dev/null || true
    fi
    if [[ -n "${CHROME_PID:-}" ]]; then
        kill "${CHROME_PID}" 2>/dev/null || true
        wait "${CHROME_PID}" 2>/dev/null || true
    fi
    # Chromium helper processes can still be flushing the profile after the
    # browser process exits; retry rather than turning cleanup into a failure.
    for _ in $(seq 1 20); do
        rm -rf "${TMPDIR_SMOKE}" 2>/dev/null && break
        sleep 0.1
    done
}
trap cleanup EXIT

if ! command -v node >/dev/null 2>&1; then
    echo "error: node is required for the browser smoke test" >&2
    exit 2
fi

CHROME="${NAXUI_CHROME:-}"
if [[ -z "${CHROME}" ]]; then
    for candidate in chromium chromium-browser google-chrome \
        "$HOME"/.cache/ms-playwright/chromium-*/chrome-linux*/chrome; do
        if [[ -x "${candidate}" ]]; then
            CHROME="${candidate}"
            break
        fi
        if resolved="$(command -v "${candidate}" 2>/dev/null)"; then
            CHROME="${resolved}"
            break
        fi
    done
fi
if [[ -n "${CHROME}" && ! -x "${CHROME}" ]]; then
    if resolved="$(command -v "${CHROME}" 2>/dev/null)"; then
        CHROME="${resolved}"
    fi
fi
if [[ -z "${CHROME}" || ! -x "${CHROME}" ]]; then
    echo "error: Chromium was not found; set NAXUI_CHROME to its binary" >&2
    exit 2
fi

BIN="${TMPDIR_SMOKE}/web_scroll"
bash "${ROOT}/scripts/build-web.sh" \
    "${ROOT}/tests/web_scroll/web_scroll.n" "${BIN}" >/dev/null

"${BIN}" "${PORT}" >"${TMPDIR_SMOKE}/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 100); do
    if curl -sf "http://127.0.0.1:${PORT}/health" >/dev/null; then
        break
    fi
    sleep 0.1
done
if ! curl -sf "http://127.0.0.1:${PORT}/health" >/dev/null; then
    echo "error: web server did not become healthy on port ${PORT}" >&2
    exit 1
fi

"${CHROME}" --headless=new --no-sandbox --disable-gpu --disable-extensions \
    --remote-debugging-port="${CDP_PORT}" \
    --user-data-dir="${TMPDIR_SMOKE}/chrome-profile" \
    --window-size=900,700 about:blank >"${TMPDIR_SMOKE}/chrome.log" 2>&1 &
CHROME_PID=$!
for _ in $(seq 1 100); do
    if curl -sf "http://127.0.0.1:${CDP_PORT}/json" >/dev/null; then
        break
    fi
    sleep 0.1
done
if ! curl -sf "http://127.0.0.1:${CDP_PORT}/json" >/dev/null; then
    echo "error: Chromium DevTools endpoint did not start on port ${CDP_PORT}" >&2
    exit 1
fi

NAXUI_CDP_PORT="${CDP_PORT}" \
NAXUI_WEB_URL="http://127.0.0.1:${PORT}/" \
    node "${ROOT}/tests/smoke/web_scroll_browser.mjs"
