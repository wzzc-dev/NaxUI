# Safe Markdown display evidence

This directory contains the matching-host macOS evidence for the NaxUI safe Markdown display subset. The public screenshot is copied to `docs/screenshots/readme/native-markdown.png`.

## Host and commands

- Host: macOS 26.3 arm64, Apple M4, Metal backend.
- Build:

```sh
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/markdown_smoke" \
  ./scripts/build-native-macos.sh examples/markdown/native.n build-macos/markdown
```

- Real Aqua/Metal smoke:

```sh
NAXUI_SMOKE_BIN="$PWD/build-macos/markdown_smoke" \
  ./tests/smoke/markdown_macos_smoke.sh
```

`NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` runs the same smoke after the Nax test suites. The default CI path does not run Aqua and only checks the build/static markers.

## Result

- Window title: `NaxUI Markdown`
- Present backend: `metal`, `first-frame=1`, device `Apple M4`
- Initial content: `720x954` (requested `720x960`; Aqua clamped the visible frame by 6 px)
- Screenshot: `1440x1972`, `491` colors, PNG SHA-256 `532ae3c3117ecafc55982f8cfa59366b5f09fff99b8ce8116b735f07cbb173fb`
- Accessibility snapshot contains the heading `NaxUI Markdown`
- Close path exited 0 and removed the Cocoa window

Artifacts:

- `initial.png`: full-resolution Cocoa window screenshot
- `initial.stats.txt`: screenshot dimensions, color count, PNG SHA-256, and the intermediate BMP content hash
- `app.log`: window, Metal render, control and accessibility output
- `controls.txt`: deterministic smoke controls
- `summary.txt`: one-line result summary

The transient BMP used by `tests/smoke/macos_bmp_stats.py` remains in `build-macos/smoke/markdown/`; it is not committed because `initial.stats.txt` records the relevant pixel statistics.

## Test counts

- `tests/markdown/markdown.n`: 13/13
- `tests/web/e2e/markdown.spec.js`: 4 tests x Chromium/Firefox/WebKit = 12/12
- `./scripts/test-nax-macos.sh`: 242/242 across all Nax suites
- `./scripts/build-native-macos.sh`: pass

## Platform boundary

The screenshot and interaction evidence above are macOS arm64 Aqua/Metal only. Linux and Windows only provide shared-core tests plus CI ELF/PE/static marker evidence; they do not claim a GUI rendering or native link-activation pass. Native Markdown links are display-only and are not clickable. Web evidence uses Playwright Chromium/Firefox/WebKit; Playwright WebKit is not a real Safari claim. Raw HTML is always text, all text/code/attributes are escaped, and unsafe URL schemes are fail-closed in both parsing and Web serialization.

## Transient infrastructure note

One first launch attempt stalled inside AppKit Writing Tools initialization before NaxUI produced any window/output. The process was terminated and the same binary was retried successfully; the failed attempt is not counted as a pass. All artifacts in this directory come from the successful retry.
