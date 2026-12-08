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

header_file="${TMPDIR_SMOKE}/index.headers"
curl -s -D "${header_file}" -o /dev/null -c "${COOKIE_JAR}" "http://127.0.0.1:${PORT}/"
content_type_count="$(awk 'BEGIN{IGNORECASE=1} /^Content-Type:/{n++} END{print n+0}' "${header_file}")"
content_type_value="$(awk 'BEGIN{IGNORECASE=1} /^Content-Type:/{sub(/^[^:]*:[ ]*/, ""); gsub(/\r/, ""); print; exit}' "${header_file}")"
if [[ "${content_type_count}" != "1" || "${content_type_value}" != "text/html; charset=utf-8" ]]; then
    echo "error: expected one text/html Content-Type, got count=${content_type_count} value=${content_type_value}" >&2
    exit 1
fi
if ! grep -qi '^Set-Cookie: naxui_session=[0-9a-f]\{64\};.*HttpOnly.*SameSite=Lax' "${header_file}"; then
    echo "error: expected an HttpOnly SameSite session cookie" >&2
    exit 1
fi
if grep -Eqi '^Set-Cookie: .*; Secure' "${header_file}"; then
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
for marker in \
    'viewport-fit=cover' \
    '<link rel="manifest" href="/manifest.webmanifest">' \
    '<meta name="theme-color" content="#101828">' \
    'href="/asset?path=packaging/icons/naxui-180.png"' \
    'navigator.serviceWorker.register("/service-worker.js")'; do
    if ! grep -Fq "${marker}" <<<"${page}"; then
        echo "error: page is missing mobile/PWA marker: ${marker}" >&2
        exit 1
    fi
done

manifest_headers="${TMPDIR_SMOKE}/manifest.headers"
manifest_body="${TMPDIR_SMOKE}/manifest.json"
manifest_status="$(curl -s -D "${manifest_headers}" -o "${manifest_body}" \
    -w '%{http_code}' "http://127.0.0.1:${PORT}/manifest.webmanifest")"
if [[ "${manifest_status}" != "200" ]]; then
    echo "error: manifest route returned ${manifest_status}" >&2
    exit 1
fi
manifest_type="$(awk 'BEGIN{IGNORECASE=1} /^Content-Type:/{sub(/^[^:]*:[ ]*/, ""); gsub(/\r/, ""); print; exit}' "${manifest_headers}")"
if [[ "${manifest_type}" != "application/manifest+json; charset=utf-8" ]]; then
    echo "error: manifest Content-Type was ${manifest_type}" >&2
    exit 1
fi
if ! grep -Eqi '^Cache-Control: public, max-age=3600' "${manifest_headers}"; then
    echo "error: manifest route is missing its cache policy" >&2
    exit 1
fi
if grep -Eqi '^Set-Cookie:' "${manifest_headers}"; then
    echo "error: manifest route must not create or rotate a session" >&2
    exit 1
fi
for marker in '"display": "standalone"' '"theme_color": "#101828"' \
    'naxui-192.png' 'naxui-512.png'; do
    if ! grep -Fq "${marker}" "${manifest_body}"; then
        echo "error: manifest is missing ${marker}" >&2
        exit 1
    fi
done

worker_headers="${TMPDIR_SMOKE}/service-worker.headers"
worker_body="${TMPDIR_SMOKE}/service-worker.js"
worker_status="$(curl -s -D "${worker_headers}" -o "${worker_body}" \
    -w '%{http_code}' "http://127.0.0.1:${PORT}/service-worker.js")"
if [[ "${worker_status}" != "200" ]]; then
    echo "error: service-worker route returned ${worker_status}" >&2
    exit 1
fi
worker_type="$(awk 'BEGIN{IGNORECASE=1} /^Content-Type:/{sub(/^[^:]*:[ ]*/, ""); gsub(/\r/, ""); print; exit}' "${worker_headers}")"
if [[ "${worker_type}" != "application/javascript; charset=utf-8" ]]; then
    echo "error: service-worker Content-Type was ${worker_type}" >&2
    exit 1
fi
for header in \
    '^Cache-Control: no-cache' \
    '^Service-Worker-Allowed: /' \
    '^X-Content-Type-Options: nosniff'; do
    if ! grep -Eqi "${header}" "${worker_headers}"; then
        echo "error: service-worker route is missing header ${header}" >&2
        exit 1
    fi
done
if grep -Eqi '^Set-Cookie:' "${worker_headers}"; then
    echo "error: service-worker route must not create or rotate a session" >&2
    exit 1
fi
if grep -Eqi 'caches|respondWith|cache\.put' "${worker_body}"; then
    echo "error: service worker must remain cache-free and pass requests through" >&2
    exit 1
fi

for icon_path in packaging/icons/naxui-192.png packaging/icons/naxui-180.png \
    packaging/icons/naxui-512.png; do
    icon_headers="${TMPDIR_SMOKE}/${icon_path//\//-}.headers"
    icon_file="${TMPDIR_SMOKE}/${icon_path//\//-}.png"
    icon_status="$(curl -s -D "${icon_headers}" -o "${icon_file}" \
        -w '%{http_code}' "http://127.0.0.1:${PORT}/asset?path=${icon_path}")"
    if [[ "${icon_status}" != "200" ]]; then
        echo "error: icon route ${icon_path} returned ${icon_status}" >&2
        exit 1
    fi
    icon_type="$(awk 'BEGIN{IGNORECASE=1} /^Content-Type:/{sub(/^[^:]*:[ ]*/, ""); gsub(/\r/, ""); print; exit}' "${icon_headers}")"
    if [[ "${icon_type}" != image/png* ]]; then
        echo "error: icon route ${icon_path} Content-Type was ${icon_type}" >&2
        exit 1
    fi
    icon_magic="$(od -An -tx1 -N8 "${icon_file}" | tr -d ' \n')"
    if [[ "${icon_magic}" != "89504e470d0a1a0a" ]]; then
        echo "error: icon route ${icon_path} did not return a PNG" >&2
        exit 1
    fi
done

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
secure_header_file="${TMPDIR_SMOKE}/secure.headers"
curl -s -D "${secure_header_file}" -o /dev/null "http://127.0.0.1:${SECURE_PORT}/"
if ! grep -Eqi '^Set-Cookie: naxui_session=[0-9a-f]{64}; Path=/; HttpOnly; SameSite=Lax; Secure; Max-Age=1800' "${secure_header_file}"; then
    echo "error: secure mode did not emit the expected Secure cookie attributes" >&2
    grep -i '^Set-Cookie:' "${secure_header_file}" >&2 || true
    exit 1
fi

echo "web-smoke port=${PORT} content-type=${content_type_value} headers=${content_type_count}"
echo "web-smoke scroll=0->40->50 listener=present"
echo "web-smoke mobile-pwa viewport-fit=cover manifest=200 sw=no-cache icons=3"
echo "web-smoke security missing=403 forged=403 cross-origin=403 secure-cookie=present"
