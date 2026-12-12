# Linux monitor/DPI enumeration evidence (2026-12-12)

Baseline: `main` / `0fa6e7e`, Linux x86_64, Xvfb + GTK3 3.24.41.

## Command

```bash
cd /home/chuang/Code/NaxUI
export PKG_CONFIG_PATH=/tmp/naxui-gtk-dev/root/usr/lib/x86_64-linux-gnu/pkgconfig
export NAXUI_BUILD_SUPPORT_BINARIES=0
bash scripts/build-native.sh \
  examples/monitor_probe/monitor_probe.n build-linux/monitor_probe

NAXUI_MONITOR_PROBE="$PWD/build-linux/monitor_probe" \
NAXUI_MONITOR_SMOKE_OUTDIR="$PWD/docs/evidence/linux-monitor-20261212" \
  bash tests/smoke/monitor_linux_smoke.sh
```

The smoke starts Xvfb with one `1280x1024x24` screen and runs the same real
window probe through three paths:

- `gtk-1x`: GTK3/Gdk monitor enumeration at scale 1
- `gtk-2x`: GTK3/Gdk with `GDK_SCALE=2`
- `x11-1x`: X11/EGL with the XRandR 1.5 fallback

## Result

Exit code `0`, `monitor-smoke: status=pass`.

```text
PASS: gtk-1x summary count=1 primary=0 window_monitor=0 scale=1000
PASS: gtk-1x monitor valid=1 primary=1
PASS: gtk-1x scale_milli=1000
PASS: gtk-1x physical=1280 x 1024 logical=1280 x 1024
PASS: gtk-1x workarea=0,0 1280x1024
PASS: gtk-2x summary count=1 primary=0 window_monitor=0 scale=2000
PASS: gtk-2x monitor valid=1 primary=1
PASS: gtk-2x scale_milli=2000
PASS: gtk-2x physical=1280 x 1024 logical=640 x 512
PASS: gtk-2x workarea=0,0 640x512
PASS: x11-1x summary count=1 primary=0 window_monitor=0 scale=1000
PASS: x11-1x monitor valid=1 primary=1
PASS: x11-1x scale_milli=1000
PASS: x11-1x physical=1280 x 1024 logical=1280 x 1024
PASS: x11-1x workarea=0,0 1280x1024
```

Raw per-case output is in `gtk-1x/`, `gtk-2x/` and `x11-1x/`:

- `app.out`: monitor count, primary index, window monitor, window scale and
  per-monitor geometry/work area/scale/validity
- `app.err`: backend selection and the Xvfb EGL software-rendering warning
- `stdout.txt` / `stderr.txt`: complete smoke stdout/stderr with an explicit
  probe path
- `stdout-default.txt` / `stderr-default.txt`: the same pass using the
  script's default `build-linux/monitor_probe` path
- `build-support.log`: the default support-binary build, including
  `build-linux/monitor_probe`
- `tests-tests-n.log`: the shared Nax baseline, **43/43**, exit `0`
- `portable-syntax.log`, `gtk-shim-compile.log`,
  `win32-strict-compile.log`: the three compile gates above, all exit `0`

The `gtk-2x` run reports Gdk logical geometry `640x512` with
`scale_milli=2000`; multiplying by the scale gives the `1280x1024` Xvfb
physical screen. This verifies that the scale contract is exposed rather than
silently baking physical pixels into layout coordinates.

## Compile checks

The same monitor code passed:

```bash
gcc -fsyntax-only -std=c11 -Wall -Wextra native/portable.c
gcc -O2 -Wall -Wextra -fPIC -DNAXUI_GTK_A11Y \
  $(pkg-config --cflags gtk+-3.0 atk) -c native/shim.c -o /tmp/naxui-shim-monitor.o
/tmp/zig-tool/zig-x86_64-linux-0.14.1/zig cc \
  -target x86_64-windows-gnu -c -std=c11 -Wall -Wextra -Werror \
  native/win32.c -o /tmp/naxui-win32-monitor-strict.obj
```

All exited `0`. The Win32 object is an Intel amd64 COFF object. This is
compile-only evidence, not Windows GUI runtime evidence.

## Limits

- Xvfb exposes one screen. The smoke proves enumeration and scale plumbing,
  not real multi-monitor placement, hotplug, or mixed-DPI behavior.
- `GDK_SCALE=2` simulates a 2x scale factor on one virtual screen; it is not a
  physical HiDPI panel.
- XRandR does not expose dock/taskbar insets, so the X11 work area is
  explicitly the monitor rectangle. No taskbar inset is fabricated.
- Windows source cross-compiles with warnings denied, but there is no Windows
  GUI runtime evidence. Its DPI-aware Win32 coordinate space remains physical
  until per-monitor V2 conversion is implemented.
- macOS monitor code is present but was neither compiled nor run on this host.
