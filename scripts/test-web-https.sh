#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/naxui-web-https.XXXXXX")"
PIDS=()

cleanup() {
    for pid in "${PIDS[@]:-}"; do
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    done
    rm -rf "$TMP"
}
trap cleanup EXIT

free_port() {
    node -e 'const net=require("node:net");const s=net.createServer();s.listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})'
}

wait_for_https() {
    local url="$1"
    local log="$2"
    for _ in $(seq 1 200); do
        if curl --cacert "$TMP/cert.pem" -fsS "$url/health" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.05
    done
    echo "error: HTTPS server did not become healthy: $url" >&2
    cat "$log" >&2 || true
    exit 1
}

cd "$ROOT"
if ! command -v openssl >/dev/null 2>&1; then
    echo "error: openssl is required to generate the test certificate" >&2
    exit 2
fi

openssl req -x509 -newkey rsa:2048 -sha256 -days 2 -nodes \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
    -subj "/CN=127.0.0.1" -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1
chmod 600 "$TMP/key.pem"
mkdir -m 700 "$TMP/data"

bash scripts/build-web.sh tests/web_auth/web_auth.n "$TMP/web_auth"

UPSTREAM_PORT="$(free_port)"
HTTPS_PORT="$(free_port)"
NAXUI_WEB_AUTH_DIR="$TMP/data" \
    NAXUI_WEB_BOOTSTRAP_USER=alice \
    NAXUI_WEB_BOOTSTRAP_PASSWORD='correct-horse-battery' \
    "$TMP/web_auth" "$UPSTREAM_PORT" 1800 secure >"$TMP/upstream.log" 2>&1 &
PIDS+=("$!")

node scripts/web-tls-terminate.mjs \
    --cert "$TMP/cert.pem" --key "$TMP/key.pem" \
    --listen-host 127.0.0.1 --listen-port "$HTTPS_PORT" \
    --upstream-host 127.0.0.1 --upstream-port "$UPSTREAM_PORT" \
    --hsts-max-age 15552000 >"$TMP/tls.log" 2>&1 &
PIDS+=("$!")

HTTPS_URL="https://127.0.0.1:${HTTPS_PORT}"
ORIGIN="$HTTPS_URL"
wait_for_https "$HTTPS_URL" "$TMP/tls.log"

curl --cacert "$TMP/cert.pem" -fsS -D "$TMP/health.headers" "$HTTPS_URL/health" >/dev/null
grep -iq '^strict-transport-security: max-age=15552000; includeSubDomains' "$TMP/health.headers"

curl --cacert "$TMP/cert.pem" -fsS -D "$TMP/login.headers" -c "$TMP/jar" "$HTTPS_URL/" >"$TMP/login.html"
grep -iq '^set-cookie: naxui_session=[0-9a-f]\{64\}; Path=/; HttpOnly; SameSite=Lax; Secure; Max-Age=1800' "$TMP/login.headers"
grep -q 'id="nax-login-title"' "$TMP/login.html"
CSRF="$(sed -n 's/.*name="csrf_token" value="\([0-9a-f]\{64\}\)".*/\1/p' "$TMP/login.html" | head -1)"
test "${#CSRF}" -eq 64

LOGIN_STATUS="$(curl --cacert "$TMP/cert.pem" -sS -o "$TMP/login.post" -w '%{http_code}' \
    -b "$TMP/jar" -c "$TMP/jar" -D "$TMP/login-post.headers" \
    -H "Origin: $ORIGIN" \
    --data-urlencode 'username=alice' \
    --data-urlencode 'password=correct-horse-battery' \
    --data-urlencode "csrf_token=$CSRF" \
    "$HTTPS_URL/login")"
test "$LOGIN_STATUS" = "303"
grep -iq '^location: /' "$TMP/login-post.headers"
grep -iq '^set-cookie: naxui_session=[0-9a-f]\{64\}; Path=/; HttpOnly; SameSite=Lax; Secure;' "$TMP/login-post.headers"

curl --cacert "$TMP/cert.pem" -fsS -b "$TMP/jar" "$HTTPS_URL/" >"$TMP/app.html"
grep -q 'Signed in as <strong>alice</strong>' "$TMP/app.html"
CSRF="$(sed -n 's/.*name="naxui-csrf-token" content="\([0-9a-f]\{64\}\)".*/\1/p' "$TMP/app.html" | head -1)"
test "${#CSRF}" -eq 64

EVENT_STATUS="$(curl --cacert "$TMP/cert.pem" -sS -o "$TMP/event.html" -w '%{http_code}' \
    -b "$TMP/jar" -H "Origin: $ORIGIN" -H "X-CSRF-Token: $CSRF" \
    --data 'path=0.2.1.0&event=click&value=' "$HTTPS_URL/event")"
test "$EVENT_STATUS" = "200"
grep -q 'count 1' "$TMP/event.html"

CSRF_STATUS="$(curl --cacert "$TMP/cert.pem" -sS -o "$TMP/csrf.body" -w '%{http_code}' \
    -b "$TMP/jar" -H "Origin: $ORIGIN" \
    --data 'path=0.2.1.0&event=click&value=' "$HTTPS_URL/event")"
test "$CSRF_STATUS" = "403"
test "$(cat "$TMP/csrf.body")" = "forbidden: missing CSRF token"

ORIGIN_STATUS="$(curl --cacert "$TMP/cert.pem" -sS -o "$TMP/origin.body" -w '%{http_code}' \
    -b "$TMP/jar" -H "Origin: https://attacker.example" -H "X-CSRF-Token: $CSRF" \
    --data 'path=0.2.1.0&event=click&value=' "$HTTPS_URL/event")"
test "$ORIGIN_STATUS" = "403"
test "$(cat "$TMP/origin.body")" = "forbidden: cross-origin state-changing request"

LOGOUT_STATUS="$(curl --cacert "$TMP/cert.pem" -sS -o /dev/null -w '%{http_code}' \
    -b "$TMP/jar" -c "$TMP/jar" -D "$TMP/logout.headers" \
    -H "Origin: $ORIGIN" --data-urlencode "csrf_token=$CSRF" "$HTTPS_URL/logout")"
test "$LOGOUT_STATUS" = "303"
grep -iq '^set-cookie: naxui_session=[0-9a-f]\{64\}; Path=/; HttpOnly; SameSite=Lax; Secure;' "$TMP/logout.headers"
curl --cacert "$TMP/cert.pem" -fsS -b "$TMP/jar" "$HTTPS_URL/" >"$TMP/logged-out.html"
grep -q 'id="nax-login-title"' "$TMP/logged-out.html"

NAXUI_HTTPS_URL="$HTTPS_URL" node scripts/web-https-e2e.mjs

echo "HTTPS E2E passed. The certificate is self-signed and trusted only via --cacert/ignoreHTTPSErrors in this test; it is not public trust."
