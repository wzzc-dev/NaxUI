# NaxUI

[![linux](https://github.com/wzzc-dev/NaxUI/actions/workflows/linux.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/linux.yml)
[![macos](https://github.com/wzzc-dev/NaxUI/actions/workflows/macos.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/macos.yml)
[![windows](https://github.com/wzzc-dev/NaxUI/actions/workflows/windows.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/windows.yml)
[![web](https://github.com/wzzc-dev/NaxUI/actions/workflows/web.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/web.yml)

[English](README.en.md) · [简体中文](README.md)

NaxUI is a declarative native UI framework for [Nax](https://github.com/naxlang/nax) that also ships Web and WebView targets. It is not a line-by-line translation of an external UI toolkit into Nax bindings: it uses Nax value semantics, type-first syntax, `struct`/`union`/`interface`/generics and C FFI to define a composable node tree, a two-phase layout, an event model and a paint contract, while platform shims own windows, input methods, GPU presentation, accessibility and the WebView carrier.

The current `package.toml` version is **0.2.6**. The repository contains the Nax core library, Linux/Windows/macOS native window backends, Web and WebView carriers, headless/GPU/portable targets, runnable examples, runtime smoke scripts and CI workflows for four platforms.

The default visual baseline is an Astryx-inspired dark token set: canvas/surface/recess/popover tiers, text/border/overlay states, brand/success/warning/danger, control heights, radii, type scale and motion durations all live in `astryx_tokens_t` in `core/core.n`. The existing `theme_t` is only a compatibility projection of those tokens; `ui.set_theme()`, `ui.astryx_light_theme()` and `ui.reset_theme()` switch or restore the default theme.

## Quick start

Get a native window and an offscreen screenshot working in five minutes. The repository pins the Nax toolchain version, so no global Nax install is needed.

Prerequisites: macOS arm64 needs Xcode, CMake and `brew install cmake libuv`; Linux x86_64 needs the GTK3 development packages and CMake; Windows x86_64 builds in an MSYS2 UCRT64 shell.

```bash
# 1. Fetch the pinned toolchain and self-check
./scripts/bootstrap-nax.sh
./scripts/test-nax-macos.sh          # Linux: ./scripts/test-nax.sh   Windows: .\scripts\test-nax.ps1

# 2. Build and run the showcase native window
./scripts/build-native-macos.sh examples/showcase/showcase.n build-macos/showcase
./build-macos/showcase

# 3. Render a PNG without opening a window (works over CI / SSH)
./build-macos/showcase --snapshot docs/screenshots/readme/native-showcase.png

# 4. Responsive self-check: any child box that escapes its parent at a narrow width exits non-zero
./build-macos/showcase --layout-check
./build-macos/showcase --describe --width 620 --height 420   # prints the layout JSON
```

On Linux use `./scripts/build-native.sh`, on Windows use `.\scripts\build-native.ps1`; Web targets, WebView and packaging are covered in [Build and run](#build-and-run).

To start a new project directly, use the developer CLI:

```bash
naxui-cli init hello-naxui
cd hello-naxui && naxui-cli dev
naxui-cli screenshot --out ui.png        # render a PNG without opening a window
naxui-cli agent validate                  # responsive layout check
```

See [Developer CLI](#developer-cli-naxui-cli) for details.

## Contents

- [Quick start](#quick-start)
- [Overview](#overview)
- [Screenshots](#screenshots)
- [Core concepts](#core-concepts)
- [Core capabilities](#core-capabilities)
- [Platform support](#platform-support)
- [Build and run](#build-and-run)
- [Developer CLI (`naxui-cli`)](#developer-cli-naxui-cli)
- [Tests and CI](#tests-and-ci)
- [Accessibility and known limitations](#accessibility-and-known-limitations)
- [Repository layout](#repository-layout)
- [Contributing and license](#contributing-and-license)

## Overview

NaxUI keeps UI code in Nax value semantics: a view function returns a complete `node_t` tree, every chained modifier returns a new value, and no long-lived reference tree is maintained. When an event arrives, the caller updates a `signal` or other state, the view function runs again, the core re-runs layout, and the result goes to the backend through the `canvas_t` interface. That loop is simple, predictable, and easy to test and reuse across backends.

In 0.2.x, NaxUI covers the following runtime shapes at once:

- **Native**: Linux uses GTK3 + `GtkGLArea` (X11 and Wayland share the window path), and keeps X11 + EGL/GLES2 and X11 + Cairo fallbacks; Windows uses Win32 + D3D11/DXGI flip-model with a GDI/DIB fallback, and text prefers DirectWrite/D2D color glyphs, falling back to GDI only when initialization or drawing fails. macOS arm64 uses Cocoa + Metal present, plain text goes through CoreText per-glyph R8 atlases plus GPU textured quads, and emoji runs that CoreText marks as color glyphs use a separate RGBA premultiplied Metal texture cache; the R8 atlas stays alpha-only. Non-text primitives are still produced by CoreGraphics software framebuffers, with forced or automatic CoreGraphics/CoreText fallback. SVG rasterizes through CoreGraphics `CGPath` on macOS and fails closed explicitly on Linux/Windows native. The Linux GTK3/Pango/Cairo native text path keeps color when fontconfig finds a real color emoji font and exposes `color`/`fallback`/`monochrome`/`unavailable` through `native.color_emoji_state()`.
- **Overlay primitives**: the same value-semantic tree provides layers, modal/dialog, anchored popovers and a toast stack; they share paint order, viewport clipping, topmost hit testing, focus constraints and Escape/outside dismissal semantics.
- **Desktop services**: `naxui.desktop` gives native apps a value-semantic menu model, context menus, file/message dialogs, notifications and global hotkeys; unsupported platforms or missing identity/permission return explicit blockers instead of silently succeeding.
- **Web**: the same node tree is serialized to HTML, served by Nax `std/http`, and browser events `POST` back to the server, which re-runs the view; SVG output is real inline `<svg>` built from the restricted parse result; sessions, CSRF, authentication, persistence and TLS termination are supported.
- **WebView**: the in-repo native WebView adapters use GTK3/WebKitGTK 4.1, Win32/WebView2 and Cocoa/WKWebView respectively, and share a bidirectional message API.
- **Auxiliary targets**: `headless` prints the node tree and layout boxes, `gpu` provides EGL/GLES2 offscreen snapshots, and `portable` keeps the `nu_*` ABI scaffold without a desktop runtime.

## Screenshots

The default visual baseline is the Astryx dark tokens in `core/core.n`; every screenshot below comes from a real build and run of the repository's own examples.

<table>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-showcase.png"><img src="docs/screenshots/readme/native-showcase.png" alt="NaxUI Showcase native screenshot" width="100%"></a><br>
      <sub><a href="examples/showcase/showcase.n"><code>examples/showcase/showcase.n</code></a>: Astryx dark default theme, buttons/forms, grid/wrap/scroll and token/code cards.</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/web/playwright-chromium-counter.png"><img src="docs/screenshots/web/playwright-chromium-counter.png" alt="NaxUI Web Counter screenshot" width="100%"></a><br>
      <sub><a href="examples/web_counter/web_counter.n"><code>examples/web_counter/web_counter.n</code></a>: server-rendered counter with controlled per-key input.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-overlays-stack.png"><img src="docs/screenshots/readme/native-overlays-stack.png" alt="NaxUI Overlays native screenshot" width="100%"></a><br>
      <sub><a href="examples/overlays/overlays.n"><code>examples/overlays/overlays.n</code></a>: pinned layer, collision popover and toast stack in a real macOS Aqua/Metal window.</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/web/playwright-chromium-widgets.png"><img src="docs/screenshots/web/playwright-chromium-widgets.png" alt="NaxUI Widgets Web screenshot" width="100%"></a><br>
      <sub><a href="examples/widgets_web/widgets_web.n"><code>examples/widgets_web/widgets_web.n</code></a>: semantic tabs from the same tree, a real table and a scrolling virtual list.</sub>
    </td>
  </tr>
</table>

The full gallery (32 evidence images covering native/web per platform, overlays, control breadth, SVG, rich text, markdown, emoji and more) is in [`docs/screenshots/README.md`](docs/screenshots/README.md).

Regenerate the showcase screenshot (always write into `docs/screenshots/readme/`, never into the repository root):

```bash
# Linux x86_64
./scripts/build-native.sh examples/showcase/showcase.n ./build/showcase
./build/showcase --snapshot docs/screenshots/readme/native-showcase.png

# macOS arm64
./scripts/build-native-macos.sh examples/showcase/showcase.n build-macos/showcase
./build-macos/showcase --snapshot docs/screenshots/readme/native-showcase.png
```

## Core concepts

### Value-semantic node tree

`node_t` is an ordinary Nax `struct` whose children are a `[node_t]` array. APIs like `ui.column()`, `ui.button()`, `.pad()` and `.gap()` return new node values; a view function returns a complete tree on every call and Nax GC reclaims the old one. State shared across renders uses `ref<signal_t<T>>`, and signal subscriptions are synchronous closures.

### Immediate-mode render loop

One interaction follows this path:

1. an event (click, input, checkbox/switch change, select/range/toggle, scroll, pointer lifecycle, wheel, focus/blur) arrives as an `event_t` union;
2. the event closure updates a signal or a plain value;
3. the view function runs again and produces a new `node_t` tree;
4. the core runs `measure`/`arrange` and produces a `box_t` layout tree;
5. the backend paints through the `canvas_t` interface.

The core keeps no tree diff; input focus, caret and selection are restored through stable index paths. `node_t.path`, signal subscriptions and `canvas_t` are the insertion points for future partial repaint and backend extensions; animation v1 stores tween parameters on `node_t` and lets native paint or Web CSS resolve them against the current clock.

### Event model

`event_t` covers click, input, form changes, scroll, `pointer_down`/`pointer_up`/`pointer_cancel`, `wheel` and `focus`/`blur`. `dispatch` runs capture → target → bubble over stable paths. Pointer lifecycle uses a value-semantic `pointer_capture_t`; `dispatch_pointer` routes matching pointer-id move/up/cancel events back to the press target, and empty paths, competing pointers and stale paths fail closed. Native mouse press establishes capture, drag/release returns to the press target, and window focus loss emits `pointer_cancel`; wheel events dispatch by hit path before the scroll chain, and focus changes run blur(old) → focus(new). Web maps real DOM events through `data-pointer-down/up/cancel`, `data-wheel` and `data-focus`/`data-blur` markers; HTTP has no cross-request state, so Web pointer capture is browser-side best effort only. Touch reuses `PointerEvent` but currently tracks only the latest press target.

### Backend contract and layout

`canvas_t` in `core/paint.n` has thirteen primitives: `clear`, `rect`, `stroke`, `line`, `text`, `image`, `svg`, `push_clip`, `pop_clip`, `push_transform`, `pop_transform`, `push_affine` and `pop_affine`. The native, GPU, headless and Web serialization layers all work from the same layout result.

Layout is a deterministic two-phase recursion: `measure` computes natural sizes and clamps them by min/max, `arrange` accumulates main-axis sizes and `gap`, then distributes `grow`/`shrink` weights. The current implementation supports column/row, `basis`, row wrap, fixed-column grid, aspect, absolute, sibling z-index, four-edge sticky, vertical/horizontal/both-axis scroll containers, per-axis nested wheel/keyboard scroll chains, clipping and scroll hit testing; layout constraints are translated into Web inline CSS in the same pass. The native path injects real text advance and ascent/descent before layout, Web/headless keep deterministic text width estimation, and baseline is only enabled when real metrics are available.

### Responsive layout and resize

On window resize the engine only **re-runs `measure`/`arrange` on the existing node tree** (`relayout_window` in `native/native.n`); it does not re-evaluate view functions. Responsiveness therefore comes only from layout primitives, and a `view()` function cannot read the window width to pick a breakpoint: view functions do not run again during resize.

Rules you can rely on:

- Use `.stretch()`, not `.fill()`, for "fill the width" inside a row/column. `fill` makes `measure` return the whole available width immediately, so adding other fixed-width children in the same row pushes the row out of the window; `stretch` only stretches the final box and keeps the natural width at content size.
- Use `.wrap()` for rows that must stay side by side; give every item in the row both `.shrink(1)` and `.min_w(...)` so narrow windows compress first and wrap only when needed.
- Fixed-width cards (`.w(340)` and similar) also need `.shrink(1).min_w(...)`, otherwise they overflow the window's right edge on narrow windows.
- Children whose natural width always equals the available width, such as progress bars, need a base width on their container (`.w(520).grow(1).shrink(1).min_w(280)`) instead of relying on content natural width.
- Only the root node uses `.fill()`; it fills the whole window.

Self-check and evidence: `native` exposes three public entry points, so any app can be driven by CI and agents by adding one line each in `main`, without opening a window:

| Entry point | Command line | Effect |
| --- | --- | --- |
| `native.layout_check_main(view, height, [int] widths)` | `--layout-check` | Lays out offscreen at every width; any child box escaping its parent prints the path and exits 1 |
| `native.describe_main(view, default_w, default_h)` | `--describe [--width] [--height]` | Prints layout JSON as `{"width","height","root":{kind,x,y,w,h,text,children}}` |
| `native.snapshot_main(view, default_w, default_h)` | `--snapshot <path> [--width] [--height]` | Renders a PNG offscreen without opening a window; works over SSH/CI |

`examples/showcase/showcase.n` uses `layout_check_main(view, 700, [420,520,620,700,800,1000,1280])` to cover 7 widths; `.github/workflows/macos.yml` runs `--layout-check`, `--describe` and `--snapshot` in CI and asserts the 620×420 PNG size, plus a single-line nav, both cards on one row, and a root box that fits the viewport at 960×1140 (the README hero shot).

### Typical call chain

```text
view() -> node_t -> measure/arrange -> box_t -> canvas_t -> native / gpu / headless / web
                                                          \
                                                           web.html -> browser
```

## Core capabilities

The full capability list, API details and verification methods are in [`docs/capabilities.md`](docs/capabilities.md). Summary:

| Area | Capabilities |
| --- | --- |
| Node tree and layout | value-semantic `node_t` tree, chained modifiers, `signal<T>`, two-phase layout, column/row, `grow`/`shrink`/`basis`, `min_*`/`max_*`, wrap, grid, clipping and hit testing |
| Direction and transforms | RTL logical properties, restricted transform, transition, reduced-motion |
| Layout primitives | sibling z-index, four-edge sticky, horizontal and both-axis scrolling, baseline alignment, custom scrollbars |
| Text | rich text runs, editable rich text (controlled caret/selection/style switching), a safe Markdown display subset, color emoji and missing-glyph fallback |
| Controls | form and interactive controls (radio/switch/slider/select/tree/input), control breadth wave 1 (accordion/avatar/badge/breadcrumbs/segmented/stepper/rating/skeleton) |
| Overlays | layer, modal/dialog, anchored popover, toast stack; shared paint order, viewport clipping, topmost hit testing, focus constraints and Escape/outside dismissal |
| Desktop | multi-window native windows, menus/dialogs/notifications/global hotkeys, shell services, app lifecycle (single instance, `.naxdoc` documents, quit-cancel, relaunch, Dock menu) |
| Carriers | Native (Linux GTK3 / Windows Win32 / macOS Cocoa+Metal), Web (server-side HTML + ARIA), WebView (WebKitGTK/WebView2/WKWebView), headless, GPU, portable |
| Toolchain | pinned Nax toolchain, developer CLI, native packaging and signing, POSIX runtime updater |

Runnable examples live in [`examples/`](examples/) and cover counter, todo, showcase, widgets, form_widgets, rich_text, rich_editor, markdown, overlays, tooltip, svg and visuals.

## Platform support

The full backend matrix, input-method/accessibility capabilities and per-platform evidence boundaries are in [`docs/platform-support.md`](docs/platform-support.md). Summary:

| Platform | Native window / rendering | Verified scope |
| --- | --- | --- |
| **Linux x86_64** | GTK3 + `GtkGLArea` (X11/Wayland), X11 + EGL/GLES2 and Cairo fallbacks | Xvfb/X11, nested Wayland, real IBus, AT-SPI, Orca speech; no hardware GPU or native SVG evidence |
| **Windows x86_64** | Win32 + D3D11/DXGI flip-model, DirectWrite/D2D text, GDI fallback | Windows 11 real window, IMM32, UIA; no claim of native SVG or D3D11 GUI text |
| **macOS arm64** | Cocoa + Metal present, CoreText R8 glyph atlas, CoreGraphics primitives and SVG | real Aqua window, IME, control-level VoiceOver re-test; Safari/Web VoiceOver not covered |
| **Web / mobile PWA** | Nax `std/http` server-side HTML, semantic ARIA, inline SVG | Playwright Chromium/Firefox/WebKit; WebKit is not real Safari |
| **iOS / Android native** | none | **blocked**: the pinned Nax has no mobile target, runtime or platform backend |

**Evidence notes**: Linux verification happens in an Ubuntu 24.04 container or host with the `llvmpipe` EGL renderer, so it is not hardware GPU evidence; Windows CI runs in a desktop-less service session; macOS on-screen, screenshot and input evidence comes from a matching macOS 26.3 arm64 host, and `macos.yml` only covers builds, protocols, the three offscreen showcase entries and headless checks.

## Build and run

### Pinned Nax toolchain

All commands below run from the checkout root by default. Linux/macOS use:

```bash
./scripts/bootstrap-nax.sh
.toolchain/nax-src/build/nax --version
```

The script pins Nax to `weekly.2026.50` (commit `f19737caacc3a7aa270a74ae79ff0cd67fe79bce`) and verifies the tarball SHA-256 before unpacking and building. It applies two downstream patches: [`scripts/patches/nax-float-constant-key.patch`](scripts/patches/nax-float-constant-key.patch) fixes the 32-bit Windows `long` truncating float-literal bit patterns in the dedup key, and [`scripts/patches/nax-windows-rename-replace.patch`](scripts/patches/nax-windows-rename-replace.patch) makes Windows atomic saves use `MoveFileExW` with `MOVEFILE_REPLACE_EXISTING` and map Win32 failures to errno. Linux x86_64 and macOS arm64 use different toolchain branches of the same bootstrap script; other hosts fail with an explicit error. `NAX_TOOLCHAIN_DIR` changes the cache location, and `NAX_ROOT`/`NAX_BIN` can point at an existing compiler.

Windows uses `scripts/bootstrap-nax.ps1`, which can also download a matching Zig:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\bootstrap-nax.ps1 -InstallZig
```

### Linux x86_64

CI dependencies on Ubuntu 24.04 can be installed with:

```bash
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  build-essential cmake curl tar patch xvfb weston dbus-daemon \
  libpng-dev libwebkit2gtk-4.1-0 \
  libx11-dev libxcb1-dev libx11-xcb1 \
  libgtk-3-0t64 libcairo2 libgl1 libglx-mesa0 libgl1-mesa-dri \
  libegl1 libegl-mesa0 libgles2 \
  libpango-1.0-0 libpangocairo-1.0-0 fonts-noto-cjk \
  libgtk-3-dev libatk1.0-dev libatk-bridge2.0-0t64 \
  at-spi2-core libatspi2.0-0t64 python3-pyatspi python3-gi \
  gir1.2-atspi-2.0 ibus ibus-libpinyin ibus-gtk3 xdotool jq iso-codes
```

Core tests and the native counter:

```bash
./scripts/bootstrap-nax.sh
./scripts/test-nax.sh
./scripts/build-native.sh
./native_counter

./scripts/build-native.sh examples/widgets/widgets.n ./widgets
./widgets

./scripts/build-native.sh examples/form_widgets/form_widgets.n ./form_widgets
./form_widgets
```

Theme, animation and image examples:

```bash
./scripts/build-native.sh examples/visuals/visuals.n ./visuals
./visuals
./visuals --snapshot docs/screenshots/visuals/native-light.png --theme light --time 1350
./visuals --snapshot docs/screenshots/visuals/native-dark.png --theme dark --time 1350
```

Showcase native window and offscreen screenshot:

```bash
./scripts/build-native.sh examples/showcase/showcase.n ./showcase
./showcase
./showcase --snapshot docs/screenshots/readme/native-showcase.png
```

The Todo native entry reuses `examples/todo/todo_core.n`:

```bash
./scripts/build-native.sh examples/todo/native.n todo_native
./todo_native
```

Without a physical display, use the Xvfb native smoke to verify window resize, expose and a non-empty framebuffer instead of substituting "it compiles" for window verification:

```bash
./tests/smoke/native_smoke.sh
```

`NAXUI_NATIVE` forces a native backend:

```bash
NAXUI_NATIVE=gtk ./native_counter
NAXUI_NATIVE=gl ./native_counter
NAXUI_NATIVE=cairo ./native_counter
```

### macOS arm64

The macOS target only supports Apple Silicon (`Darwin arm64`); the pinned Nax internal Darwin linker rejects non-arm64 output. It needs Xcode, CMake and Homebrew libuv:

```bash
brew install cmake libuv
./scripts/bootstrap-nax.sh
./scripts/test-nax-macos.sh
./scripts/build-native-macos.sh
./build-macos/run/native_counter

./scripts/build-native-macos.sh examples/widgets/widgets.n build-macos/widgets
./build-macos/widgets

./scripts/build-native-macos.sh examples/form_widgets/form_widgets.n build-macos/form_widgets
./build-macos/form_widgets
```

Theme, animation and image examples:

```bash
./scripts/build-native-macos.sh examples/visuals/visuals.n build-macos/visuals
./build-macos/visuals
./build-macos/visuals --snapshot docs/screenshots/visuals/native-light.png --theme light --time 1350
./build-macos/visuals --snapshot docs/screenshots/visuals/native-dark.png --theme dark --time 1350
```

Showcase native window and offscreen screenshot:

```bash
./scripts/build-native-macos.sh examples/showcase/showcase.n build-macos/showcase
./build-macos/showcase
./build-macos/showcase --snapshot docs/screenshots/readme/native-showcase.png
```

The layout-primitive example runs in a real Aqua/Metal window and prints layout boxes and metrics evidence:

```bash
./scripts/build-native-macos.sh examples/layout_primitives/layout_primitives.n build-macos/layout_maturity
./build-macos/layout_maturity
```

The restricted SVG example ships a window, a canonical geometry dump and an offscreen snapshot; the real Aqua raster evidence is captured by a separate smoke:

```bash
./scripts/build-native-macos.sh examples/svg/svg.n build-macos/svg
./build-macos/svg
./build-macos/svg --dump > build-macos/native-svg-geometry.log
./build-macos/svg --snapshot build-macos/native-svg-snapshot.png

NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/svg_smoke" \
  ./scripts/build-native-macos.sh \
  examples/svg/svg.n build-macos/svg
NAXUI_SMOKE_BIN="$PWD/build-macos/svg_smoke" \
  ./tests/smoke/svg_macos_smoke.sh
```

The smoke writes `docs/screenshots/readme/native-svg.png`, `build-macos/native-svg-aqua.png`, `build-macos/native-svg-geometry.log` and `build-macos/native-svg-raster.log`, and verifies three `role=img` SVG nodes have positive sizes plus a non-flat Aqua raster with 24+ colors. `NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` runs the same SVG smoke after the form widgets smoke; it is off by default so hosted CI does not fail without Aqua/screen-recording permission.

The Todo native entry reuses `examples/todo/todo_core.n`:

```bash
./scripts/build-native-macos.sh examples/todo/native.n build-macos/todo_native
./build-macos/todo_native
```

![NaxUI Todo native window](docs/screenshots/readme/native-todo.png)

Headless snapshots, the deterministic protocols and the real Aqua smoke:

```bash
mkdir -p build-macos/snapshot-run
(cd build-macos/snapshot-run && ../macos_snapshot)

mkdir -p build-macos/protocol-run
(cd build-macos/protocol-run && ../macos_protocols)

./tests/smoke/macos_smoke.sh
```

`macos_smoke.sh` needs the current user's Aqua session plus Screen Recording and Automation/Accessibility permissions; it verifies Metal first-frame, real window screenshot, click, IME, keyboard, resize, forced CoreGraphics fallback and close. CI does not run that GUI path.

Real-window evidence for the second wave of form controls is driven by a separate smoke covering radio roving focus, switch, continuous slider drag/keys, plain/searchable/multi select and tree keyboard/expansion:

```bash
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/form_widgets_smoke" \
  ./scripts/build-native-macos.sh \
  examples/form_widgets/form_widgets.n build-macos/form_widgets

NAXUI_SMOKE_BIN="$PWD/build-macos/form_widgets_smoke" \
  ./tests/smoke/form_widgets_macos_smoke.sh
```

Screenshots, BMP stats, window control and the app log are written to `build-macos/smoke/form_widgets/` (`initial.png`, `after-radio.png`, `after-radio-keys.png`, `after-switch.png`, `after-slider-drag.png`, `after-slider-keys.png`, `after-select-open.png`, `after-select.png`, `after-search-open.png`, `after-search-filter.png`, `after-search-select.png`, `after-search-no-match.png`, `after-search-backspace.png`, `after-multi-open.png`, `after-multi-toggle.png`, `after-multi-reopen.png`, `after-tree-select.png`, `after-tree-collapse.png`, `after-tree-expanded.png`). `NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` builds and runs this smoke automatically after the Nax tests; it is off by default so hosted CI does not fail without Aqua permission.

Native evidence for rich text runs uses the same real Cocoa/Metal path:

```bash
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/rich_text_smoke" \
  ./scripts/build-native-macos.sh \
  examples/rich_text/native.n build-macos/rich_text

NAXUI_SMOKE_BIN="$PWD/build-macos/rich_text_smoke" \
  ./tests/smoke/rich_text_macos_smoke.sh

./scripts/build-web.sh examples/rich_text/rich_text.n build-web/rich_text
./build-web/rich_text 8098
```

The real window screenshot is saved as [`docs/screenshots/readme/native-rich-text.png`](docs/screenshots/readme/native-rich-text.png); PNG/BMP stats, controls and the app log go to `build-macos/smoke/rich_text/`. The Web entry serves `http://127.0.0.1:8098/`, and the matching fixture is checked by `tests/web/e2e/rich-text.spec.js` in Chromium/Firefox/WebKit.

The editable rich editor uses the same real Cocoa/Metal and Web paths:

```bash
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/rich_editor_smoke" \
  ./scripts/build-native-macos.sh \
  examples/rich_editor/native.n build-macos/rich_editor

NAXUI_SMOKE_BIN="$PWD/build-macos/rich_editor_smoke" \
  ./tests/smoke/rich_editor_macos_smoke.sh

./scripts/build-web.sh examples/rich_editor/rich_editor.n build-web/rich_editor
./build-web/rich_editor 8099
```

The real window screenshot is saved as [`docs/screenshots/readme/native-rich-editor.png`](docs/screenshots/readme/native-rich-editor.png), and PNG/BMP stats, controls and the app log go to `build-macos/smoke/rich_editor/`. `NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` builds and runs this smoke as well; it is off by default so hosted CI does not fail without Aqua permission. The Web entry serves `http://127.0.0.1:8099/`, and the matching fixture is checked by `tests/web/e2e/rich-editor.spec.js` in Chromium/Firefox/WebKit.

### Windows x86_64

The host needs MSYS2 UCRT64, Zig 0.14.1 and PowerShell. Example MSYS2 install:

```powershell
winget install --id MSYS2.MSYS2 -e
# in the MSYS2 UCRT64 shell:
pacman -S --needed `
  mingw-w64-ucrt-x86_64-gcc mingw-w64-ucrt-x86_64-binutils `
  mingw-w64-ucrt-x86_64-cmake mingw-w64-ucrt-x86_64-ninja git tar curl
```

Then run from the checkout root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\bootstrap-nax.ps1 -InstallZig
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\test-nax.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\build-native.ps1
build-win\native_counter.exe
```

Desktop-less snapshot smoke (the CI path):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\native_smoke.ps1
```

Real desktop windows, D3D11, IME, MSAA and UIA verification need Console Session 1:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\native_smoke.ps1 `
  -Interactive -RequireD3D -RequireUIA
```

### Web target

Linux/macOS use `scripts/build-web.sh`, Windows uses `scripts/build-web.ps1`. The default source is `examples/web_counter/web_counter.n` and the default output is `web_counter` (`build-win\web\web_counter.exe` on Windows):

```bash
./scripts/build-web.sh
./web_counter
# open http://127.0.0.1:8080
```

Build other examples and pick a port:

```bash
./scripts/build-web.sh examples/todo/todo.n todo
./todo 8081

./scripts/build-web.sh examples/widgets_web/widgets_web.n widgets_web
./widgets_web 8096

./scripts/build-web.sh examples/visuals/web/web.n visuals_web
./visuals_web 8097
# open http://127.0.0.1:8097
```

`examples/todo/todo.n` is the Web entry and shares state, views and event handling with [`examples/todo/native.n`](examples/todo/native.n) through [`examples/todo/todo_core.n`](examples/todo/todo_core.n).

Windows example:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\build-web.ps1 `
  -Source examples/web_counter/web_counter.n `
  -Output build-win/web/web_counter.exe
build-win\web\web_counter.exe
```

Browser E2E needs Node 20+ (CI uses Node 22) and the pinned Playwright 1.65.2:

```bash
npm ci
npx playwright install chromium firefox webkit
# Linux WebKit also needs host media/event libraries:
sudo npx playwright install-deps webkit
./scripts/test-web-e2e.sh
```

#### Mobile Web / PWA

The Web target is the only mobile/PWA carrier today; it is not a native iOS/Android backend. The mobile
shell reuses the same Nax node tree and server-side HTML directly, and keeps the original layout at
desktop sizes:

- the viewport is fixed to `width=device-width, initial-scale=1, viewport-fit=cover`; body padding uses
  `env(safe-area-inset-*)` with `max(16px, ...)`/`max(32px, ...)`, and `min-height` keeps both `100vh` and
  a `100dvh` fallback;
- under `max-width:480px` or `pointer:coarse`, the hit height of buttons, tabs, inputs, checkboxes, switches,
  radios, sliders, tree rows and the login button is at least 44 px; the minimum width of buttons/tabs is also
  44 px. The narrow `390×844` viewport asserts `scrollWidth <= innerWidth + 1`, so neither the root node nor
  the input box escapes the viewport;
- Playwright's three engines use `hasTouch: true` to run real `page.touchscreen.tap()`; Chromium additionally
  drags the scroll container through a CDP touch sequence and asserts that `scroll-total` updates with touch
  scrolling. Chromium also injects safe-area insets of `47/0/34/0` via `Emulation.setSafeAreaInsetsOverride`
  and verifies the computed padding is `47px/16px/34px/16px`;
- the HTML head emits the manifest, `theme-color`, Apple standalone/status-bar/title meta, a 192 px favicon and
  a 180 px Apple touch icon. `/manifest.webmanifest` returns 192/512 PNG icons, `display: standalone`,
  `start_url`/`scope: /` and `#101828` matching the theme-color;
- `/service-worker.js` is served as `application/javascript` with `Cache-Control: no-cache` and
  `Service-Worker-Allowed: /`. The worker **intercepts no responses and caches no requests** (no
  `respondWith`, `caches` or `cache.put`), so the session cookie of `GET /`, the CSRF meta,
  `POST /event`, login/logout and reset are still handled by the real server every time; after the worker is
  registered and the page reloaded, a touch `+1` still yields `count 1` and the session cookie is unchanged.
  There is no offline mode yet; when the network is down the browser treats it as a network failure instead of
  returning a possibly stale session page;
- the auth fixture's login page declares the same PWA metadata and registers the worker too, and Playwright then
  performs a real login, `+1` and logout, proving the worker bypasses neither authentication nor CSRF.

Mobile/PWA evidence screenshot (Playwright Chromium, 390×844, `count 1` after touch):

![NaxUI mobile/PWA 390x844](docs/screenshots/web/naxui-mobile-pwa-390x844.png)

Re-run commands:

```bash
./scripts/test-web-e2e.sh --grep 'mobile viewport'
./tests/smoke/web_smoke.sh
./tests/smoke/mobile_native_blocker.sh
```

**The exact blocker for native iOS/Android**: the repo-pinned Nax `v0.7.4`
(`weekly.2026.50`) only registers six targets: `linux_amd64`, `linux_arm64`, `linux_riscv64`,
`darwin_amd64`, `darwin_arm64` and `windows_amd64`.
`nax build --target ios_arm64 ...` and `--target android_arm64` both fail with exit 1, printing
`Invalid target: ios_arm64` / `Invalid target: android_arm64` and the six
`Available targets` above; `BUILD_OS=ios BUILD_ARCH=arm64` aborts with
`only support compiles to os linux/darwin/windows`; the pinned Nax has no
`lib/ios_*` or `lib/android_*` runtime/sysroot either. There is therefore no UIKit/Android UI
backend, native touch/IME, mobile GPU, App Store/Play packaging or native app today; the
Web/PWA result in this section cannot be extended into native mobile support. `tests/smoke/mobile_native_blocker.sh`
really invokes the pinned compiler to verify these diagnostics and the target registry.

The authenticated session example uses an on-disk user store and PBKDF2-HMAC-SHA256 (120000 iterations, 16-byte salt, 32-byte hash). Build the `tests/web_auth` fixture first:

```bash
mkdir -p build
./scripts/build-web.sh tests/web_auth/web_auth.n build/web_auth
mkdir -p build/web-auth-data
chmod 700 build/web-auth-data
NAXUI_WEB_AUTH_DIR="$PWD/build/web-auth-data" \
NAXUI_WEB_BOOTSTRAP_USER=admin \
NAXUI_WEB_BOOTSTRAP_PASSWORD='replace-with-a-long-password' \
./build/web_auth 8080 1800 secure &
```

Both the plain session server and the authenticated session server bind to `127.0.0.1` by default. Only an explicit `NAXUI_WEB_BIND_ADDR` changes the address, and a non-loopback address is announced in the startup log as `remote bind explicitly enabled`. Production apps should call `web.serve_auth_sessions_secure(make_view, 8080, "App", data_dir)`, keep the default loopback bind, and terminate TLS in front; set the environment variable only when a direct remote interface is explicitly intended:

```bash
node scripts/web-tls-terminate.mjs \
  --cert /etc/naxui/fullchain.pem --key /etc/naxui/privkey.pem \
  --listen-host 0.0.0.0 --listen-port 8443 \
  --upstream-host 127.0.0.1 --upstream-port 8080 \
  --hsts-max-age 15552000
```

`./scripts/test-web-https.sh` uses a `127.0.0.1` self-signed certificate to verify both curl and Chromium; that command is test-only and does not represent public trust or a production certificate setup.

### headless, GPU and portable

```bash
./scripts/build-headless.sh
./headless_report

./scripts/build-gpu.sh
./gpu_snapshot

./scripts/build-portable.sh
./native_counter_portable
```

`headless_report` prints the node tree and layout boxes; `gpu_snapshot` uses an EGL/GLES2 pbuffer and writes `naxui-gpu.png`. The portable target keeps only the `nu_*` ABI, links no X11/Cairo/GTK/EGL and is not a window backend. The macOS equivalents are `build-headless-macos.sh` and `build-portable-macos.sh`; the GPU snapshot is a Linux path, while macOS uses the Cocoa/Metal window backend and `macos_snapshot`.

### WebView

Linux needs GTK3/WebKitGTK 4.1; headless environments use Xvfb:

```bash
./scripts/build-webview.sh
xvfb-run -a ./webview_demo
```

macOS uses the system WebKit framework and the current Aqua session:

```bash
./scripts/bootstrap-nax.sh
./scripts/build-webview.sh
./webview_demo
```

Bidirectional message example:

```bash
./scripts/build-webview.sh examples/webview_bridge/webview_bridge.n ./webview_bridge
xvfb-run -a ./webview_bridge
```

The macOS window smoke needs GUI and screenshot permissions, and `-Require` refuses to skip silently:

```bash
./tests/smoke/webview_smoke_macos.sh -Require
```

#### Typed IPC and the guarded host boundary

`webview/schema.json` is the single schema for methods and events. `node
webview/tools/generate.mjs` reproducibly generates the C method table, the browser client JS
and the TypeScript declarations under `webview/generated/`; the generated output is committed and CI
regenerates it and compares the work tree. The client only uses the JSON envelopes
`{naxui:1,kind:"request",id,method,payload}`,
`{naxui:1,kind:"response",id,ok,result|error}` and
`{naxui:1,kind:"event",event,payload}`, performs no method-name
concatenation and no `eval`/`Function` dispatch; unknown methods/events, invalid ids, oversized
messages and duplicate ids all return explicit errors.

```js
const echo = await window.naxui.request(
  "host.echo", { text: "hello" }, { id: "demo-echo" }
);
const unsubscribe = window.naxui.on("host.event", (payload) => {
  console.log(payload);
});
unsubscribe();
```

On the Nax host side, `webview.create_with_policy(title, w, h, policy)` installs the policy before the
WebView is constructed; `configure` can swap the policy at runtime, but a failing candidate policy
keeps the old policy instead of clearing the previous restrictions. `poll_request` /
`respond` / `respond_error` handle `handler:"host"` methods, `subscribe` /
`unsubscribe` / `poll_event` handle native events, and `emit` only sends events to subscribed pages.
`create` keeps the old API; a macOS path needing a custom protocol must use
`create_with_policy`, because the WKWebView scheme handler is registered at construction time.

The policy root directory must be an absolute path. Navigation uses a scheme/origin allowlist;
external is off by default; download/print use the approved root and safe filenames;
drop/protocol paths are realpath'd and reject `..`, escapes outside the root and symlink escapes;
permissions absent from the policy default to deny; unknown or malformed URLs return an explicit
`NAVIGATION_DENIED` and never fall back to unrestricted navigation. The message limit is fixed at
65536 bytes; the native/page event queues hold 64 entries each, pending request records hold up to
256 entries and each side holds up to 32 subscriptions, with queue overflow dropped oldest-first
and counted.

Legacy paths remain: `window.naxui.post`, `naxui-message`,
`webview.eval`, `poll`, `pump` and the old smoke/examples need no migration. Existing pages can add
`window.naxui.request/on/emit` incrementally; native events the host has not subscribed to and
unknown typed methods are still explicit rejections. The generated client and declarations live in
[`webview/generated/`](webview/generated/).

The real Aqua/WKWebView smoke on macOS arm64 covers typed request/response, host
callbacks, bidirectional events, navigation allow/deny, download allow/deny/cancel,
permission allow/deny/absent-deny, `print.pdf`, custom protocols, dropped
files, screenshots and clean exit; evidence, reproduction commands and exact limits are in
[`docs/evidence/webview-ipc/macos/README.md`](docs/evidence/webview-ipc/macos/README.md).
`print.dialog` is an interactive path and is not called by the automated smoke. Linux has shared typed IPC and
navigation validation wired up but makes no new real GUI parity claim; the
Windows WebView2 backend is cross-compiled and linked, `download.start` returns
`UNSUPPORTED_PLATFORM` on that platform, and no GUI runtime parity is claimed either.

On Windows use `scripts\build-webview.ps1`; a real WebView2 window needs Session 1, and CI only runs the unverified-runtime probe:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\build-webview.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\webview_smoke.ps1 -AllowUnverifiedRuntime
```

### Native packaging

Existing tar.gz/zip archives:

```bash
./scripts/package-native.sh
find dist -maxdepth 1 -type f -print
```

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\package-native.ps1
```

Installer delivery:

```bash
# macOS arm64
NAXUI_PACKAGE_SKIP_BUILD=1 ./scripts/package-macos-app.sh

# Linux x86_64
./scripts/package-linux-packages.sh
```

```powershell
# Windows x86_64
pwsh -NoProfile -File scripts\package-windows-installer.ps1
```

| Artifact | Contents | Signature state (default) |
| --- | --- | --- |
| Linux/macOS tar.gz, Windows zip | `naxui-native`, README, DESIGN, `package.toml`, `BUILD_INFO`, `.sha256` | Linux `not-applicable`; macOS `ad-hoc (not notarized)`; Windows `skipped` |
| `dist/NaxUI.app` + DMG | `Contents/MacOS/naxui-native`, real `Info.plist`, icon, docs; the DMG carries an `/Applications` symlink | ad-hoc; real Developer ID/notarization is only recorded after configuring them |
| deb/rpm | `/opt/naxui/naxui-native`, `/usr/bin/naxui`, desktop entry, project-owned icon, docs | unsigned, SHA-256 only |
| NSIS `setup.exe` | per-user install to `%LOCALAPPDATA%\Programs\NaxUI`, Start menu/uninstaller, docs, `/S` and `/D=` support | unsigned; signtool + RFC 3161 once a certificate is configured |

Update manifest example:

```bash
./scripts/make-update-manifest.sh \
  --file dist/naxui_0.2.6_amd64.deb \
  --platform linux --arch x86_64 --kind deb \
  --path naxui_0.2.6_amd64.deb \
  --out dist/update-naxui_0.2.6_amd64.deb.json

./scripts/verify-update-manifest.sh \
  --manifest dist/update-naxui_0.2.6_amd64.deb.json \
  --file dist/naxui_0.2.6_amd64.deb \
  --platform linux --arch x86_64 --kind deb
```

Detailed signing switches, fail-closed rules, installer behavior and update-manifest boundaries are in [`docs/packaging.md`](docs/packaging.md); runtime `check/stage/apply/rollback/status`, keyring and two-phase apply are in [`docs/updater.md`](docs/updater.md). The current build Mac has no Developer ID identity, so ad-hoc output is never described as a Developer ID or notarized artifact.

## Developer CLI (`naxui-cli`)

`bin/naxui-cli` at the repository root is the developer entry point for new projects; it provides `init`, `dev`, `screenshot`, `agent`, `doctor`, `test`, `version` and `help`. The CLI does not replace the Nax compiler and does not change the semantics of `nax build` / `nax test`; it discovers configuration at the project root, prepares local dependencies, calls the existing platform build scripts and returns stable, assertable results.

### Why `naxui-cli`, and how to put it on `PATH`

The installed native app still uses `/usr/bin/naxui` (Linux package) or `naxui.app` (macOS), which is the packaged application binary. The developer CLI is named **`naxui-cli`** to avoid a `PATH` name clash with the installed app, and it is not an alias of that application binary. The existing `packaging/` layout and the four platforms' packaged artifacts are unchanged.

Temporary use from within the checkout:

```bash
export PATH="$PWD/bin:$PATH"
naxui-cli version
naxui-cli help
```

For long-term use, link the checkout's `bin/naxui-cli` into an existing user-level `PATH` directory:

```bash
mkdir -p "$HOME/.local/bin"
ln -sf "$PWD/bin/naxui-cli" "$HOME/.local/bin/naxui-cli"
```

Windows uses the PowerShell entry and needs neither WSL nor MSYS:

```powershell
pwsh -NoProfile -File scripts\naxui-cli.ps1 version
pwsh -NoProfile -File scripts\naxui-cli.ps1 init .\hello-naxui --template counter --naxui-root C:\path\to\NaxUI
```

Note: `scripts/naxui-cli.ps1` currently implements only `init`, `dev`, `doctor`, `test`, `version` and `help`; `screenshot` and `agent` exist only in the POSIX entry `bin/naxui-cli`. Windows agents cannot drive those two commands through PowerShell yet, and the Windows CI smoke makes no claim about them.

### Commands and defaults

| Command | Purpose | Default behavior |
| --- | --- | --- |
| `naxui-cli init <dir>` | create a buildable project from a template | `counter`; package name from the directory; writes a local dependency pointing at the NaxUI checkout |
| `naxui-cli dev` | build and run the native app | **builds and runs exactly once (`--once`)**; `--watch` must be requested explicitly |
| `naxui-cli doctor` | check host, compiler, NaxUI dependency, build directory and platform dependencies | per-item PASS/WARN/FAIL text; `--json` prints stable fields |
| `naxui-cli test` | discover and run project tests | discovers `tests.n` and `tests/**/*.n`; at the NaxUI checkout root it runs the existing full platform suite by default |
| `naxui-cli screenshot [project]` | write one PNG through the app's own offscreen renderer, optionally pixel-compared with a baseline | `--out naxui-screenshot.png`; the size defaults to the app's own window size |
| `naxui-cli agent <command>` | stable JSON commands for agents (`capabilities`/`inspect`/`describe`/`validate`/`screenshot`/`test`) | one envelope per command; build artifacts are reused from `.naxui/build/` |
| `naxui-cli version` | print the CLI version | prints `naxui-cli 0.1.0` |
| `naxui-cli help` | print global help | an unknown subcommand exits non-zero and lists the available commands |

Every command supports `--help`. Errors go to stderr with a non-zero exit, and successful output never relies on interactive prompts.

### `init` and templates

```bash
naxui-cli init hello-naxui
naxui-cli init hello-todo --template todo --name hello_todo
naxui-cli init hello-desktop --template desktop --naxui-root /path/to/NaxUI
```

Templates live in `templates/naxui-cli/{counter,todo,desktop}/` and the CLI copies them while replacing placeholders such as `__PACKAGE_NAME__`, `__NAXUI_ROOT__` and `__NAXUI_VERSION__`:

| Template | Contents |
| --- | --- |
| `counter` | a real NaxUI view: title, count button, text input, native snapshot entry, plus a Web entry |
| `todo` | a shared model, native/Web entries and runnable tests shaped like the repository todo example |
| `desktop` | a native desktop entry: menu bar, notification, file dialog and an explicit unsupported blocker; the Web entry only exposes the shared view |

Generated files include `package.toml`, `main.n` (`desktop` also contains desktop APIs), `tests/main_test.n`, `.gitignore`, `README.md`, `naxui.toml` and `web.n`. A non-empty directory is refused by default; `--force` only overwrites files whose header carries the `generated by naxui-cli` marker while keeping unknown user files; `--dry-run` only prints the plan.

The pinned Nax still resolves local dependencies through `$HOME/.nax/package/sources/naxui@<version>`. Outside the checkout, the CLI creates `.naxui/home` and a symlink at that path inside the project (a junction on Windows) and overrides `HOME`/`USERPROFILE` only in the child process environment; it never rewrites the user's global Nax cache.

### `dev`: build, run, watch and Web

```bash
cd hello-naxui
naxui-cli doctor
naxui-cli dev                              # build and run once
naxui-cli dev --build-only
naxui-cli dev --snapshot snapshots/app.png # native only
naxui-cli dev --web                        # build and start the Web target
naxui-cli dev --watch --interval-ms 1000
```

The CLI calls the existing `build-native.sh`, `build-native-macos.sh` or `build-native.ps1` and does not duplicate linker flags. A failed build keeps Nax's original diagnostics and exits non-zero. Artifacts live in `.naxui/build/`; the Web target uses the template's `web.n`, defaults to `http://127.0.0.1:8080/` and accepts a port argument after `--`.

`--watch` is **poll-and-rebuild**, not hot reload or incremental compilation: it watches the project's `*.n`, `package.toml`, `naxui.toml`, plus the NaxUI checkout's `core/native/desktop/web` sources and root `naxui.n`/`package.toml`. On change it stops the old app, rebuilds fully and starts the new process; SIGINT/SIGTERM clean up the child process tree. The default interval is 1000 ms (`--interval-ms` or `NAXUI_CLI_POLL_MS`), and it never busy-waits.

### `screenshot`: offscreen rendering and baseline comparison

```bash
naxui-cli screenshot hello-naxui --out ui.png --width 480 --height 620
naxui-cli screenshot hello-naxui --json
naxui-cli screenshot hello-naxui --out ui.png \
  --baseline snapshots/ui.png --max-diff-pixels 40
```

`screenshot` uses the app's own `--snapshot` path (`native.snapshot_main`), so the render shares its source with the window content and opens no window: it works over SSH, CI and display-less hosts. It renders into a temporary directory first and validates the PNG signature before moving the file to `--out`, so an old file is never mistaken for a fresh render; an app without `--snapshot` fails on timeout (`--timeout` or `NAXUI_APP_TIMEOUT`, 30 s default) instead of hanging.

`--baseline` does per-pixel statistics when Python 3 + Pillow are available and otherwise degrades to a `cmp` byte comparison, recording `pixels` or `bytes` in `baseline.method`; `--max-diff-pixels` only applies to pixel comparison. Exit codes: `0` success, `1` render or baseline failure, `2` build failure. Relative `--out`/`--baseline` paths resolve against the current directory, not the project directory.

The reported size always comes from the PNG itself (IHDR), not from the requested `--width`/`--height`, so a mismatched size shows up in the artifact instead of a silent mismatch between the request and the file.

### `agent`: a stable JSON interface

Every `agent` command prints the same envelope shape, with exactly one JSON object on success and failure:

```json
{"schemaVersion":1,"ok":true,"tool":"agent describe","report":{"width":480,...},"diagnostics":[]}
{"schemaVersion":1,"ok":false,"tool":"agent screenshot","diagnostics":[],"error":{"code":"baseline-mismatch","message":"...","hint":"..."}}
```

| Command | Effect | Main options |
| --- | --- | --- |
| `agent capabilities` | list commands, options, the app contract and `report` fields | — |
| `agent inspect` | project, dependency, host and toolchain facts, no build | `--project` |
| `agent describe` | build, then print the layout box tree JSON | `--project --width --height --no-build --entry` |
| `agent validate` | build, then run the responsive layout check | `--project --no-build --entry` |
| `agent screenshot` | build, then render a PNG offscreen, optionally with a baseline | `--project --out --width --height --baseline --max-diff-pixels --no-build` |
| `agent test` | run project tests and summarize pass counts | `--project` |

`--no-build` reuses artifacts already in `.naxui/build/`; without it, source timestamps decide whether a rebuild is needed. The app-side contract is the three calls listed above — `native.layout_check_main`, `native.describe_main` and `native.snapshot_main` — in `main` (all three CLI templates already contain them).

Exit codes are `0` success, `1` validation failure (layout check, baseline mismatch, render failure) and `2` build or argument failure; failure envelopes carry `error.code`, `error.message` and `error.hint`, so agents never need to parse human-readable text.

### `doctor`: fail-closed checks

```bash
naxui-cli doctor
naxui-cli doctor --project /path/to/project
naxui-cli doctor --json
```

doctor checks whether the host OS/arch is macOS arm64, Linux x86_64 or Windows x86_64; whether `nax`/`NAX_BIN` exists, is executable and succeeds with `--version`; whether `NAX_ROOT` or the project's `[dependencies.naxui].path` points at a complete checkout; whether the build directory is writable; and whether macOS Xcode/CLI/SDK, Linux GTK3/Pango/Cairo/X11/XCB or the Windows Zig/SDK import library are available. Web/WebView dependencies only produce WARNs and do not block native dev.

The stable top-level `--json` fields are `ok`, `target`, `project`, `nax_bin`, `naxui_root`, `checks[]` and `blockers[]`. Unsupported or unverifiable hosts FAIL with guidance instead of pretending to PASS.

### `test`: discovery, summary and the checkout suite

```bash
naxui-cli test
naxui-cli test --list
naxui-cli test --filter core --json
```

In a project it discovers `tests.n` and `tests/**/*.n`, runs them one by one and reports `files/passed/failed/tests_passed/tests_skipped/tests_failed`; when nothing matches it fails explicitly with a non-zero exit instead of succeeding silently. `--list` only lists files without running them; `--json` includes `schemaVersion`, `ok`, `mode`, `summary`, `tests[]` and `blockers[]`.

At the NaxUI checkout root without `--filter`, the CLI calls the existing `scripts/test-nax.sh` (Linux), `scripts/test-nax-macos.sh` (macOS) or `scripts/test-nax.ps1` (Windows) instead of starting a second, incomplete runner.

### Evidence and platform boundaries

The new smoke runs in a temporary mktemp workspace: `init` for all three templates, `doctor`, `test`, negative cases, native `dev --build-only`, `--snapshot`, `--watch`, plus `screenshot` and `agent`. `--quick` covers `screenshot --help`, `agent capabilities`, unknown subcommand/option, missing `package.toml` and the no-`tests.n` negative case; `--full` additionally covers `agent inspect`, `agent validate`, `agent describe`, `screenshot` writing a PNG, `agent screenshot --baseline` matching and the failure envelope on a size mismatch.

```bash
./tests/cli/naxui_cli_smoke.sh --quick
./tests/cli/naxui_cli_smoke.sh --full
```

Logs and screenshot evidence are written to `test-results/cli/<run-id>/` and uploaded by CI as `linux-cli-evidence`, `macos-cli-evidence` and `windows-cli-evidence`. Linux CI runs the full smoke when Xvfb is reachable; macOS CI runs the quick smoke, while the developer host for this branch additionally runs the full smoke, opens the app in a real Aqua/Metal window to check rendering and verifies the watch rebuild (the `screencapture`-based window-screenshot path cannot reach a window on this host and is not counted as evidence).

The Windows PowerShell smoke builds a real PE on a `windows-latest` host and covers `init`, `doctor`, `test --list`, real `nax test` and native `dev --build-only`; a hosted service session cannot prove an interactive GUI window, snapshot or watch restart. Windows GUI/snapshot/watch therefore still need a real desktop Session or a Win Bot host, and this document never presents a PowerShell syntax check or a CI compile as a passing Windows GUI. The macOS/Linux watch semantics only cover the poll-and-rebuild exercised by the current smoke and make no hot-reload claim.

## Tests and CI

### Local tests

The three-framework UI performance benchmarks on macOS arm64, per-round raw measurements, profiles and re-run scripts are in [`benchmarks/ui/README.md`](benchmarks/ui/README.md). Benchmarks pin Nax `weekly.2026.50`. [Mach-O `strip -x` compatibility issue](benchmarks/ui/issues/nax-weekly-2026-50-darwin-strip.md) · [exit-status issue when tests fail](benchmarks/ui/issues/nax-weekly-2026-50-test-exit-status.md)

Native windows update on demand. Interface signal changes request a new frame, and ordinary external state changes can trigger the same flow through `native.request_frame()`. `ui.virtual_list_cached()` reuses row nodes overlapping the scroll range; call the list cache's `clear()` after the row data changes.

| Check | Command | Current result |
| --- | --- | --- |
| Nax core tests | `./scripts/test-nax.sh` (`test-nax-macos.sh` on macOS, `test-nax.ps1` on Windows) | Linux pinned full run this round: `tests/tests.n` **67/67** (including 4 text-measure cache cases and 20 layout/arrange/paint whole-tree cache cases); `tests/keyboard/keyboard.n` **8/8**; `tests/events/events.n` **15/15**; `tests/rich_text/rich_text.n` **15/15**; `tests/markdown/markdown.n` **14/14**; `tests/rich_editor/rich_editor.n` **18/18**; `tests/alignment/alignment.n` **9/9**; `tests/layout_primitives/layout_primitives.n` **21/21**; `tests/web_layout_primitives/serializer/serializer.n` **2/2**; `tests/rtl_transform/rtl_transform.n` **13/13**; `tests/float_constants/float_constants.n` **2/2**; `tests/widgets/widgets.n` **26/26**; `tests/controls_wave1/controls_wave1.n` **13/13**; `tests/web_widgets/controls_wave1/controls_wave1.n` **8/8**; `tests/overlays/overlays.n` **20/20**; `tests/tooltip/tooltip.n` **10/10**; `tests/visuals/visuals.n` **12/12**; `tests/accessibility_labels/accessibility_labels.n` **1/1**; `tests/desktop/desktop.n` **4/4**; `tests/multiwindow/multiwindow.n` **7/7**; `tests/desktop_shell/desktop_shell.n` **7/7**; `tests/desktop_lifecycle/desktop_lifecycle.n` **14/14**; `tests/svg/svg.n` **17/17**; `tests/fuzz/fuzz.n` **5/5** (328/328 total) |
| Developer CLI smoke | `./tests/cli/naxui_cli_smoke.sh --quick` or `--full` | quick (152 checks passing in this round): `init`/`doctor`/`test` discovery for all three templates plus fail-closed negatives; full (**210 checks passing in this round**) adds a real native build, PNG snapshots for three templates, failing-test and watch rebuild/cleanup cases, `screenshot` size assertions from the PNG IHDR and `agent` envelopes; evidence in `test-results/cli/` |
| macOS desktop services smoke | `./tests/smoke/macos_desktop_smoke.sh` | real Aqua NSMenu/context popups, NSOpenPanel/NSSavePanel/NSAlert, Carbon hotkey register/unregister, callback/repaint, screenshot and close |
| Web HTTP/scroll smoke | `./tests/smoke/web_smoke.sh` | real Nax HTTP server; scroll state across one cookie jar |
| Web browser E2E | `./scripts/test-web-e2e.sh` | Playwright Chromium/Firefox/WebKit; after the keyed incremental DOM diff the last full run covered **252 engine-cases: 250 passed, 2 Chromium-only cases skipped per engine** (Chromium 84/84, Firefox 83+1 skipped, WebKit 83+1 skipped), including `tests/web/e2e/markdown.spec.js` **12/12**, `tests/web/e2e/overlays.spec.js` **24/24**, `tests/web/e2e/layout-primitives.spec.js` **39/39**, `tests/web/e2e/rtl-transform.spec.js` **15/15**, `tests/web/e2e/svg.spec.js` **6/6**, `tests/web/e2e/rich-text.spec.js` **6/6**, `tests/web/e2e/rich-editor.spec.js` **15/15**, `tests/web/e2e/emoji.spec.js` **9/9**; `tests/web/e2e/web.spec.js` adds root/style identity, shape-change fallback, uncontrolled-scroll preservation and keyed reorder/insert/delete assertions for node identity, focus and scroll; coverage spans security, sessions, mobile viewports, Markdown semantic HTML/escaped XSS/unsafe-scheme fail-closed, plain/searchable/multi form controls, radio roving focus, RTL main axis/start-end logical edges/text direction/transform hit/transition end state and reduced motion, popover keyboard first-item focus/edge flip/clamp, page/container scroll follow, toast queue/hover pause, overlays, z-index/four-edge sticky/horizontal and both-axis scrolling, SVG, rich-text semantic spans/visual wrapping, rich-editor typed text/cross-run selection and styles, emoji and tooltip hover/focus/clamp/dismissal; keyed diff evidence in [`docs/evidence/web-keyed-diff-20261212/`](docs/evidence/web-keyed-diff-20261212/README.md), DOM patch evidence in [`docs/evidence/web-dom-patch-20261212/`](docs/evidence/web-dom-patch-20261212/README.md), baseline in [`docs/evidence/web-e2e-full-20261212/`](docs/evidence/web-e2e-full-20261212/README.md) |
| macOS layout maturity smoke | `NAXUI_SMOKE_BIN=build-macos/layout_maturity_smoke ./tests/smoke/layout_maturity_macos_smoke.sh` | z-overlap hit testing, four-edge sticky, horizontal/vertical scrollbar color/hover/drag/page-step, wheel on both axes and keyboard routing in a real Aqua/Metal window; generates the README screenshot and `docs/evidence/layout-maturity/` |
| HTTPS E2E | `./scripts/test-web-https.sh` | self-signed certificate + curl + Chromium |
| Native Linux smoke | `./tests/smoke/native_smoke.sh` | Xvfb + Mesa llvmpipe; resize/expose produce a non-empty framebuffer |
| Linux event propagation smoke | `./tests/smoke/event_linux_smoke.sh` | runs `examples/event_probe` under Xvfb with both GTK3/GtkGLArea and X11/EGL; real `xdotool` clicks assert capture → target → bubble order, a capture `stop()` blocking target/bubble, and the normal button still firing its local action; evidence in [`docs/evidence/linux-event-propagation-20261212/`](docs/evidence/linux-event-propagation-20261212/README.md) |
| Native Linux color emoji | `./tests/smoke/color_emoji_linux_smoke.sh` | Xvfb + Mesa llvmpipe + locally unpacked Noto Color Emoji: `state=color`, GTK3/GL 760×600, `saturated=9050`, `yellow=1294`, 3 large yellow components; an empty fontconfig control yields `state=monochrome` |
| Native Linux IME/a11y | `./tests/smoke/real_ime_smoke.sh`, `./tests/smoke/fcitx5_ime_smoke.sh`, `./tests/smoke/atspi_smoke.sh`, `./tests/smoke/wayland_atspi_smoke.sh`, `./scripts/audit-linux-orca-a11y.sh` | real IBus/libpinyin and Fcitx5 5.1.7 + libpinyin; AT-SPI tree/value/action plus caret/selection multi-selection write-side smoke; a Weston nested Wayland client (`GDK_BACKEND=wayland`, no `DISPLAY`) also passes the same AT-SPI tree/action/grabFocus/AtkText checks; real Orca 46.1 speech, speech-dispatcher audio and screenshots. On 2026-12-12 under Xvfb/Openbox, counter **29/29**, form **63/63** (including 2 notification-event assertions), and overlay/widgets all ended with `status=pass`: Space/multi-select toggling, hidden dialog/Popover, toast live region, widgets role/focus, and combobox value announcements are fixed; real pyatspi also verifies `addSelection`/`getNSelections`/`getSelection` with two appended ranges, overlapping merge, indexed removal, empty-range rejection and 16-range capacity fail-closed; Fcitx5 preedit/commit and AT-SPI value `你好` pass from locally unpacked Ubuntu noble packages and were re-validated after the layout/paint whole-tree caches landed; evidence in [`docs/evidence/linux-orca-counter-form-20261212/`](docs/evidence/linux-orca-counter-form-20261212/), [`docs/evidence/linux-overlay-ax/`](docs/evidence/linux-overlay-ax/), [`docs/evidence/linux-atspi-write-20261212/`](docs/evidence/linux-atspi-write-20261212/), [`docs/evidence/linux-atspi-multiselect-20261212/`](docs/evidence/linux-atspi-multiselect-20261212/), [`docs/evidence/linux-wayland-atspi-20261212/`](docs/evidence/linux-wayland-atspi-20261212/README.md), [`docs/evidence/linux-fcitx5-ime-20261212/`](docs/evidence/linux-fcitx5-ime-20261212/README.md) and [`docs/evidence/linux-fcitx5-ime-post-cache-20261212/`](docs/evidence/linux-fcitx5-ime-post-cache-20261212/README.md). Limits: Orca/X11 evidence is still an Xvfb-simulated seat; the Wayland AT-SPI smoke is a Weston nested X11 backend, so a system-installed Fcitx5 state, other screen readers, a physical Wayland seat and physical keyboard injection remain unverified |
| Wayland smoke | `./tests/smoke/wayland_smoke.sh` | Weston 13 nested compositor; native and WebView clients |
| Windows native smoke | `tests\smoke\native_smoke.ps1` | desktop-less snapshot; `-Interactive -RequireD3D -RequireUIA` covers a real desktop |
| Windows color emoji smoke | `tests\smoke\color_emoji_windows_smoke.ps1` | DirectWrite/D2D offscreen DIB at 760×600: diagnostic lines, full PNG, simple emoji yellow, VS16 red, ZWJ family color, surrounding/wrapped color pixels and no false color on missing glyphs; GDI fallback is also checked but not counted as color evidence |
| macOS native smoke | `./tests/smoke/macos_smoke.sh` | Metal first-frame, window, IME, input and resize in an Aqua session |
| macOS VoiceOver AX fix audit | `./tests/smoke/voiceover_macos_ax_fix.sh`, `./tests/smoke/voiceover_macos_overlay_ax.sh` | with Aqua/VoiceOver 10 on 2026-12-09, all four scenarios (counter/form widgets/widgets/overlays) recurse from the external `AXUIElement` API to the controls, and the real last phrase contains each control's name/role/value/state; Space activates +1, checkbox and switch, Enter works too, and Space keeps its input semantics in text fields; only one public focused element exists for radio/tab roving focus. The separate overlay re-test verifies modal/popover/toast pruning once closed, dialog/popover role/state/focus, keyboard first-item focus restoration and exactly one `Draft saved` utterance per toast episode; the 2026-12-08 FAIL baseline and 2026-12-09 re-test evidence are in [`docs/evidence/macos-voiceover/2026-12-08/`](docs/evidence/macos-voiceover/2026-12-08/) and [`docs/evidence/macos-voiceover/2026-12-09/overlays/`](docs/evidence/macos-voiceover/2026-12-09/overlays/); Safari/Web VoiceOver and other versions remain uncovered |
| macOS form widgets smoke | `NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` or `./tests/smoke/form_widgets_macos_smoke.sh` | radio arrow keys/disabled skip, switch, slider drag+keys, plain/search/multi select, tree keyboard, semantic roles and 19 screenshots in an Aqua session |
| macOS controls wave 1 smoke | `NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` or `NAXUI_SMOKE_BIN="$PWD/build-macos/controls_wave1_smoke" ./tests/smoke/controls_wave1_macos_smoke.sh` | real Aqua/Metal window: accordion click/Up/Down/Home/End/Enter/Space, breadcrumb current non-clickable, segmented roving/disabled skip, stepper 28×28 bounds and keyboard, rating hover/restore and keyboard, avatar/badge/skeleton non-focusable, Cocoa a11y roles/values, 11 screenshots and `SUMMARY PASS`; artifacts in `build-macos/smoke/controls_wave1/` |
| macOS SVG smoke | `NAXUI_SMOKE_BIN=build-macos/svg_smoke ./tests/smoke/svg_macos_smoke.sh` | CoreGraphics SVG raster, `viewBox` meet, clipping, three positive-size `role=img` nodes, geometry/raster logs and a non-flat screenshot in a real Aqua/Metal window |
| macOS scroll interaction smoke | `NAXUI_SMOKE_BIN="$PWD/build-macos/scroll_interaction_smoke" ./tests/smoke/scroll_interaction_macos_smoke.sh` | custom track/thumb, hover pixel delta, thumb drag clamping, track page steps, scrollbar click blocking, nested keyboard inner→outer→root deltas, Page/Home/End, no hijacking of input/tree/select and the select popup in a real Aqua/Metal window; outputs `initial.png`, `hover.png`, `after-drag.png`, `select-popup.png`, `keyboard.png`, controls and the app log |
| macOS rich-text smoke | `NAXUI_SMOKE_BIN="$PWD/build-macos/rich_text_smoke" ./tests/smoke/rich_text_macos_smoke.sh` | styled runs, mixed-size wrapping, plain projection and PNG/BMP evidence in a real Aqua/Metal window; outputs `initial.png`, stats, controls and the app log |
| macOS rich-editor smoke | `NAXUI_SMOKE_BIN="$PWD/build-macos/rich_editor_smoke" ./tests/smoke/rich_editor_macos_smoke.sh` | input, CJK/emoji, cross-style selection, bold/italic/color/size, Enter, Backspace/Delete, copy/cut/paste plain text, IME commit, empty text, focus/blur, a11y value/selection and screenshots in a real Aqua/Metal window; outputs `initial.png`, `styled.png`, `empty.png`, stats, controls and the app log |
| macOS Markdown smoke | `NAXUI_SMOKE_BIN="$PWD/build-macos/markdown_smoke" ./tests/smoke/markdown_macos_smoke.sh` | headings, nested lists/quotes, fenced code, escaped raw HTML/XSS, unsafe links keeping only the label, a11y headings and screenshots in a real Aqua/Metal window; outputs `initial.png`, BMP stats, controls, the app log and `SUMMARY PASS`, with committed evidence in `docs/evidence/markdown/` (temporary BMPs stay in the build directory and are not committed) |
| macOS color emoji smoke | `NAXUI_SMOKE_BIN=build-macos/color_emoji_smoke ./tests/smoke/color_emoji_macos_smoke.sh` | plain emoji and ZWJ families in a real Aqua/Metal window: `text=glyph-atlas+color-textures`, 6 color glyphs/quads, simple emoji yellow and family blue pixels, surrounding/wrapped layout clipping, missing-glyph fallback without saturated color and a non-flat 1520×1264 screenshot |
| macOS overlays smoke | `NAXUI_SMOKE_BIN=build-macos/overlays_smoke ./tests/smoke/overlays_macos_smoke.sh` | layer paint, public AX role/state/pruning for modal/popover, keyboard Enter opening with first-item focus and Escape restoring focus, single toast live-region announcement, focus trap/restoration, Escape/backdrop, popover edge flip/clamp with scroll follow, clipped triggers, toast action/dismiss/queue/replace-oldest/hover pause/deterministic expiry and 11 screenshots in a real Aqua/Metal window; clean output in `build-macos/smoke/overlay_ax/`, real VoiceOver evidence in [`docs/evidence/macos-voiceover/2026-12-09/overlays/`](docs/evidence/macos-voiceover/2026-12-09/overlays/) |
| macOS tooltip smoke | `NAXUI_SMOKE_BIN=build-macos/tooltip_smoke ./tests/smoke/tooltip_macos_smoke.sh` | hover delay, hide on leave/scroll/blur/pointer-down, no tooltip for clipped triggers, edge flip/clamp, keyboard focus and real screenshots in a real Aqua/Metal window |
| macOS multi-window smoke | `NAXUI_SMOKE_BIN="$PWD/build-macos/multiwindow_smoke" ./tests/smoke/multiwindow_macos_smoke.sh` | two real Cocoa/Metal windows in Aqua: independent count/input/focus/scroll/modal, two window screenshots, the other window still responding after one closes, and exit 0 after the last close |
| macOS desktop-shell smoke | `./tests/smoke/desktop_shell_macos_smoke.sh` | real `NSStatusItem`/menu, LaunchServices cold/running URL, recent-document round-trip, `SMAppService` toggle/cleanup, hidden window reopen and tray Quit; screenshots/logs in `build-macos/smoke/desktop_shell/` |
| macOS desktop lifecycle smoke | `./tests/smoke/desktop_lifecycle_macos_smoke.sh` | document/UTI/URL scheme in a really packaged `.app`, cold/running open-file/open-url, `open -n` with the same PID, raw locks, atomic `.naxdoc` round-trip, Documents/Close/recent, dirty quit-cancel, relaunch with a new PID/new window, Dock menu and screenshots; logs in `build-macos/smoke/desktop_lifecycle/` |
| macOS WKWebView smoke | `./tests/smoke/webview_smoke_macos.sh -Require` | real WKWebView window, eval, bidirectional legacy messages, typed IPC/events, navigation/download/permission/print/protocol/drop, screenshots; evidence in `docs/evidence/webview-ipc/macos/` |
| macOS app/DMG packaging | `./scripts/test-macos-app-bundle.sh` | ad-hoc app/DMG build, mounting, Applications symlink, volume name, strict codesign, fail-closed |
| Update manifest verifier | `./scripts/test-update-manifest.sh` | temporary Ed25519 key, successful signing, size/SHA tamper, wrong platform/arch, unsigned-when-required |
| Runtime updater (POSIX) | `./tests/updater/test-naxui-update.sh` | really executed locally on macOS arm64; temporary Ed25519 key, directory/single-file apply/backup/rollback, file/local HTTP, multiple keys, size/SHA/signature/version and archive security negatives; evidence written to `test-results/updater/` |
| Linux deb/rpm install smoke | `./scripts/test-linux-packages.sh` | package contents, install, `/usr/bin/naxui`, Xvfb native smoke, uninstall |
| Windows NSIS install smoke | `pwsh -NoProfile -File scripts/test-windows-installer.ps1` | `/S` silent install, hash/version/docs/shortcut, native smoke, silent uninstall |

Tests are split across several Nax files because the pinned Nax caps a single test closure at 255 SSA variables.

The arm64 build also runs `scripts/check-function-size.py` over the native binaries: any function body at or above 1,048,576 bytes fails the build, because an oversized function can silently wrap the `b.cond`/`cbz` ±1 MB branch range on arm64. The guard is part of `macos.yml`.

### CI workflows

| Workflow | Runner | Coverage |
| --- | --- | --- |
| [`linux.yml`](.github/workflows/linux.yml) | `ubuntu-24.04` | C shim syntax check, Nax tests (including SVG 17/17, rich text 15/15, markdown 14/14, rich editor 18/18, core emoji cluster cases), developer CLI full smoke (init/doctor/test/build/snapshot/watch under Xvfb) uploading `test-results/cli/`, POSIX updater tests uploading `test-results/updater/`, native/portable/GPU/Web/WebView/headless and desktop/desktop_shell/multiwindow/rich-editor/markdown example builds, SVG unsupported placeholder markers, desktop ELF/blocker markers, desktop_shell exact fail-closed markers, a positive multiwindow GTK marker plus the Xvfb two-window smoke (X11/EGL and Cairo remain single-window), window-state GTK/X11 Xvfb smoke covering maximize/restore/minimize/fullscreen/position/borderless with `xprop`/`xwininfo` assertions, rich-editor ELF and textbox/multiline shared-semantics markers, Markdown ELF and shared safe-subset/`linux-gtk3` markers, headless and GPU snapshots, Web HTTP, Xvfb native, Linux native color emoji (Noto Color Emoji + pixel/connected-component checks with screenshot/session upload), WebView, GTK IME/a11y, real IBus/libpinyin, AT-SPI, Weston Wayland, tar.gz packaging, deb/rpm content verification plus install/Xvfb smoke |
| [`macos.yml`](.github/workflows/macos.yml) | `macos-latest` (arm64) | Nax tests (including SVG 17/17, rich text 15/15, markdown 14/14, rich editor 18/18, core emoji cluster cases), developer CLI quick smoke uploading `test-results/cli/`, POSIX updater tests uploading `test-results/updater/`, Objective-C syntax, macOS native/portable/headless/Web/WebView/desktop/desktop_shell/multiwindow/SVG/rich-text/rich-editor/markdown/color emoji example builds, SVG Mach-O/`NAXSVG`/CoreGraphics `CGPath`/clip/fill/stroke symbols, desktop and desktop_shell Mach-O plus NSMenu/NSOpenPanel/NSAlert/Carbon/UserNotifications/NSStatusItem/`application:openURLs:`/NSDocumentController/SMAppService/ServiceManagement markers, multiwindow Mach-O/test-control markers, rich-editor Mach-O with textbox/multiline/a11y markers, Markdown Mach-O with shared safe-subset/control-driver markers, the arm64 conditional-branch reach guard over the native binaries, showcase `--layout-check` at 7 widths plus `--describe` root-box assertions and a 620×420 `--snapshot` with PNG size checks, ad-hoc tar.gz packaging tests, app/DMG build plus mount/URL-scheme/strict-codesign/fail-closed tests, WKWebView Mach-O and WebKit linkage, deterministic IME/a11y/Metal/color-emoji protocols and an 800×160 PNG, headless snapshots, Web HTTP; Aqua SVG/rich-text/rich-editor/markdown/color-emoji/desktop-shell smokes are not run |
| [`windows.yml`](.github/workflows/windows.yml) | `windows-latest` | MSYS2 UCRT64 + Zig + Node, developer CLI PowerShell smoke (init/doctor/test/native PE build, uploading `test-results/cli/`; no interactive GUI/snapshot/watch claim), Nax tests (including SVG 17/17, rich text 15/15, markdown 14/14, rich editor 18/18, core emoji cluster cases), native/desktop/desktop_shell/multiwindow/rich-editor/markdown/color-emoji builds, SVG unsupported placeholder markers, desktop PE/menu/dialog/hotkey markers, desktop_shell `Shell_NotifyIconW` plus exact deep-link/recent/login blocker markers, multiwindow PE/D3D11/GDI markers, rich_editor.exe PE with shared textbox/multiline markers, markdown.exe PE with shared safe-subset/`windows-win32-gdi` markers, DirectWrite/D2D color-emoji pixel smoke and PE markers, signtool self-sign test, NSIS installer build, silent install/hash/version/native smoke/uninstall, desktop-less snapshot, Web HTTP, installed-Edge E2E (including `web_svg.exe`, `rich_text.exe`, `rich_editor.exe`, `markdown.exe` and `web_color_emoji.exe` specs), WebView2 build and unverified-runtime probe, PE/backend/static marker verification |
| [`web.yml`](.github/workflows/web.yml) | `ubuntu-24.04` | Node 22, pinned Playwright, Web HTTP smoke, Chromium/Firefox/WebKit E2E (including Markdown 12/12 semantic HTML/escaped XSS/unsafe-scheme fail-closed, SVG 6/6, rich-text 6/6, rich-editor 15/15, emoji 9/9, overlay focus/ARIA/dismissal and tooltip hover/focus/clamp/dismissal), HTTPS termination with curl/Chromium E2E, artifact upload |

`.github/workflows/release.yml` is triggered by `workflow_dispatch` or a `v*` tag and builds the existing tar.gz/zip plus new DMGs, deb/rpm and NSIS installers on Ubuntu/macOS/Windows; an aggregate job re-downloads all artifacts, verifies native archives, deb/rpm metadata, DMG trailers and app/PE layouts, and generates and verifies an unsigned or optionally Ed25519-signed update manifest. It is not a gate for ordinary PRs; a `v*` tag publishes or updates a GitHub Release with every verified artifact after the aggregate job succeeds, while `workflow_dispatch` only uploads Actions artifacts.

**CI is not GUI runtime evidence.** macOS CI opens no Aqua window and runs no LaunchServices URL delivery, tray menu selection, recent-document store, start-at-login toggle, WKWebView JS or VoiceOver; Windows CI runs no interactive D3D11/UIA/NVDA, Win32 menu/dialog/hotkey or `Shell_NotifyIconW` tray; Linux CI opens no GTK desktop dialog/tray and writes no XDG autostart/recent store, and has no hardware Wayland/GPU; Web CI's WebKit is Playwright WebKit, not Safari. The runtime evidence above comes from real hosts recorded in the corresponding bring-up documents.

**Current state:** `main` HEAD is `6e97b55` (`6e97b55844826de6f6401f7c76e5ff6a394fc73e`, Windows atomic save); the badges above and [Actions](https://github.com/wzzc-dev/NaxUI/actions) show live results.

## Accessibility and known limitations

### Accessibility capabilities

| Platform | Implemented | Verified boundary |
| --- | --- | --- |
| **Linux** | Native publishes its role/label/hint/checked/expanded/selected/range/focused semantic tree JSON to the X11 `_NAXUI_A11Y` property; `native/atspi.c` bridges GTK/ATK and publishes `ATK_STATE_FOCUSED`, focus-change events and `ATK_LIVE_POLITE` announcements for combobox value changes; implements `AtkText::setCaretOffset`/`setSelection`/`addSelection`/`removeSelection`/`getNSelections`/`getSelection` | AT-SPI reads name, value and role for frame/panel/status/entry/button, parses the checked/expanded/selected/range/focused fields of form controls and invokes the `click` action. The 2026-12-12 real pyatspi write-side smoke covers multibyte/emoji offsets, reversed selections, clamping, empty/full selections, signals, two appended ranges, overlapping merge, indexed removal and 16-range capacity fail-closed. Real Orca 46.1 + speech-dispatcher passes counter/form/overlay/widgets under Xvfb/Openbox, including Space/multi-select, hidden dialog/Popover, toast `Draft saved` spoken once, `3 selected`, and widgets semantic role/focus; real GTK/X11 `xdotool` clicks verify event capture → target → bubble and capture stop. A Weston 13 nested Wayland client with `GDK_BACKEND=wayland` and no `DISPLAY` passes the same AT-SPI tree/action/grabFocus/AtkText checks; a physical Wayland seat remains unverified |
| **Windows** | MSAA `IAccessible` plus a real UIAutomationCore fragment provider: ControlType/Name/Value/BoundingRectangle, InvokePattern, ValuePattern, TextPattern/ITextRangeProvider, TogglePattern, RangeValuePattern, form control roles/states and Invoke/Text/Selection/Structure/Name/Value/Toggle/Range events | the real UIA probe and event client pass in Session 1; TextPattern only provides document/character/line and a single selection range, with no word/paragraph, multi-selection or full AutomationPeer |
| **macOS** | Cocoa public AX bridge: `NaxA11yElement` + real Nax bounds/frame, Nax label first, falling back to visible text when missing; roles for button/textbox/textarea/checkbox/radio/radiogroup/switch/slider/combobox/menu/menuitem/tablist/tab/table/row/cell/list/listitem/tree/treeitem/heading/alert/status/img and others, checked/selected/expanded/enabled/min/max/value states, layout/focus/value notifications and Space activation for non-editing controls | on 2026-12-09, real Aqua + VoiceOver 10 completed a control-level re-test of `native_counter`, `form_widgets` and `widgets`: public AX recurses from `AXWindow` to the controls and real speech reads `−1 button`, `你的名字 text field`, `Alpha 已选择 radio button...`, `45% Volume slider`, `Banana Fruit combo box`, `Root ... row`, `Overview/Details radio button` and others; the public focused element, roving focus and Space/Enter state assertions pass, so the tree is no longer only container groups. The same-day independent overlay re-test passes: closing modal/popover/toast prunes them from public AX, the popover panel exposes a dialog role/label with expanded state, keyboard first-item focus and Escape focus restoration work, and the toast live region speaks `Draft saved` once per episode. The 2026-12-08 public AX/VoiceOver FAIL is kept as the pre-fix baseline; segmented, Safari+VoiceOver and other macOS/VoiceOver versions remain uncovered, see [`docs/a11y-audit.md`](docs/a11y-audit.md) and [`docs/evidence/macos-voiceover/2026-12-09/`](docs/evidence/macos-voiceover/2026-12-09/) |
| **Web** | `aria-label`, `aria-description`, `role`, `aria-checked`, `aria-expanded`, `aria-selected`, `aria-valuemin/max/now`, modal `role=dialog`/`aria-modal`, popover trigger `aria-haspopup=dialog`/`aria-expanded`/`aria-controls`, panel `role=dialog`, toast `role=status`/`aria-live=polite`/`aria-atomic`, `:focus-visible` focus styles | Playwright checks DOM attributes, roles, select/radio/switch/slider/tree keyboard behavior, popover Enter/Space opening with first-item focus and Escape focus restoration; there is no on-device NVDA/VoiceOver screen-reader audit, and Playwright WebKit is not real Safari |

### Known limitations (explicit)

| Limitation | Current facts |
| --- | --- |
| **NVDA verification is narrow (Windows 11 Session 1)** | NVDA 2026.3 passes 9/9 unattended on Windows 11 Console Session 1: window title, text field name/blank/value, three button names, checkbox `已选中` and progress bar role/value; `tests/smoke/nvda_sr_e2e.ps1` exits 0. Only this Windows 11 Session 1/NVDA 2026.3 combination is verified; the 2026-12-09 macOS 26.3 + VoiceOver 10 re-test passes control-level name/role/value/state, Space/focus, close pruning, dialog/popover role/expanded and exactly one `Draft saved` per toast episode on counter/form widgets/widgets/overlays; segmented, Safari/Web and other versions remain uncovered. The Orca/Linux Xvfb end-to-end audit passed counter/form/overlay/widgets on 2026-12-12, so Space/multi-select, hidden dialog/Popover, toast, widgets role/focus and multi-selection AT-SPI write-side are no longer failures; Weston nested Wayland AT-SPI tree/action/grabFocus/AtkText also passes. Remaining limits are a physical Wayland seat, a system-installed Fcitx5 state, other locales/screen readers and physical keyboard injection. Web still has only DOM/ARIA-level checks with no on-device NVDA/VoiceOver audit. Windows runbook in [`docs/windows-bringup.md`](docs/windows-bringup.md) §6.4; macOS VoiceOver audit in [`docs/a11y-audit.md`](docs/a11y-audit.md) and [`docs/macos-bringup.md`](docs/macos-bringup.md); Linux Orca audit in [`docs/a11y-audit.md`](docs/a11y-audit.md) and Linux bring-up in [`docs/linux-bringup.md`](docs/linux-bringup.md). |
| **CI hosts have no reliable hardware Wayland/GPU** | `/dev/dri/card0` on the host is `bochs-drm`, with no `renderD*` and no seat; the EGL renderer is `llvmpipe`; the Wayland smoke uses Weston 13's X11 backend with pixman software rendering. There is no evidence for a hardware DRM/GPU compositor, a desktop Wayland session or multi-monitor/input devices. |
| **The build Mac has no Developer ID signing/notarization, only ad-hoc** | macOS packaging runs ad-hoc `codesign` by default and `BUILD_INFO` states `ad-hoc (not notarized)`; no Developer ID or notarization credentials are available, ad-hoc signing does not prove publisher identity and is not Apple notarization. The release workflow can only perform real signing/notarization once the corresponding secrets are configured. |
| **Web TLS tests use self-signed certificates** | `scripts/test-web-https.sh` generates a `127.0.0.1` self-signed certificate with `openssl` and only verifies TLS termination wiring, Secure cookies and browser behavior; it does not prove public CA trust, certificate transparency, apex-domain deployment or production certificate rotation. Production must use a CA-issued certificate. |
| **Web persistence is single-process** | the auth entry point atomically writes users and sessions to `users.tsv`/`sessions.tsv` with directory `0700` and files `0600` (POSIX); there is no cross-process file lock, shared storage protocol or distributed session coordination, so one data directory cannot serve several processes at once. Windows has no equivalent ACL implementation. The default `serve_sessions` is still a single-process in-memory session table. |
| **Fcitx5 is verified only from a locally unpacked environment** | real input-method evidence on Linux now covers IBus/libpinyin and Fcitx5 5.1.7 + libpinyin; the local run used Ubuntu noble packages unpacked under `/tmp/fcitx5-local/root`, while CI installs the system packages `fcitx5 fcitx5-frontend-gtk3 fcitx5-chinese-addons`. Evidence is in [`docs/evidence/linux-fcitx5-ime-20261212/`](docs/evidence/linux-fcitx5-ime-20261212/README.md) and the post-cache re-run in [`docs/evidence/linux-fcitx5-ime-post-cache-20261212/`](docs/evidence/linux-fcitx5-ime-post-cache-20261212/README.md); a physical seat, a desktop Wayland session, a system-installed Fcitx5 state and an unattended IME matrix remain unverified. |
| **Only macOS Metal window text uses a real glyph atlas; Windows DirectWrite/D2D color glyphs write into a DIB and upload the whole frame** | the macOS Cocoa + Metal path rasterizes plain CoreText glyphs into an alpha-only R8 atlas and draws them as textured quads; CoreText color-glyph runs are rasterized separately into premultiplied RGBA `MTLTexture` objects and drawn with the color pipeline/scissor batches. The R8 atlas stores no color and should not be described as color-capable. Linux GTK/GL still uses Pango per-string RGBA textures but now runs fontconfig color-font probing/selection, with real Xvfb + Noto Color Emoji proving simple emoji keep color; without a color font or when probing fails it reports `monochrome`/`fallback` explicitly. Windows text goes through DirectWrite/D2D color glyphs into a 32bpp DIB with GDI as the failure fallback, and D3D11 still uploads the whole-frame DIB rather than a GPU glyph atlas; offscreen GPU still composites text through Cairo, and the macOS CoreGraphics/headless fallback still draws with CoreText in software. Windows DirectWrite color evidence only covers local smoke scenarios and may still differ with fonts/tofu/future versions; Web text is decided by the browser's fonts. |
| **Native form-control interaction is not OS-native controls** | radio/switch/slider/select/tree are all laid out, painted and hit-tested by NaxUI itself; the native select is a compact button/search input plus a painted option layer, and multi-select is painted checkbox rows — not macOS `NSPopUpButton`, a Windows combo box or GTK `GtkComboBox`. macOS and Windows support continuous slider drag; the Linux shim only wires click and keyboard range events and emits no drag events, so no Linux continuous-drag parity is claimed. Tree has no virtualization, multi-select, typeahead or drag-reorder. |
| **Control breadth wave 1 native interaction evidence is macOS arm64 only** | `tests/smoke/controls_wave1_macos_smoke.sh` verifies accordion click/keyboard, the breadcrumb current item, segmented roving/disabled skip, stepper bounds and 28×28 hit areas, rating hover/restore/keyboard, non-focusable avatar/badge/skeleton, Cocoa a11y roles/values and close lifecycle in a real Aqua/Metal window; screenshots `initial.png`, `after-accordion-click.png`, `after-accordion-keys.png`, `after-breadcrumb.png`, `after-segment.png`, `after-stepper.png`, `rating-before-hover.png`, `rating-hover.png`, `rating-restore.png`, `after-rating.png`, `after-skeleton-tab.png` and the app log are in `build-macos/smoke/controls_wave1/`. Windows/Linux only run the shared core, Web ARIA/HTML and CI compilation, with no GUI parity claim. |
| **Wave 1 showcase controls are restricted value semantics** | avatar has initials + a status dot only, with no bitmap/image/clipped-image path; the native breadcrumb keeps the last N items at narrow widths and shows `...`, Web uses flex + `text-overflow:ellipsis`, there is no overflow menu behind `…`, and the separator is fixed ` / ` themed text; skeleton only has line/circle/rect + a 1.6 s pulse, with no shimmer direction/gradient and a static state under reduced motion; rating only has integer stars, with no half stars or drag selection; badge count only shows `max_count+`. |
| **Rich text runs are a paragraph primitive, not an editor** | it only supports flat runs with bold, italic, foreground color, theme token and size; there is no selection/caret or editing and no Markdown/HTML parsing (safe Markdown display is a separate `ui.markdown` node factory); there is no bidi overhaul, remote fonts, underline/link/background, per-run alignment or grapheme-cluster shaping. Line breaking splits greedily by UTF-8 codepoint, so combining marks/emoji ZWJ may be split. macOS arm64 has real Aqua/Metal screenshots; the Linux/Windows styled backends are wired and CI-compiled but have no standalone rich GUI screenshots; the portable/no-styled-hook fallback keeps bold/size/fg but loses italic and accumulates `rich_text_style_loss_count()`. |
| **Safe Markdown is a closed display subset and native links are not activatable** | it only supports ATX headings 1–6 (0–3 leading spaces, a space after `#` when content follows, optional closing `#`), paragraphs, `-`/`*`/`+` bullet lists, numeric `.`/`)` ordered lists with indented nesting, nested `>` quotes, triple-backtick or `~~~` fenced code, single-backtick inline code, `**`/`__` bold, `*`/`_` italic, `[label](dest)` links and ASCII-punctuation backslash escapes. Only `https://`, `http://`, non-empty `mailto:`, `/`, `./`, `../` and `#` are allowed; `javascript:`/`data:`/`vbscript:`/`file:`/`//`/control characters/unknown or malformed schemes fail closed, and unsafe links keep only the label. Raw HTML, HTML entity decoding, tables, images, autolinks, reference links, task lists, setext headings, horizontal rules, CommonMark soft/hard line-break semantics (in-paragraph newlines are preserved literally), syntax highlighting, footnotes, math, arbitrary CSS/scripts, native link activation/navigation and grapheme-cluster rework are explicitly unsupported. macOS arm64 has real Aqua/Metal screenshots (`docs/screenshots/readme/native-markdown.png`, `docs/evidence/markdown/`); Linux/Windows only have shared core + CI compile/static marker evidence, with no GUI parity or link runtime claim; Web three-engine E2E verifies semantic HTML/escaped XSS/URL allowlisting, but Playwright WebKit is not real Safari. |
| **Interactive native overlay evidence covers macOS arm64 and Linux GTK/Xvfb** | `tests/smoke/overlays_macos_smoke.sh` verifies layer paint, public AX role/state and close pruning for modal/popover, keyboard Enter/Space opening with first-item focus and Escape focus restoration, single toast live-region announcement, modal focus trap/restoration, Escape/backdrop, popover edge flip/clamp, scroll follow, clipped triggers, toast queue/replace-oldest/hover pause/expiry and 11 screenshots in a real Aqua/Metal window; `tests/smoke/voiceover_macos_overlay_ax.sh` additionally uses real VoiceOver speech logs to verify exactly one `Draft saved` per independent toast episode. Linux `scripts/audit-linux-orca-a11y.sh` passes dialog open/focus/Escape, hidden dialog/toast, popover/menu roles, toast `Draft saved` and widgets semantic role/focus with real Orca 46.1 under Xvfb/Openbox; evidence in [`docs/evidence/linux-overlay-ax/`](docs/evidence/linux-overlay-ax/). This is AT-SPI/Orca behavior on a simulated seat, not a Metal paint or physical-desktop parity claim. Windows still only runs shared core tests and builds. |
| **Interactive native evidence for tooltips is macOS arm64 only** | `tests/smoke/tooltip_macos_smoke.sh` verifies hover delay, leave/scroll/blur/pointer-down dismissal, clipped triggers, edge flip/clamp, keyboard focus and screenshots in a real Aqua/Metal window; Web is verified by Playwright's three engines; Windows/Linux implement the real mouse-move event path but currently only provide compile/static and shared core evidence, with no interactive GUI parity claim. |
| **SVG is a restricted subset and native raster is macOS arm64 only** | it only supports `svg/g/rect/circle/line/polyline/polygon/path M/L/C/Q/Z`, viewBox, translate/positive-uniform-scale and fill/stroke/stroke-width/opacity; group opacity is a per-shape alpha approximation, not isolated compositing. Linux/Windows native, GPU and portable explicitly return unsupported and draw a placeholder. There is no text, rounded rect, CSS, gradients/filters/masks/clipPath/patterns, images/`use`, animation, fonts, external fetch, nested svg or `preserveAspectRatio` variants, and visual equivalence with browser SVG is not claimed. Web is verified by Playwright's three engines for the restricted subset; native Aqua evidence is `tests/smoke/svg_macos_smoke.sh` and `docs/screenshots/readme/native-svg.png`. |
| **Multi-window runtime evidence covers macOS arm64 and Linux GTK** | macOS `tests/smoke/multiwindow_macos_smoke.sh` opens two real Cocoa windows and verifies independent state, event routing, screenshots and close-one/last-close; Linux GTK3 + `GtkGLArea` `tests/smoke/multiwindow_linux_smoke.sh` opens two real windows under Xvfb and verifies independent per-window GL surfaces/contexts, texture caches, event routing, unchanged B pixels after closing A and exit 0 after closing B, with CI asserting the positive multi-window marker. Windows implements per-window HWND/D3D11/GDI and passes CI compile/static markers, but there is no interactive Windows runtime evidence yet; the X11/EGL and Cairo fallbacks remain id-0 single-window and fail closed explicitly for id > 0; portable fails closed everywhere. |
| **Window state/position/borderless runtime evidence is Linux-only** | `tests/smoke/window_state_linux_smoke.sh` runs under Xvfb + openbox for both GTK and X11 and asserts maximize/restore/minimize/fullscreen/position/borderless. macOS `native/macos.m` now wires `NSWindow` `zoom:`/`miniaturize:`/`toggleFullScreen:`/`setFrameOrigin:` and style-mask switching; Windows `native/win32.c` wires `ShowWindow`/`SetWindowPos`/`WS_POPUP`/`WINDOWPLACEMENT`; the Windows source cross-compiles to an object with zero warnings, but neither platform has a real GUI smoke yet, so no cross-platform parity is claimed. Wayland position/borderless semantics remain unverified. |
| **Monitor/DPI runtime evidence is Linux single-screen only** | `tests/smoke/monitor_linux_smoke.sh` really passes GTK 1x, GTK `GDK_SCALE=2` and X11/XRandR under Xvfb, asserting monitor count, primary index, window monitor, geometry, work area, `scale_milli` and the 1280×1024 physical-size conversion; evidence is in [`docs/evidence/linux-monitor-20261212/`](docs/evidence/linux-monitor-20261212/README.md). Xvfb exposes one virtual screen, so real multi-monitor hotplug/mixed-DPI is unverified. Windows source passes `-Wall -Wextra -Werror` COFF compilation but has no GUI runtime evidence, still reports physical coordinates and lacks per-monitor V2; macOS `NSScreen` source was neither compiled nor run. |
| **Desktop shell runtime evidence is macOS arm64 only** | macOS `tests/smoke/desktop_shell_macos_smoke.sh` verifies `NSStatusItem`/menus, LaunchServices cold/running URLs, `NSDocumentController` recent-document round-trip, `SMAppService` login-item toggle/cleanup, hidden window reopen and tray Quit in a real Aqua session. The Windows tray implements `Shell_NotifyIconW` but CI only has compile/PE/marker evidence; Windows deep-link/recent/start-at-login and the four Linux/portable shell services fail closed explicitly. |
| **`naxui-cli` `screenshot` and `agent` are POSIX-only** | `bin/naxui-cli` implements `screenshot` (offscreen PNG plus optional pixel or byte baseline) and `agent` (`capabilities`/`inspect`/`describe`/`validate`/`screenshot`/`test`, one stable JSON envelope). `scripts/naxui-cli.ps1` still exposes only `init`/`dev`/`doctor`/`test`/`version`/`help`; Windows agents cannot drive `screenshot`/`agent` through PowerShell yet, and the Windows CI smoke makes no claim about them. |

### Other gaps and out of scope

- Event propagation is NaxUI's own hit-path semantics, not a full DOM event system: click goes capture → target → bubble on native pointer, `tap_at` and Web `data-click`, and generic `event_captures`/`event_bubbles` run through `dispatch`/`dispatch_focused`; Web maps pointer lifecycle/wheel/focus/blur but not yet every key event, and HTTP has no cross-request state, so Web pointer capture is browser-side best effort without multi-touch capture. There is no once/passive/AbortSignal, event-priority queue or cross-window propagation. A disabled node skips its own callbacks but its children can still receive events.
- Layout already supports aspect, absolute, sibling z-index, four-edge sticky, horizontal/both-axis scrolling, per-axis wheel/keyboard nested scroll chains, native horizontal/vertical custom scrollbars and row baseline, but it is not full CSS flex/grid: `z()` only orders siblings under one parent and is not a full CSS stacking context (ancestor contexts, 3D/transform or cross-ancestor levels are not handled); sticky only applies to direct scroll children, with no nested sticky or CSS sticky on arbitrary overflow ancestors; baseline only covers row/row wrap and does not emulate CSS baseline in column/grid; Web still uses the browser's native overflow scrollbar with no general CSS scrollbar, inertia/bounce or native theming; real native scrollbar interaction evidence is macOS arm64 Aqua only, while Linux/Windows only cover shared code/CI compilation with no GUI parity claim; nested scrolling does not change `scroll_to`, scroll restoration or the virtual-list materialization contract; the virtual list materializes by visible window, not a lazy node tree.
- Direction-aware layout covers LTR/RTL nearest-ancestor inheritance, start/end logical edges, row/row wrap/grid main-axis mirroring, text start/end alignment and hit/clip/focus on the same geometry; it is not a full Unicode BiDi engine and has no bidi reordering, complex shaping of mixed-direction runs or full CSS `direction`/`unicode-bidi` rules. Restricted transform only supports translate/centered scale/centered rotate in a fixed order without changing layout placeholders; there are no arbitrary matrices, skew, 3D, independent transform-origin, perspective, ancestor transform contexts or full stacking contexts. Transitions only interpolate existing numeric/color/token values and transforms, never layout sizes, and only nodes with explicit `.transition()` participate. Real RTL/transform/transition GUI interaction evidence is captured on macOS arm64 Aqua/Metal, the three Playwright engines and Linux GTK3+GtkGLArea/X11-EGL/Cairo; Windows Win32/DIB now uses the same 1e6 fixed-point affine, local clips and transformed primitives/text, with a pure-C numeric test and a DIB offscreen snapshot smoke, but still lacks interactive GUI click/window-capture evidence; portable remains fail-closed identity and no GUI parity is claimed.
- Form controls only implement the common single-value/single-select/controlled multi-select semantics: radio group roving focus, select search and multi-select are wired, but search only does case-insensitive substring matching, with no async/remote options/fuzzy ranking or per-option disabled multi-select; sliders only have integer steps, and tree only expands visible items with no virtualization/multi-select/drag; these controls also provide no platform-native themed rendering.
- Control breadth wave 1 only implements the value semantics above: avatar has no image path, breadcrumbs have no overflow menu, skeleton has no shimmer/gradient API, rating has no half stars/drag; interactive native evidence is captured only on macOS arm64 Aqua/Metal, while Windows/Linux only have shared core/CI compilation and Web ARIA evidence.
- Animation/theme/image are v1: animation only tweens numbers and colors (opacity, offset, background/foreground/border colors), cannot animate layout sizes and has no full CSS timeline/keyframes authoring API; the theme is a process-global `theme_t` and is not saved per Web session; image fixtures/tests only verify PNG, JPEG decoding and asset MIME paths are wired but have no standalone fixture, and there is no remote authenticated images, icon system or texture atlas. SVG is a separate restricted render node and is neither a general SVG DOM/CSS nor a cross-platform raster; rich text is paragraph runs, not general text layout. Web animation runs through browser CSS keyframes while native repaints on the existing 16 ms event/present loop, so the two do not share a per-frame clock.
- The glyph atlas currently only lands on the macOS Metal window plain-text path; color emoji use a separate RGBA texture cache and do not enter the R8 atlas. Linux native still uses Pango/Cairo per-string RGBA textures, now with fontconfig color-font probing/selection and Xvfb pixel evidence; Windows DirectWrite/D2D color glyphs write straight into a DIB rather than a glyph atlas; offscreen GPU, the macOS CoreGraphics/headless fallback and browser text still use their own software/platform paths.
- Non-text macOS Metal primitives (rectangles, rounded corners, strokes, line segments) are still produced by CoreGraphics into an RGBA software framebuffer, and Metal only uploads the changed background texture; text itself is drawn by atlas glyph quads. The Windows D3D11 path is DirectWrite/D2D or GDI text into a DIB → whole-frame GPU texture upload → flip-model present, with no GPU text or glyph atlas yet.
- Desktop services work per key/focused window: macOS provides `NSMenu`/context menus, `NSOpenPanel`/`NSSavePanel`/`NSAlert`, Carbon global hotkeys and the desktop shell services above; Windows provides Win32 menus/file dialogs/`RegisterHotKey` and the `Shell_NotifyIconW` tray; Linux provides GTK file/message dialogs and X11 `XGrabKey`. macOS desktop shell has real Aqua runtime evidence; the Windows tray only has compile/PE/marker evidence; Windows deep-link/recent/start-at-login and the four Linux shell services are explicitly blocked, Linux GTK menus/notifications are unsupported, Wayland global hotkeys are blocked, Windows notifications are unsupported, and macOS raw non-bundle binary notifications plus deep-link/recent/start-at-login fail closed. Hot reload is still unimplemented; the POSIX updater implements explicit check/stage/apply/rollback/status but has no background scheduling, Windows updater, deltas, key rotation/revocation or automatic restart. Native tar.gz/zip, macOS `.app`/DMG, Linux deb/rpm and Windows per-user NSIS have shipped; MSI/MSIX/AppImage are not provided.
- Overlays are still NaxUI-painted layers, not OS modals/panels: native modals have no `NSModalPanel`/GTK dialog window-level modality, and Web does not use native `<dialog>.showModal()` either. Popovers implement viewport collision, flip, 8 px clamping, explicit placement and scroll follow; the toast stack implements a default limit of 3, `REPLACE_OLDEST`/`QUEUE` overflow policies, a shared clock and hover pause. Grouping/merging toasts by key/level and cross-window/cross-session queue coordination are not implemented; interactive native evidence covers macOS arm64 Aqua (public AX, keyboard and real VoiceOver modal/popover/toast boundaries on 2026-12-09) and Linux GTK/Xvfb (real Orca dialog/toast/popover/menu/focus semantics on 2026-12-12), while Windows only proves compile/static and shared core with no GUI parity claim.
- Web has no external IdP/OIDC/SAML, MFA, password reset, login rate limiting, audit log or multi-tenancy; CSRF is not authentication. Real Safari is only verified in the current macOS Aqua session, and Playwright WebKit cannot replace Safari. Mobile/PWA has real three-engine touch taps at 390×844 plus Chromium touch-drag/safe-area evidence, but it is still not a real device matrix, with no soft keyboard, IME, orientation/zoom or offline cache coverage; native iOS/Android remain blocked by the pinned Nax targets/toolchain.
- Linux/Windows support x86_64 only and macOS supports arm64 only; `naxui-native` is not guaranteed byte-for-byte reproducible, so verification should use the `.sha256` alongside it.
- The native multi-window event loop is still single-threaded; per-window state is isolated but there is no cross-window sync/batching; `signal_t` subscriptions are synchronous calls, and tree diffing plus path-based partial repaint remain unimplemented.

## Repository layout

| Path | Purpose |
| --- | --- |
| `naxui.n`, `package.toml` | Nax package entry, version and package metadata |
| `core/` | core value types, node tree, events, two-phase layout and the `canvas_t` paint contract |
| `native/` | Linux/Windows/macOS native windows, input methods, text, accessibility and the portable ABI shim |
| `gpu/` | EGL/GLES2 offscreen rendering and PNG snapshots |
| `headless/` | window-less node tree/layout box output |
| `web/` | Nax `std/http` server-side HTML, sessions, auth, persistence and the event protocol |
| `webview/` | GTK3/WebKitGTK, Win32/WebView2 and Cocoa/WKWebView adapters |
| `examples/` | counter, todo, showcase, Astryx component gallery, widgets, widgets_web, form_widgets, rich_text, rich_editor, markdown, WebView and bridge examples |
| `bin/naxui-cli` | POSIX entry for the developer CLI; the command name is deliberately distinct from the packaged app's `/usr/bin/naxui` |
| `templates/naxui-cli/` | `counter`, `todo` and `desktop` project scaffolding templates |
| `tests/` | Nax test files, Web/HTTP/HTTPS tests and runtime smokes |
| `scripts/` | Nax bootstrap, builds, tests, packaging, TLS termination, browser tests, plus `naxui-cli.ps1` and the shared `naxui_cli/` implementation |
| `packaging/` | project-owned icons, Linux desktop entry and Windows NSIS templates |
| `docs/` | per-platform bring-up notes, packaging notes, Web security boundary, evidence logs and screenshots |
| `docs/capabilities.md` | detailed core capabilities (moved down from README) |
| `docs/platform-support.md` | platform backend matrix and per-platform evidence boundaries (moved down from README) |
| `docs/screenshots/README.md` | the full screenshot and evidence gallery (moved down from README) |
| `.github/workflows/` | Linux, macOS, Windows and Web CI plus the release workflow |
| `DESIGN.md` | design notes on the node tree, immediate mode, backends and versioning |
| `package.json`, `playwright.config.js` | pinned Playwright Web E2E test configuration |
| `LICENSE` | the MIT license |

## Contributing and license

### Contributing

The repository currently has no `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md` or issue/PR templates, so this document does not describe a contribution process that does not exist; the available collaboration channels are GitHub Issues and Pull Requests. Before submitting a change, at minimum run `./scripts/test-nax.sh` (`scripts/test-nax.ps1` on Windows, `scripts/test-nax-macos.sh` on macOS) plus the smoke relevant to the change; full verification runs through the four CI workflows. See [`docs/api-stability.md`](docs/api-stability.md) for the public API compatibility policy and [`CHANGELOG.md`](CHANGELOG.md) for version changes.

### License

NaxUI uses the **MIT** license; the full text is in [LICENSE](LICENSE). Copyright (c) 2026 ZC Wang. Third-party project names in examples and documentation are used only for comparison and acknowledgement.


