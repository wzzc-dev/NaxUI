# Linux runtime P3: real IBus/libpinyin, AT-SPI, GPU/Wayland evidence

Base: `29446cf5e62616d59f33bbf37596ad63b8fca71a` (latest `origin/main`; Web P3 #15 merged)
Head: `wzzc-dev/naxui-linux-runtime-p3`
Scope: Linux native backend, tests, CI and bring-up docs only. No merge.
Rebase: Linux P3 was replayed onto `29446cf`; the `README.md` conflict keeps
main's Web P3 auth/session documentation alongside the Linux P3 IME/AT-SPI/GPU
limits, and all Linux checks below were re-run after the rebase.

## What changed

- Added a real GTK3/ATK accessibility bridge in `native/atspi.c`: the
  `_NAXUI_A11Y` semantic JSON becomes a `GtkWidgetAccessible` tree with
  `AtkAction`, `AtkText`, `AtkValue` and `AtkComponent`; a synthesized
  `click` action re-enters the native event loop.
- `native/shim.c` now uses an accessible `NaxGLArea` when GTK/ATK development
  headers are available, traces real preedit/commit callbacks under
  `NAXUI_IME_TRACE`, and keeps the existing `dlopen` GTK fallback.
- `scripts/build-native.sh` detects `gtk+-3.0`/`atk` with `pkg-config` and
  compiles/links the ATK bridge only when available.
- `native/gl.c` logs `GL_VENDOR`/`GL_RENDERER` under `NAXUI_GL_DEBUG`.
- Added `tests/smoke/real_ime_smoke.sh` (real IBus/libpinyin under Xvfb +
  D-Bus + xdotool), `tests/smoke/atspi_smoke.sh` + pyatspi probe (tree,
  value, action), `tests/smoke/egl_probe.c`, and
  `tests/smoke/gpu_wayland_harness.sh` (hardware probe or explicit blockers).
- Updated `tests/native_a11y_guest/native_a11y_guest.n` to make the button
  increment a real signal, so AT-SPI action verification observes 41 → 42.
- Updated `.github/workflows/linux.yml`, `docs/linux-bringup.md`, `README.md`,
  and checked-in evidence under `docs/evidence/linux-runtime-p3/` and
  `docs/screenshots/linux/`.

## Verification

All commands below were re-run after the rebase on the Linux evidence host
(Ubuntu 24.04, kernel 6.8.0-147-generic). IME and AT-SPI evidence ran in a
disposable Ubuntu 24.04 container because the host has no `sudo`; Wayland
evidence used host Weston 13.

| Check | Result |
| --- | --- |
| `scripts/test-nax.sh` | `tests/tests.n` 41/41; `tests/alignment/alignment.n` 9/9 |
| `tests/smoke/native_smoke.sh` | GTK3 + GtkGLArea X11; resize/expose framebuffer non-empty |
| `tests/smoke/webview_smoke.sh` | WebKitGTK 4.1 page, JS eval, bidirectional messages, PNG |
| `tests/smoke/gtk_ime_a11y_smoke.sh` | existing GTK signal + `_NAXUI_A11Y` smoke passes |
| `tests/smoke/wayland_smoke.sh` | Weston nested Wayland; native and WebView report `wayland-*` |
| `tests/smoke/real_ime_smoke.sh` | IBus `libpinyin`: preedit `年`→`你好`, commit `你好` bytes=6, value `你好`, caret/selection cut to `你` |
| `tests/smoke/atspi_smoke.sh` | AT-SPI tree sees frame/panel/status/entry/button; entry `名字` value `你好 42`; `click` action 41 → 42 |
| `tests/smoke/gpu_wayland_harness.sh` | `card0=bochs-drm`, no `renderD*`, no seat, renderer `llvmpipe`; `mode=blocked status=software` |

Key evidence:

- `docs/evidence/linux-runtime-p3/real-ime-native.log`
- `docs/evidence/linux-runtime-p3/real-ime-ibus.log`
- `docs/evidence/linux-runtime-p3/atspi-tree.log`
- `docs/evidence/linux-runtime-p3/gpu-host-probe.txt`
- `docs/screenshots/linux/linux-ibus-libpinyin-preedit.png`
- `docs/screenshots/linux/linux-ibus-libpinyin-commit.png`
- `docs/screenshots/linux/linux-atspi-native.png`

## Limits

- Real IBus/libpinyin is verified, but under Xvfb with a simulated seat;
  Fcitx5 and a physical desktop session are not verified.
- AT-SPI tree/value/action is verified with pyatspi; no Orca end-to-end
  screen-reader run and no Wayland AT-SPI run are claimed.
- This host has `/dev/dri/card0` backed by `bochs-drm`, no `renderD*`, no DRM
  seat, and llvmpipe EGL, so no hardware GPU/DRM Wayland evidence is claimed.
  `gpu_wayland_harness.sh --require-hardware` exits 3 on this host; a GPU host
  gets a reproducible harness.

## Reproduce

Install the packages listed in `docs/linux-bringup.md` section 2, then:

```bash
./scripts/test-nax.sh
./scripts/build-native.sh
./tests/smoke/native_smoke.sh
./tests/smoke/webview_smoke.sh
./tests/smoke/gtk_ime_a11y_smoke.sh
NAXUI_REAL_IME_ARTIFACT_DIR=docs/evidence/linux-runtime-p3 ./tests/smoke/real_ime_smoke.sh
NAXUI_ATSPI_ARTIFACT_DIR=docs/evidence/linux-runtime-p3 ./tests/smoke/atspi_smoke.sh
NAXUI_GPU_WAYLAND_ARTIFACT_DIR=docs/evidence/linux-runtime-p3 ./tests/smoke/gpu_wayland_harness.sh
./tests/smoke/wayland_smoke.sh
```

CI installs the same IBus/AT-SPI/GTK development packages and runs the new
smokes plus the GPU host probe (software-blocked on a GPU-less runner), keeping
the existing X11/GTK/WebView/Wayland checks.
