# NaxUI, MyGo and GPUI UI benchmark

The December 9, 2026 Mac mini report includes the baseline, the optimization
runs, raw process samples, display state and profiles. The workload uses the
MyGo and GPUI benchmark applications from MyGo commit
`904a74239c5fb0b0d1843abaf6d5aa7c485f3912`.
[Mac mini measurements](results/macmini-2026-12-09/README.md) ·
[Upstream benchmark](https://github.com/egoist/mygo/blob/904a74239c5fb0b0d1843abaf6d5aa7c485f3912/benchmarks/README.md)

| Scene | Content size | Workload |
| --- | ---: | --- |
| `counter` | 360 × 260 | A number and three buttons, measured at startup and while idle |
| `list` | 800 × 600 | 100,000 virtual rows, three labels per row, scrolling 8 points per frame |
| `grid` | 800 × 600 | 600 cells with changing text and background colors |
| `document` | 800 × 600 | 40 paragraphs, about 20,000 characters, with a changing wrap width |

Each framework runs each scene three times in interleaved order. The dynamic
scenes warm up for 20 frames and measure 120. After the counter's first frame,
the runner settles for five seconds and samples the next five seconds. macOS
process accounting includes user and system CPU across all threads. The runner
records startup, idle CPU and physical footprint, CPU per frame, app frame
intervals, sampled peak physical footprint and executable size. NaxUI samples
completed Metal command buffers. MyGo and GPUI sample their render callbacks.

## Run on macOS arm64

The benchmark downloads a checksum-verified Nax `weekly.2026.50` release
archive. GitHub published that weekly on December 8, 2026 at 12:04:49 UTC.
`NAX_ROOT` and `NAX_BIN` can select another installed compiler. Go selects the
version requested by the pinned MyGo checkout. GPUI uses its committed Cargo
lockfile and selects runtime shader compilation when Xcode's `metal` and
`metallib` tools are unavailable. [Nax release](https://github.com/naxlang/nax/releases/tag/weekly.2026.50)

On the Mac mini, export its proxy within the same SSH shell that runs the
benchmark. Leave the desktop unlocked and use the same display mode for each
comparison.

```sh
ssh macmini
cd ~/Code/naxui-ui-benchmark/naxui-src
export http_proxy=http://127.0.0.1:7890 https_proxy=http://127.0.0.1:7890
export HTTP_PROXY="$http_proxy" HTTPS_PROXY="$https_proxy"
export no_proxy=localhost,127.0.0.1,::1 NO_PROXY=localhost,127.0.0.1,::1

./benchmarks/ui/run-recorded.sh build-macos/ui-benchmark
./benchmarks/ui/experiments/run.sh baseline build-macos/ui-baseline
./benchmarks/ui/run.sh -build-dir build-macos/ui-benchmark-bins
./benchmarks/ui/run.sh -only naxui -scene document -runs 1 -warmup 5 -frames 20
```

`run-recorded.sh` captures the complete log, JSON result, normalized samples,
source diff, toolchain and display state. The JSON records the NaxUI source
and workload hashes. The script checks the console session before and after
measurement. `--allow-locked` permits a diagnostic run when paired with
`-only naxui`. App frame intervals vary with display cadence and callback
scheduling. Use the median and per-round range to interpret p99 over 120
frames.

`NAXUI_BENCH_WORKDIR` selects the MyGo checkout cache. Direct calls to `run.sh`
accept `NAXUI_BENCH_OUTPUT` to set the output JSON path. The benchmark attempts
Apple `strip -x` and records the linked executable's size when stripping fails.

## Reproduce the performance and correctness probes

```sh
./benchmarks/ui/experiments/run.sh session
./benchmarks/ui/experiments/run.sh profile document build-macos/ui-profile
./benchmarks/ui/experiments/run.sh wrap-native
./benchmarks/ui/experiments/run.sh background
./benchmarks/ui/experiments/run.sh background-ab build-macos/background-ab
./benchmarks/ui/experiments/run.sh layout-row-ab build-macos/layout-row-ab
./benchmarks/ui/experiments/run.sh idle-wake
./benchmarks/ui/experiments/run.sh verify build-macos/ui-validation
./benchmarks/ui/experiments/run.sh idle > build-macos/idle.json 2> build-macos/idle.log
```

`wrap-native` compares the production breakpoints with independent Core Text
measurements, including bold text, punctuation, narrow rows and shared Unicode
paths. `background` compares complete Core Graphics rasters with the pixels
uploaded to Metal across eight frames, including repeated backgrounds, clipped
color changes, overlapping rounded rectangles and a changing 600-cell grid.
`idle-wake` exercises background signal delivery, same-thread coroutine
scheduling, toast expiry and idle shutdown in a native window.

`baseline` and `idle` check out `0514f3d` in a temporary worktree and use its
source-built compiler and archived benchmark workload.
`NAXUI_BENCH_LEGACY_NAX_ROOT` selects an existing source build.
`background-ab` and `layout-row-ab` also restore the recorded implementation
patches from the report before running the historical comparisons.
`wrap` runs the standalone Core Text timing probe.

`verify` records the unit suites, the wrap and background probes, native macOS
protocols, and interaction checks for the counter, multiple windows, tooltips
and overlays. It uses native windows and sends test events from inside the
process through the smoke build.

For the headless image comparison, run `./scripts/build-native-macos.sh` in
the baseline and candidate worktrees, then run each `build-macos/macos_snapshot`
binary from its own output directory. Compare the two generated
`naxui-native-macos.png` files with `cmp`. Use the source-built `weekly.2026.49`
compiler for `0514f3d`, and either that compiler or `weekly.2026.50` for the
candidate. The [snapshot log](results/macmini-2026-12-09/records/pr-verification/snapshot.log)
records the dimensions and checksums.

To revalidate a saved run against its console log, use the following command.

```sh
python3 ./benchmarks/ui/validate-results.py results.json run.log --samples-output samples.json
```

The repository includes reproductions for the bundled Mach-O linker issue, the test failure exit status issue, and the `quote` identifier compatibility change. [Mach-O linker](issues/nax-weekly-2026-50-darwin-strip.md) · [Test exit status](issues/nax-weekly-2026-50-test-exit-status.md) · [`quote` identifier](issues/nax-weekly-2026-50-quote-identifier.md)
