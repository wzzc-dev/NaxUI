# Linux native transform evidence (2026-12-12)

Baseline: `main` / `0fa6e7e`, Linux x86_64, Xvfb + llvmpipe.

## Command

```bash
cd /home/chuang/Code/NaxUI
bash tests/smoke/transform_linux_smoke.sh
```

The smoke builds `tests/smoke/x11_capture.c`, opens the real
`examples/transform_probe/transform_probe.n` window once per backend under
Xvfb, samples pixels, and clicks the transformed button with `xdotool`.

## Result

`summary.txt`:

```text
gtk=PASS
x11=PASS
cairo=PASS
```

Exit code `0`. Every sampled pixel matched the expected color for translate,
90-degree rotation, centered 0.5x scale, nested transforms, root background, and
the translated button. The transformed button produced stable `click=1` and
`click=2` on all three backends.

Each backend directory contains:

- `window.png`: captured X11 window
- `samples.txt`: exact sampled coordinates and RGB values
- `app.out` / `app.err`: application markers and backend diagnostics

## Backends

- `gtk`: GTK3 + `GtkGLArea`; `native/gl.c` applies the fixed-point CTM to
  shape/line/text/image vertices.
- `x11`: X11 + EGL/GLES2; the same GL path.
- `cairo`: Cairo fallback; `native/shim.c` uses
  `cairo_save`/`cairo_transform`/`cairo_restore`.

## Limits

- Rotated GL clips use a conservative transformed AABB, not an exact rotated
  clip.
- GL text is rasterized at its original size and transformed as a texture quad;
  enlargement is sampled, not re-shaped or re-hinted.
- Cairo text follows the CTM, so hinting may differ from untransformed text.
- Only translate, centered rotation, and uniform centered scale are supported.
  Arbitrary matrices, skew, 3D, and cross-backend pixel parity are not claimed.
