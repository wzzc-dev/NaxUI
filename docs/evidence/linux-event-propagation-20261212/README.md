# Linux event propagation evidence (2026-12-12)

Real Linux GUI run of the shared click-propagation path on `main`:
`capture -> target local action -> bubble`, with a capture callback that calls
`propagation_t.stop()` before the target and bubble run.

## What was run

- Host: Linux x86_64, Xvfb virtual display (`900x700x24`).
- Binaries: `examples/event_probe/event_probe.n` built by
  `scripts/build-native.sh` with the pinned Nax toolchain.
- Backends: GTK3 + `GtkGLArea` and X11 + EGL/GLES2, selected by the same
  runtime backend switch used by the native smoke suite.
- Input: real X11 pointer clicks delivered by `xdotool`, first on the `Normal`
  button at window coordinates `(120, 100)`, then on the `Blocked` button at
  `(120, 170)`. The window is focused before each click; both coordinates are
  window-relative and were chosen after accounting for the window decoration.
- Assertions: the suite requires exactly two ancestor capture callbacks, in
  order; `Normal` must emit local then bubble; `Blocked` must stop during
  capture and must emit neither local nor bubble.

## Result

```text
gtk-window=2097155
gtk-event-propagation=PASS
x11-window=4194305
x11-event-propagation=PASS
event-linux-smoke PASS
```

Both backends produced the following propagation lines (the current probe no
longer emits the earlier `preview hit-...` diagnostic; it was not part of the
pass condition):

```text
[event-probe] ready
[event-probe] capture path=0.0.0 x=120 y=100
[event-probe] local normal
[event-probe] bubble path=0.0.0
[event-probe] capture path=0.0.1 x=120 y=170
```

No `local blocked` and no `bubble path=0.0.1` line was emitted. The GTK run
used the `native: GTK3 + GtkGLArea window backend` path; the X11 run used
`native: EGL/GLES2 window backend`. The X11 stderr contains the expected
Mesa `DRI3` warnings because Xvfb has no hardware DRI3 device.

The suite was rerun after the current `core/layout.n` changes with the same
`xdotool` coordinates and asserted the same result. The rerun log is
`smoke-rerun.log`; the raw backend output is `gtk-rerun.out`,
`gtk-rerun.err`, `x11-rerun.out`, and `x11-rerun.err`.

## Files

- `gtk.out`, `gtk.err`: GTK backend stdout/stderr.
- `x11.out`, `x11.err`: X11 backend stdout/stderr.
- `build.log`: native build log for the probe.
- `smoke.log`: complete smoke-script output including backend/window IDs.
- `smoke-rerun.log`, `gtk-rerun.*`, `x11-rerun.*`: later rerun against the
  current tree; same PASS assertions and backend/window IDs.
- `tests-events-n.log`: shared event unit suite output.

Both the native build and the smoke script exited `0`. The build log contains
only the pinned toolchain's `acosw.S.o` GNU-stack linker warning.

## Scope

This is Linux GTK/X11 runtime evidence only. It does not claim Windows or
macOS GUI behavior, and it does not replace the shared-core tests for key,
pointer, disabled-ancestor, invalid-path, stopped-tap and Web `data-click`
cases in `tests/events/events.n`.
