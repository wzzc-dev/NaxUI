# macOS WKWebView typed-IPC evidence

This directory is the matching-host evidence for the macOS arm64
Cocoa/WKWebView carrier. It was produced on macOS 26.3 (build 25D125) on
2026-12-09 from branch `wzzc-dev/naxui-webview-ipc`.

## Reproduction

Run the real-window smoke with the evidence directory as the artifact root:

```sh
NAXUI_WEBVIEW_SMOKE_ARTIFACT_DIR="$PWD/docs/evidence/webview-ipc/macos" \
  ./tests/smoke/webview_smoke_macos.sh --require
```

The script compiles `webview/macos.m` and the shared `webview/bridge.c`, starts
an HTTP fixture and a real visible `NSWindow`, waits for `pump`/`ready`,
captures the window with `screencapture`, and asserts the typed and legacy
markers before allowing a clean destroy. `--require` makes an unavailable Aqua
session or missing screenshot permission a failure rather than a silent skip.

## What passed

The smoke summary was `SUMMARY PASS` for:

- a real Cocoa window containing WKWebView and a non-empty 1120x1024 PNG;
- legacy `window.naxui.post` / `naxui-message` / `eval` / `poll` / `pump`
  compatibility;
- typed request/response, stable ids, host callbacks, page-to-native and
  native-to-page events, subscribe/unsubscribe;
- origin allow/deny, malformed `javascript:` denial, `target=_blank` denial,
  and a later allowlisted navigation;
- camera allow, microphone deny, and absent-policy deny;
- custom `naxui:` protocol serve and missing-file denial;
- `print.pdf` output with a valid `%PDF-` header;
- download allow, origin denial, size limit, cancellation, and no leftover
  destination for rejected/cancelled downloads;
- dropped-file allow, outside-root denial, symlink denial, and explicit
  `bridge.error` `PATH_REJECTED` delivery.

The observed screenshot stats are in `webview-runtime.stats.txt`; the PDF,
download bytes, dropped-file fixtures, protocol fixture, HTTP log and app log
are retained here. Build-only executables and the derived BMP were pruned
after validation.

## Exact limits

- This proves the macOS arm64 GUI path only. It does not prove Windows
  WebView2 or Linux GTK3/WebKitGTK GUI behavior.
- The bridge is shared static C and the generated client is reproducible from
  `webview/schema.json`; both are covered by focused tests in CI.
- The page boundary is 64 KiB (`65536` bytes), with 64-entry bounded native
  and page event queues, at most 256 pending request records, and 32
  subscriptions per side. Queue overflow drops the oldest queued message and
  records a dropped counter; callers must still use request timeouts.
- Policy roots must be absolute. Downloads/print use safe filenames; drop and
  protocol paths must resolve inside an existing approved root. Symlinks are
  resolved and rejected when they escape.
- `print.dialog` is interactive and is not invoked by this automated smoke, so
  it is compile/API evidence only; `print.pdf` is the runtime-verified path.
- The smoke uses the system WKWebView and a local HTTP fixture. It is not a
  Safari matrix, a GPU/WebView compositor test, or a claim about future macOS
  versions.
