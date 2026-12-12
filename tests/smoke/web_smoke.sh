#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PORT="${NAXUI_WEB_SMOKE_PORT:-8090}"
SECURE_PORT="${NAXUI_WEB_SMOKE_SECURE_PORT:-$((PORT + 1))}"
REMOTE_PORT="${NAXUI_WEB_SMOKE_REMOTE_PORT:-$((PORT + 2))}"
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
    if [[ -n "${SERVER_PID_REMOTE:-}" ]]; then
        kill "${SERVER_PID_REMOTE}" 2>/dev/null || true
        wait "${SERVER_PID_REMOTE}" 2>/dev/null || true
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

listener_output() {
    if command -v ss >/dev/null 2>&1; then
        ss -ltn 2>/dev/null
    elif command -v lsof >/dev/null 2>&1; then
        lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null
    else
        return 1
    fi
}

assert_listener_addr() {
    local expected_addr="$1"
    local port="$2"
    local label="$3"
    local output
    if ! output="$(listener_output)"; then
        echo "warning: no ss/lsof available; cannot verify ${label} bind address" >&2
        return 0
    fi
    if [[ "${expected_addr}" == "0.0.0.0" ]]; then
        if ! printf '%s\n' "${output}" | grep -Eq "(0\.0\.0\.0|\*|\[::\]):${port}([[:space:]]|$)"; then
            echo "error: ${label} is not listening on a wildcard address:${port}" >&2
            printf '%s\n' "${output}" | grep -E ":${port}([[:space:]]|$)" >&2 || true
            exit 1
        fi
        return 0
    fi
    if ! printf '%s\n' "${output}" | grep -Fq "${expected_addr}:${port}"; then
        echo "error: ${label} is not listening on ${expected_addr}:${port}" >&2
        printf '%s\n' "${output}" | grep -E ":${port}([[:space:]]|$)" >&2 || true
        exit 1
    fi
}

assert_not_wildcard_listener() {
    local port="$1"
    local label="$2"
    local output
    if ! output="$(listener_output)"; then
        echo "warning: no ss/lsof available; cannot verify ${label} wildcard bind" >&2
        return 0
    fi
    if printf '%s\n' "${output}" | grep -Eq "(0\.0\.0\.0|\*|\[::\]):${port}([[:space:]]|$)"; then
        echo "error: ${label} is listening on a wildcard address instead of loopback" >&2
        printf '%s\n' "${output}" | grep -E ":${port}([[:space:]]|$)" >&2 || true
        exit 1
    fi
}

assert_security_headers() {
    local file="$1"
    local label="$2"
    local header
    for header in \
        'x-frame-options: DENY' \
        'referrer-policy: same-origin' \
        'permissions-policy: camera=(), microphone=(), geolocation=()' \
        "content-security-policy: default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"; do
        if ! grep -Fqi "${header}" "${file}"; then
            echo "error: ${label} is missing security header: ${header}" >&2
            cat "${file}" >&2
            exit 1
        fi
    done
}

assert_resource_headers() {
    local file="$1"
    local label="$2"
    local cache_control="$3"
    local header
    for header in \
        'x-content-type-options: nosniff' \
        'referrer-policy: same-origin' \
        'x-frame-options: DENY' \
        'permissions-policy: camera=(), microphone=(), geolocation=()'; do
        if ! grep -Fqi "${header}" "${file}"; then
            echo "error: ${label} is missing security header: ${header}" >&2
            cat "${file}" >&2
            exit 1
        fi
    done
    if ! grep -Fqi "cache-control: ${cache_control}" "${file}"; then
        echo "error: ${label} is missing cache policy: ${cache_control}" >&2
        cat "${file}" >&2
        exit 1
    fi
    if grep -Eqi '^Content-Security-Policy:' "${file}"; then
        echo "error: ${label} must not emit an HTML Content-Security-Policy" >&2
        cat "${file}" >&2
        exit 1
    fi
}

assert_listener_addr "127.0.0.1" "${PORT}" "default web server"
assert_not_wildcard_listener "${PORT}" "default web server"

health_headers="${TMPDIR_SMOKE}/health.headers"
health_body="${TMPDIR_SMOKE}/health.body"
health_status="$(curl -s -D "${health_headers}" -o "${health_body}" \
    -w '%{http_code}' "http://127.0.0.1:${PORT}/health")"
if [[ "${health_status}" != "200" ]]; then
    echo "error: health route returned ${health_status}" >&2
    exit 1
fi
assert_resource_headers "${health_headers}" "GET /health" "no-store"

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
assert_security_headers "${header_file}" "default GET /"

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
if grep -Eqi '^Set-Cookie:' "${manifest_headers}"; then
    echo "error: manifest route must not create or rotate a session" >&2
    exit 1
fi
assert_resource_headers "${manifest_headers}" "manifest route" "public, max-age=3600"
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
assert_resource_headers "${worker_headers}" "service-worker route" "no-cache"
if ! grep -Eqi '^Service-Worker-Allowed: /' "${worker_headers}"; then
    echo "error: service-worker route is missing Service-Worker-Allowed" >&2
    exit 1
fi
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
    assert_resource_headers "${icon_headers}" "asset ${icon_path}" "public, max-age=3600"
done

missing_route_headers="${TMPDIR_SMOKE}/missing-route.headers"
missing_route_status="$(curl -s -D "${missing_route_headers}" -o "${TMPDIR_SMOKE}/missing-route.body" \
    -w '%{http_code}' "http://127.0.0.1:${PORT}/definitely-missing")"
if [[ "${missing_route_status}" != "404" ]]; then
    echo "error: unmatched route returned ${missing_route_status}, expected 404" >&2
    exit 1
fi
assert_resource_headers "${missing_route_headers}" "unmatched route 404" "no-store"

invalid_asset_headers="${TMPDIR_SMOKE}/invalid-asset.headers"
invalid_asset_status="$(curl -s -D "${invalid_asset_headers}" -o "${TMPDIR_SMOKE}/invalid-asset.body" \
    -w '%{http_code}' "http://127.0.0.1:${PORT}/asset?path=../README.md")"
if [[ "${invalid_asset_status}" != "404" ]]; then
    echo "error: invalid asset returned ${invalid_asset_status}, expected 404" >&2
    exit 1
fi
assert_resource_headers "${invalid_asset_headers}" "invalid asset 404" "no-store"

csrf_token="$(sed -n 's/.*<meta name="naxui-csrf-token" content="\([0-9a-f]\{64\}\)">.*/\1/p' <<<"${page}" | head -n1)"
if [[ -z "${csrf_token}" ]]; then
    echo "error: page is missing the session CSRF meta tag" >&2
    exit 1
fi
origin="http://127.0.0.1:${PORT}"

event_headers="${TMPDIR_SMOKE}/event.headers"
event_body_file="${TMPDIR_SMOKE}/event.body"
curl -sf -D "${event_headers}" -o "${event_body_file}" \
    -b "${COOKIE_JAR}" -c "${COOKIE_JAR}" -X POST \
    -H "Origin: ${origin}" -H "X-CSRF-Token: ${csrf_token}" \
    --data 'path=0.1&event=scroll&value=40' \
    "http://127.0.0.1:${PORT}/event"
after_scroll="$(cat "${event_body_file}")"
if ! grep -q 'scroll-total 40' <<<"${after_scroll}"; then
    echo "error: scroll event did not reach on_scroll" >&2
    exit 1
fi
assert_security_headers "${event_headers}" "POST /event"
after_negative="$(curl -sf -b "${COOKIE_JAR}" -c "${COOKIE_JAR}" -X POST \
    -H "Origin: ${origin}" -H "X-CSRF-Token: ${csrf_token}" \
    --data 'path=0.1&event=scroll&value=-10' \
    "http://127.0.0.1:${PORT}/event")"
if ! grep -q 'scroll-total 50' <<<"${after_negative}"; then
    echo "error: negative scroll delta did not reach on_scroll" >&2
    exit 1
fi

missing_headers="${TMPDIR_SMOKE}/missing.headers"
missing_status="$(curl -s -D "${missing_headers}" -o "${TMPDIR_SMOKE}/missing.body" -w '%{http_code}' \
    -b "${COOKIE_JAR}" -X POST -H "Origin: ${origin}" \
    --data 'path=0.1&event=scroll&value=10' \
    "http://127.0.0.1:${PORT}/event")"
if [[ "${missing_status}" != "403" ]] || ! grep -q 'missing CSRF token' "${TMPDIR_SMOKE}/missing.body"; then
    echo "error: expected missing-token POST to return 403, got ${missing_status}: $(cat "${TMPDIR_SMOKE}/missing.body")" >&2
    exit 1
fi
assert_security_headers "${missing_headers}" "rejected POST /event"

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

reset_headers="${TMPDIR_SMOKE}/reset.headers"
reset_body_file="${TMPDIR_SMOKE}/reset.body"
reset_status="$(curl -s -D "${reset_headers}" -o "${reset_body_file}" -w '%{http_code}' \
    -b "${COOKIE_JAR}" -X POST -H "Origin: ${origin}" -H "X-CSRF-Token: ${csrf_token}" \
    "http://127.0.0.1:${PORT}/session/reset")"
if [[ "${reset_status}" != "200" ]]; then
    echo "error: expected POST /session/reset to return 200, got ${reset_status}: $(cat "${reset_body_file}")" >&2
    exit 1
fi
assert_security_headers "${reset_headers}" "POST /session/reset"

NAXUI_WEB_BIND_ADDR=0.0.0.0 "${BIN}" "${REMOTE_PORT}" >"${TMPDIR_SMOKE}/remote.log" 2>&1 &
SERVER_PID_REMOTE=$!
for _ in $(seq 1 100); do
    if curl -sf "http://127.0.0.1:${REMOTE_PORT}/health" >/dev/null; then
        break
    fi
    sleep 0.1
done
if ! curl -sf "http://127.0.0.1:${REMOTE_PORT}/health" >/dev/null; then
    echo "error: opt-in remote web server did not become healthy on port ${REMOTE_PORT}" >&2
    cat "${TMPDIR_SMOKE}/remote.log" >&2
    exit 1
fi
if ! grep -Fq "(remote bind explicitly enabled via NAXUI_WEB_BIND_ADDR)" "${TMPDIR_SMOKE}/remote.log"; then
    echo "error: opt-in remote bind was not announced in the server log" >&2
    cat "${TMPDIR_SMOKE}/remote.log" >&2
    exit 1
fi
assert_listener_addr "0.0.0.0" "${REMOTE_PORT}" "opt-in remote web server"
kill "${SERVER_PID_REMOTE}" 2>/dev/null || true
wait "${SERVER_PID_REMOTE}" 2>/dev/null || true
SERVER_PID_REMOTE=""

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
assert_security_headers "${secure_header_file}" "secure GET /"

echo "web-smoke port=${PORT} content-type=${content_type_value} headers=${content_type_count}"
echo "web-smoke scroll=0->40->50 listener=present"
echo "web-smoke mobile-pwa viewport-fit=cover manifest=200 sw=no-cache icons=3"
echo "web-smoke security missing=403 forged=403 cross-origin=403 secure-cookie=present"
echo "web-smoke bind default=127.0.0.1 opt-in=0.0.0.0 security-headers=all"
echo "web-smoke all-paths health/asset/manifest/service-worker/404 headers=common html-csp=present"
