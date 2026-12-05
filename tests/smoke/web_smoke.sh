#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PORT="${NAXUI_WEB_SMOKE_PORT:-8090}"
SECURE_PORT="${NAXUI_WEB_SMOKE_SECURE_PORT:-$((PORT + 1))}"
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-web-smoke.XXXXXX")"
COOKIE_JAR="${TMPDIR_SMOKE}/cookies.txt"

cleanup() {
    if [[ -n "${SERVER_PID:-}" ]]; then
        kill "${SERVER_PID}" 2>/dev/null || true
        wait "${SERVER_PID}" 2>/dev/null || true
    fi
    if [[ -n "${SERVER_PID_SECURE:-}" ]]; then
        kill "${SERVER_PID_SECURE}" 2>/dev/null || true
        wait "${SERVER_PID_SECURE}" 2>/dev/null || true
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
if printf '%s\n' "${headers}" | grep -Eqi '^Set-Cookie: .*; Secure'; then
    echo "error: default HTTP mode must not set a Secure cookie" >&2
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
csrf_token="$(sed -n 's/.*<meta name="naxui-csrf-token" content="\([0-9a-f]\{64\}\)">.*/\1/p' <<<"${page}" | head -n1)"
if [[ -z "${csrf_token}" ]]; then
    echo "error: page is missing the session CSRF meta tag" >&2
    exit 1
fi
origin="http://127.0.0.1:${PORT}"

after_scroll="$(curl -sf -b "${COOKIE_JAR}" -c "${COOKIE_JAR}" -X POST \
    -H "Origin: ${origin}" -H "X-CSRF-Token: ${csrf_token}" \
    --data 'path=0.1&event=scroll&value=40' \
    "http://127.0.0.1:${PORT}/event")"
if ! grep -q 'scroll-total 40' <<<"${after_scroll}"; then
    echo "error: scroll event did not reach on_scroll" >&2
    exit 1
fi
after_negative="$(curl -sf -b "${COOKIE_JAR}" -c "${COOKIE_JAR}" -X POST \
    -H "Origin: ${origin}" -H "X-CSRF-Token: ${csrf_token}" \
    --data 'path=0.1&event=scroll&value=-10' \
    "http://127.0.0.1:${PORT}/event")"
if ! grep -q 'scroll-total 50' <<<"${after_negative}"; then
    echo "error: negative scroll delta did not reach on_scroll" >&2
    exit 1
fi

missing_status="$(curl -s -o "${TMPDIR_SMOKE}/missing.body" -w '%{http_code}' \
    -b "${COOKIE_JAR}" -X POST -H "Origin: ${origin}" \
    --data 'path=0.1&event=scroll&value=10' \
    "http://127.0.0.1:${PORT}/event")"
if [[ "${missing_status}" != "403" ]] || ! grep -q 'missing CSRF token' "${TMPDIR_SMOKE}/missing.body"; then
    echo "error: expected missing-token POST to return 403, got ${missing_status}: $(cat "${TMPDIR_SMOKE}/missing.body")" >&2
    exit 1
fi

forged_status="$(curl -s -o "${TMPDIR_SMOKE}/forged.body" -w '%{http_code}' \
    -b "${COOKIE_JAR}" -X POST -H "Origin: ${origin}" \
    -H "X-CSRF-Token: $(printf 'a%.0s' {1..64})" \
    --data 'path=0.1&event=scroll&value=10' \
    "http://127.0.0.1:${PORT}/event")"
if [[ "${forged_status}" != "403" ]] || ! grep -q 'invalid CSRF token' "${TMPDIR_SMOKE}/forged.body"; then
    echo "error: expected forged-token POST to return 403, got ${forged_status}: $(cat "${TMPDIR_SMOKE}/forged.body")" >&2
    exit 1
fi

cross_status="$(curl -s -o "${TMPDIR_SMOKE}/cross.body" -w '%{http_code}' \
    -b "${COOKIE_JAR}" -X POST -H "Origin: http://evil.example" \
    -H "X-CSRF-Token: ${csrf_token}" \
    --data 'path=0.1&event=scroll&value=10' \
    "http://127.0.0.1:${PORT}/event")"
if [[ "${cross_status}" != "403" ]] || ! grep -q 'cross-origin state-changing request' "${TMPDIR_SMOKE}/cross.body"; then
    echo "error: expected cross-origin POST to return 403, got ${cross_status}: $(cat "${TMPDIR_SMOKE}/cross.body")" >&2
    exit 1
fi

"${BIN}" "${SECURE_PORT}" secure >"${TMPDIR_SMOKE}/secure.log" 2>&1 &
SERVER_PID_SECURE=$!
for _ in $(seq 1 100); do
    if curl -sf "http://127.0.0.1:${SECURE_PORT}/health" >/dev/null; then
        break
    fi
    sleep 0.1
done
if ! curl -sf "http://127.0.0.1:${SECURE_PORT}/health" >/dev/null; then
    echo "error: secure-mode web server did not become healthy on port ${SECURE_PORT}" >&2
    cat "${TMPDIR_SMOKE}/secure.log" >&2
    exit 1
fi
secure_headers="$(curl -si "http://127.0.0.1:${SECURE_PORT}/")"
if ! printf '%s\n' "${secure_headers}" | grep -Eqi '^Set-Cookie: naxui_session=[0-9a-f]{64}; Path=/; HttpOnly; SameSite=Lax; Secure; Max-Age=1800'; then
    echo "error: secure mode did not emit the expected Secure cookie attributes" >&2
    printf '%s\n' "${secure_headers}" | grep -i '^Set-Cookie:' >&2 || true
    exit 1
fi

echo "web-smoke port=${PORT} content-type=${content_type_value} headers=${content_type_count}"
echo "web-smoke scroll=0->40->50 listener=present"
echo "web-smoke security missing=403 forged=403 cross-origin=403 secure-cookie=present"
