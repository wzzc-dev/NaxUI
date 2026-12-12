# GL/GPU Primitive Capacity Diagnostics

The native GL renderer and the offscreen GPU backend have fixed-size primitive
queues. Before this diagnostic, overflowing any queue silently dropped the
primitive. Both backends now keep process-wide, cumulative counts for:

| Resource id | Queue | Native GL capacity | GPU capacity |
|---|---|---:|---:|
| `NAXUI_DROP_SHAPES` | rectangles/lines | 8192 | 4096 |
| `NAXUI_DROP_TEXTS` | text commands | 4096 | 2048 |
| `NAXUI_DROP_IMAGES` | image commands | 128 | 128 |
| `NAXUI_DROP_CLIPS` | clip stack | 64 | 32 |

The first overflow for each resource writes one stderr line:

```text
native: GL capacity exceeded: resource=shapes capacity=8192 dropped=1
native: GPU capacity exceeded: resource=texts capacity=2048 dropped=1
```

Later overflows increase the counter without spamming stderr. If any primitive
was dropped, process exit writes one summary:

```text
native: GL dropped primitives: shapes=3 texts=2 images=2 clips=2
native: GPU dropped primitives: shapes=3 texts=2 images=2 clips=2
```

The exit summary uses a compiler destructor rather than `atexit()`. NaxUI's
Linux link command puts libc before the static backend archive, so a direct
`atexit` reference from the archive would remain unresolved.

The C ABI is declared in `native/platform.h`:

```c
unsigned long ng_drop_count(int resource);
int ng_drop_capacity(int resource);
const char *ng_drop_resource_name(int resource);
void ng_drop_print(void);

unsigned long nu_gpu_drop_count(int resource);
int nu_gpu_drop_capacity(int resource);
const char *nu_gpu_drop_resource_name(int resource);
void nu_gpu_drop_print(void);
```

Counts are process-wide, not per-window. `ng_clear()`/frame reset does not
clear them; use them as lifetime diagnostics. Cairo fallback rendering in the
GPU backend is not a fixed-capacity queue and does not produce these drops.

## Repeatable check

The smoke test forces the queue-only test path with `NAXUI_TEST_HOOKS`, so it
does not need EGL, X11, or a real window:

```sh
bash tests/smoke/gpu_capacity_smoke.sh
```

It fills all eight queues to capacity, overflows shapes by 3 and the other
resources by 2, then checks the readable counters, one-time diagnostics, and
exit summaries. Set `NAXUI_KEEP_GPU_CAPACITY_TMP=1` to retain its build/log
directory.

The real EGL/GLES2 link path is also repeatable:

```sh
bash scripts/build-gpu.sh
xvfb-run -a ./gpu_snapshot   # writes ./naxui-gpu.png
```
