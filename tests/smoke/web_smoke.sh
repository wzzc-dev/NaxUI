#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PORT="${NAXUI_WEB_SMOKE_PORT:-8090}"
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-web-smoke.XXXXXX")"
COOKIE_JAR="${TMPDIR_SMOKE}/cookies.txt"

cleanup() {
    if [[ -n "${SERVER_PID:-}" ]]; then
        kill "${SERVER_PID}" 2>/dev/null || true
        wait "${SERVER_PID}" 2>/dev/null || true
    fi
    rm -rf "${TMPDIR_SMOKE}"
}
trap cleanup EXIT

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
    cat "${TMPDIR_SMOKE}/server.log" >&2
    exit 1
fi

headers="$(curl -si -c "${COOKIE_JAR}" "http://127.0.0.1:${PORT}/")"
content_type_count="$(printf '%s\n' "${headers}" | awk 'BEGIN{IGNORECASE=1} /^Content-Type:/{n++} END{print n+0}')"
content_type_value="$(printf '%s\n' "${headers}" | awk 'BEGIN{IGNORECASE=1} /^Content-Type:/{sub(/^[^:]*:[ ]*/, ""); gsub(/\r/, ""); print; exit}')"
if [[ "${content_type_count}" != "1" || "${content_type_value}" != "text/html; charset=utf-8" ]]; then
    echo "error: expected one text/html Content-Type, got count=${content_type_count} value=${content_type_value}" >&2
    exit 1
fi
if ! printf '%s\n' "${headers}" | grep -qi '^Set-Cookie: naxui_session=[0-9a-f]\{64\};.*HttpOnly.*SameSite=Lax'; then
    echo "error: expected an HttpOnly SameSite session cookie" >&2
    exit 1
fi

page="$(curl -sf -b "${COOKIE_JAR}" "http://127.0.0.1:${PORT}/")"
if ! grep -q 'data-scroll="1"' <<<"${page}"; then
    echo "error: scroll container was not rendered" >&2
    exit 1
fi
if ! grep -q 'addEventListener("scroll"' <<<"${page}"; then
    echo "error: scroll listener is missing from the page" >&2
    exit 1
fi
if ! grep -q 'scroll-total 0' <<<"${page}"; then
    echo "error: initial scroll-total marker is missing" >&2
    exit 1
fi

after_scroll="$(curl -sf -b "${COOKIE_JAR}" -c "${COOKIE_JAR}" -X POST --data 'path=0.1&event=scroll&value=40' \
    "http://127.0.0.1:${PORT}/event")"
if ! grep -q 'scroll-total 40' <<<"${after_scroll}"; then
    echo "error: scroll event did not reach on_scroll" >&2
    exit 1
fi
after_negative="$(curl -sf -b "${COOKIE_JAR}" -c "${COOKIE_JAR}" -X POST --data 'path=0.1&event=scroll&value=-10' \
    "http://127.0.0.1:${PORT}/event")"
if ! grep -q 'scroll-total 50' <<<"${after_negative}"; then
    echo "error: negative scroll delta did not reach on_scroll" >&2
    exit 1
fi

echo "web-smoke port=${PORT} content-type=${content_type_value} headers=${content_type_count}"
echo "web-smoke scroll=0->40->50 listener=present"
