# Web click propagation evidence (2026-12-12)

Real Playwright browser run of the Web click path on `main`:
browser click -> nearest `[data-click]` target -> `POST /event` with the target
path -> `web/web.n::dispatch_form_event` -> `ui.dispatch(root, ui.click(path, 0, 0))`
-> core `capture -> target -> bubble` with `propagation_t.stop()`.

This is browser-side evidence. It does not use the shared-core tests as a
substitute for the browser run.

## Environment

- Host: Ubuntu 24.04.3 LTS, Linux x86_64.
- Node: `v26.13.0`; Playwright: `1.65.2` (`@playwright/test` from `package.json`).
- Pinned Nax: `nax v0.7.4 - release build 2026-12-12`, binary at
  `.toolchain/nax-src/build/nax`.
- Git: branch `main`, HEAD `0fa6e7efedf12d96ab5b1895b71caac0fc8a173d`.
- The repository worktree already had many uncommitted changes; nothing was
  committed or pushed for this evidence.

## Build

Command (exit `0`):

```text
NAXUI_FORCE_REBUILD=1 bash scripts/build-web.sh \
  tests/web_events/web_events.n \
  /tmp/naxui-web-events/build-evidence/web_events
```

The pinned compiler produced no stdout/stderr. The resulting binary was
`14,466,016` bytes and had SHA-256:

```text
080826443a9b4a1ba4e8fdd9c4e1b71a1f5e1b2c0cc6667c2fa83967f4b8a985
```

Raw build metadata and (empty) compiler output: `build-meta.txt`, `build.log`.
The matching runner entry in `scripts/test-web-e2e.sh` is
`tests/web_events/web_events.n:web_events`.

## Browser run

Command (exit `0`):

```text
export LD_LIBRARY_PATH=/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu:/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu/gstreamer-1.0
export GST_PLUGIN_PATH=/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu/gstreamer-1.0
NAXUI_WEB_BIN_DIR=/tmp/naxui-web-events/build-evidence \
NAXUI_WEB_E2E_SKIP_BUILD=1 \
bash scripts/test-web-e2e.sh \
  --project=chromium --project=firefox --project=webkit \
  tests/web/e2e/events.spec.js
```

The runner reused the binary built above (`NAXUI_WEB_E2E_SKIP_BUILD=1`) and
started a real Nax HTTP server for the spec worker; each Playwright project
started without a session cookie, so each engine exercised a fresh session
view. The raw combined stdout/stderr and exit status are in
`script-all-engines.log`; this log is the pre-fix baseline.

Result:

```text
Running 3 tests using 1 worker
  ✓  1 [chromium] ... click propagation: capture target bubble and stop
  ✓  2 [firefox] ... click propagation: capture target bubble and stop
  ✓  3 [webkit] ... click propagation: capture target bubble and stop

  3 passed (9.4s)
exit=0
```

After the fixture gained an explicit blank descendant and the typed-ancestor
contract was verified, the same three-engine run was repeated against a fresh
rebuild. It finished with `3 passed (9.8s)` and exit `0`; the raw log is
`script-all-engines-final.log`, with the final binary size and hash in
`binary-size-final.txt` and `sha256-final.txt`. The intermediate three-engine
rerun is retained in `script-all-engines-after-fix.log`.

The pinned Nax mobile-target blocker also exited successfully before the
Playwright phase. Each browser project had a fresh session; the Nax server
process was shared by the worker but session state was isolated by the
`naxui_session` cookie.

## Browser-observable assertions

The fixture is `tests/web_events/web_events.n`; the spec is
`tests/web/e2e/events.spec.js`. The spec asserts:

- Normal group: browser click on `Normal target` produces
  `normal C=1 T=1 B=1 order=CTB`, in that order.
- Blocked group: browser click on `Blocked target` produces
  `blocked C=1 T=0 B=0 order=C`; the capture callback calls `p.stop()`, so the
  target's `on_click` and the ancestor bubble do not run.
- The target buttons carry `data-click="1"`.
- A capture-only root observer using `on_event_capture` has no `data-click`
  attribute.
- The `/event` POST body path equals the clicked button's `data-path`, and the
  root observer sees the same path during capture. This proves the browser
  selected the target path rather than an ancestor path.

The independent browser observation log is `browser-observations.log`. All three
engines produced the same paths and request bodies:

```text
normal target path=0.5.1.1  normal ancestor path=0.5.1  normal-ancestor data-click=null
blocked target path=0.6.1.0 blocked ancestor path=0.6.1 blocked-ancestor data-click=null
capture-only root path=0     data-click=null
blank descendant click      eventPosts delta=0
POST path=0.5.1.1&event=click&value=
POST path=0.6.1.0&event=click&value=
```

The observed page states were exactly:

```text
normal C=1 T=1 B=1 order=CTB
blocked C=1 T=0 B=0 order=C
observed path=0.5.1.0
observed path=0.6.1.0
```

## WebKit environment note

The first WebKit launch failed before any test ran because the bundled
MiniBrowser could not find `libevent-2.1.so.7` (exit `127`). After unpacking the
missing Ubuntu runtime packages under `/tmp/naxui-webkit-deps`, WebKit then
needed `libgstcodecparsers-1.0.so.0`; the same `/tmp` extraction supplied it.
The retry with `LD_LIBRARY_PATH`/`GST_PLUGIN_PATH` passed.

The exact local-only setup was:

```text
cd /tmp/naxui-webkit-deps
apt-get download libevent-2.1-7t64 \
  libgstreamer-plugins-bad1.0-0:amd64 libavif16:amd64 libyuv0:amd64 \
  gstreamer1.0-plugins-bad:amd64 gstreamer1.0-libav:amd64 \
  libgav1-1:amd64 gstreamer1.0-plugins-ugly:amd64
for deb in *.deb; do dpkg-deb -x "$deb" root; done
export LD_LIBRARY_PATH=/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu:/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu/gstreamer-1.0
export GST_PLUGIN_PATH=/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu/gstreamer-1.0
```

The raw failure output is in `initial-webkit-missing-lib.log` and
`webkit-missing-gst-plugin.log`; the successful single-engine retry is
`webkit-after-local-deps.log`. The packages were downloaded and unpacked into
`/tmp` only; no system package was installed and no repository file was
modified for this workaround.

## Typed ancestor contract

The earlier build used for the first observation exposed a stale
`data-click="1"` on typed capture/bubble ancestors. The final tree only emits
`data-click` for real click targets (`clicks`, `selects`, row clicks and tree
items); typed `on_click_capture`/`on_click_bubble` observers remain passive.
`tests/events/events.n` asserts this, and the browser run adds the stronger
behavioural check: clicking the non-clickable `blank descendant` inside a
typed capture/bubble ancestor produces no `/event` POST. The final
`browser-observations.log` records `normalAncestorDataClick=null`,
`blockedAncestorDataClick=null` and `blankClickEventPosts=0` for Chromium,
Firefox and WebKit. The additional post-fix probe is in
`browser-observations-after-fix.log`; it also confirms that clicking the
blank descendant does not add a second `/event` POST.

## Files

- `script-all-engines.log`: pre-fix three-engine baseline output and exit status.
- `script-all-engines-after-fix.log`: three-engine rerun with the blank
  descendant and typed-ancestor contract.
- `script-all-engines-final.log`, `exit-status-final.txt`: final three-engine
  rerun against the committed source tree.
- `browser-observations.log`: final browser-observed DOM attributes, states,
  blank-click result, and POST bodies for Chromium, Firefox, and WebKit.
- `browser-observations-after-fix.log`: independent post-fix probe with
  attribute, state, blank-click, and POST observations for all three engines.
- `sha256-final.txt`, `binary-size-final.txt`, `build-final.log`: final rebuilt
  binary identity.
- `build-meta.txt`, `build.log`: pinned compiler command, version, HEAD, exit
  code, binary hash, and compiler output.
- `initial-webkit-missing-lib.log`, `webkit-missing-gst-plugin.log`,
  `webkit-after-local-deps.log`: WebKit environment blocker and successful retry.
- `screenshots/`: Chromium, Firefox, and WebKit screenshots after both clicks.

## Scope

This evidence covers the real Playwright-bundled Chromium, Firefox, and WebKit
engines against the Web server target on this Linux host. It does not cover
real Chrome/Edge channels, native GTK/X11 propagation (covered separately by
`docs/evidence/linux-event-propagation-20261212/`), or mobile targets. The
typed capture-only `data-click` result above comes from the final rebuilt
binary, not the earlier stale observation. The screenshots are the final
three-engine artifacts copied from `test-results/screenshots/`.
