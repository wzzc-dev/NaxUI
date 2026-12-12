# NaxUI Web Backend Threat Model

Status: P0-7 baseline, reviewed against `web/web.n` and
`web/html/html.n` on main `6e97b55`.

## 1. Scope and deployment assumptions

NaxUI's Web target is a server-rendered HTTP application with a small
JavaScript event/patch client, optional PWA assets, and an authenticated mode
that persists users and sessions under a data directory.

The supported production shape is:

- NaxUI listens on loopback by default (`web_bind_addr()` returns
  `127.0.0.1` unless `NAXUI_WEB_BIND_ADDR` is explicitly set).
- TLS is terminated by a reverse proxy. The backend itself speaks HTTP.
- The browser, reverse proxy, and local data directory are outside NaxUI's
  trust boundary; the backend treats every request header, form value and
  asset path as untrusted.
- `NAXUI_WEB_SECURE_COOKIE`/the caller's `secure_cookie` flag is enabled when
  the public origin is HTTPS.

Out of scope for this document: native desktop backends, the WebView typed
bridge (covered by `tests/webview_ipc/bridge_security_test.c`), OS-level file
ACLs (see `docs/security/windows-acl.md`), and third-party dependency CVEs.

## 2. Assets

| Asset | Where it lives | Impact if compromised |
|---|---|---|
| Session token | `naxui_session` cookie; `sessions` map / `sessions.tsv` | Session takeover, state-changing event injection |
| CSRF token | `naxui-csrf-token` meta tag and `X-CSRF-Token` / form field | Cross-origin state change if both cookie and token leak |
| Password hash | `users.tsv` (`PBKDF2-SHA256`, 120000 iterations) | Offline password cracking |
| Rendered DOM | `render_root()` / `page_with_csrf()` output | XSS, data exfiltration, UI spoofing |
| Static assets | allowlisted `assets/`, `examples/`, `packaging/icons/` paths | Path traversal or content-type confusion |
| Server availability | one process, bounded `MAX_SESSIONS = 512` | DoS through session churn or expensive requests |

## 3. Trust boundaries and data flow

```
browser / reverse proxy
        |
        | HTTP request (Host, Origin, Referer, Cookie, body)
        v
  http.server() routes in web/web.n
        |
        +--> request_same_origin() + CSRF check (state-changing POSTs)
        +--> session map guarded by co.mutex
        +--> UI event dispatch -> render_root()/page_with_csrf()
        +--> asset allowlist -> filesystem read
        |
        v
  response headers + escaped HTML + patch payload
```

The security boundary is the HTTP handler. No request string is concatenated
into HTML without going through `html.escape()`; asset paths are normalized by
an allowlist rather than by filesystem canonicalization.

## 4. Threats and current mitigations

### 4.1 Cross-site scripting (XSS)

**Attack:** user-controlled text, tooltip labels, rich-editor runs, Markdown,
or SVG content reaches the DOM as markup.

**Current mitigations:**

- `web/html/html.n` routes text through `escape()` (`&`, `<`, `>`, `"`, `'`)
  and escapes rich-text/newline output before emitting spans.
- `page_with_csrf()` escapes the title and CSRF token before placing them in
  `<title>` and `<meta content="...">`.
- SVG is a bounded, non-executable subset: active elements/attributes,
  external `href`/`src`, entities and DOCTYPE are rejected in `core/svg.n`.
- Markdown is rendered as NaxUI nodes, not raw HTML; the fuzz corpus asserts
  that user text containing `<script>` is escaped.
- The CSP uses `default-src 'self'`, `frame-ancestors 'none'`,
  `base-uri 'none'`, and `form-action 'self'`.

**Residual risk:** the CSP still allows `'unsafe-inline'` for scripts and
styles because the shipped client script and dynamic style block are inline.
An HTML injection that survives escaping would therefore execute. Removing
`unsafe-inline` requires nonce/hash plumbing in `page_with_csrf()` and is a
P1 hardening item, not evidence of an existing injection.

### 4.2 Cross-site request forgery (CSRF)

**Attack:** a third-party page submits a state-changing POST using the
victim's session cookie.

**Current mitigations:**

- `request_same_origin()` validates `Origin` or `Referer` against the request
  authority when present; malformed or cross-origin values are rejected.
- `authorize_post()` / `authorize()` require the per-session CSRF token from
  `X-CSRF-Token` or `csrf_token`, and compare it after validating the session.
- Session cookies are `HttpOnly; SameSite=Lax`, with `Secure` on HTTPS
  deployments.
- Login, logout, reset and event routes all go through the same authorization
  helper.

**Residual risk:** non-browser clients that omit both `Origin` and `Referer`
are allowed to reach the CSRF-token check; this is intentional because they
still need the token. A compromised same-origin script bypasses CSRF by
design.

### 4.3 Session fixation and token handling

**Attack:** an attacker fixes a known session token, or reuses a token after
logout/expiry.

**Current mitigations:**

- Tokens are generated with `TOKEN_BYTES = 32` random bytes and validated as
  hex before lookup.
- Login deletes the pre-auth session and creates a fresh authenticated one;
  logout deletes the session and issues a new anonymous session.
- Sessions expire after `DEFAULT_SESSION_TTL_SECS = 1800` (configurable), and
  the map is capped at `MAX_SESSIONS = 512` with oldest-entry eviction.
- Authenticated sessions are persisted atomically with `0600`/`0700`
  permissions on POSIX (`ensure_private_dir`, `write_private_file`).

**Residual risk:** there is no idle-versus-absolute TTL distinction, no
per-user session limit, and no token rotation on privilege change beyond
login/logout. Add explicit rotation and a per-user cap in P1 session work.

### 4.4 Authentication brute force

**Attack:** repeated guesses against `/login`.

**Current mitigations:**

- PBKDF2-SHA256 with 120000 iterations and per-user random salt.
- Unknown usernames run a decoy PBKDF2 derivation so response timing is not a
  simple username oracle.
- Login errors are generic (`Invalid username or password`).

**Residual risk:** there is no per-IP/per-user rate limit, lockout, or
backoff. A public deployment should add a reverse-proxy rate limit now and a
backend attempt counter in P1.

### 4.5 Path traversal and asset confusion

**Attack:** `/asset?path=../../etc/passwd` or a non-image file with an image
extension.

**Current mitigations:**

- `valid_asset_path()` rejects empty/absolute paths, trailing `/`, any `..`,
  `\`, `:` and NUL, and only allows `assets/`, `examples/` and
  `packaging/icons/` prefixes.
- `asset_content_type()` only serves `.png`, `.jpg` and `.jpeg`; every other
  path returns 404.
- `X-Content-Type-Options: nosniff` is set on every response.

**Residual risk:** the allowlist trusts those directories not to contain
user-uploaded or symlinked content; packaging should keep them read-only.

### 4.6 Header/response splitting and origin confusion

**Current mitigations:**

- Security headers are set centrally in `common_security_headers()`,
  `no_store_headers()` and `web_security_headers()`.
- `Host`, `Origin` and `Referer` parsing is bounded by the authority parser;
  cross-origin or malformed values fail closed.
- `Vary: Cookie` and `Cache-Control: no-store` are applied to session pages.

**Residual risk:** the reverse proxy must not overwrite `Host`/`Origin`
ambiguously, and must terminate TLS consistently with the configured
`expected_scheme`. Add a proxy integration test in P1.

### 4.7 Denial of service

**Current mitigations:**

- `MAX_SESSIONS = 512` bounds the session map; expired entries are purged.
- UI state is per-session and the event path rejects missing paths and
  unauthorized requests before dispatch.
- Asset size is bounded by what the allowlisted files contain; there is no
  request-body limit visible in `web/web.n`, so body-size enforcement depends
  on the HTTP server/runtime.

**Residual risk:** the HTTP runtime's request-body and header limits are not
asserted by this repository. Add an explicit body-size limit and a slowloris
test at the server layer before exposing the backend beyond loopback.

### 4.8 Logging and diagnostics

The native C/Objective-C/Win32 layers now use `native/diagnostics.c` for
levelled logging and best-effort crash reports. Web code continues to use
`println` for startup and bind diagnostics. Logs must never include session
tokens, CSRF tokens or password material; current startup logs only include
paths, addresses and usernames.

## 5. Security invariants worth testing

1. A text node containing `<script>` or `onerror=` never appears unescaped in
   `render_root()` or `page_with_csrf()`.
2. A cross-origin or malformed `Origin`/`Referer` cannot reach a state-changing
   handler, even with a valid CSRF token.
3. Missing/expired session cookies cannot mutate per-session state.
4. `/asset` rejects `..`, absolute paths, backslashes, non-image extensions and
   unknown prefixes.
5. Logout/login always emits a fresh token and deletes the previous session.
6. `MAX_SESSIONS` eviction never leaves the map above the cap.

The deterministic corpus in `tests/fuzz/fuzz.n` covers invariant 1 for
markdown/rich text/HTML and the SVG fail-closed cases. Invariants 2-6 remain
covered by `tests/web/e2e` and should be extended with proxy-level tests.

## 6. Recommended P1 follow-ups

- Remove `'unsafe-inline'` from the CSP by adding per-response nonces/hashes.
- Add login rate limiting and lockout/backoff.
- Add explicit request-body and header size limits in the HTTP server, plus a
  slowloris regression test.
- Add per-user session caps and rotate tokens on privilege changes.
- Add a reverse-proxy integration test for `Host`/`Origin`/TLS termination.
- Run an external XSS/CSRF review against `web/html/html.n` and the JS patch
  client before a public deployment.
