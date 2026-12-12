# NaxUI fuzz and sanitizer corpus

`scripts/test-sanitizers.sh` builds a standalone image-decoder harness with
ASan/UBSan and runs deterministic truncations, bit flips, crafted headers and
20,000 pseudo-random byte streams. It also runs the diagnostics smoke test and
the Win32 transform-arithmetic smoke under sanitizers. The job needs only a C
compiler and does not require the pinned Nax toolchain, X11 or a display.

The Nax-level corpus lives in `fuzz.n` and is included in
`scripts/test-nax.sh`. It covers malformed/truncated SVG, Markdown and rich
editor payloads plus HTML escaping and serializer edge cases. The inputs are
deterministic, so failures are reproducible without a separate corpus
directory.

Run a smaller local pass with:

```sh
./scripts/test-sanitizers.sh 2000
```

`NAXUI_FUZZ_ITERS` and `NAXUI_SANITIZER_BUILD_DIR` override the iteration count
and output directory. A decoded image must always have positive dimensions and
a non-null RGBA buffer; malformed input must return 0 rather than leaking or
crashing.
