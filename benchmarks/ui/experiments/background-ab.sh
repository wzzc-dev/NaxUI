#!/usr/bin/env bash
set -euo pipefail

BENCH="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(cd "$BENCH/../.." && pwd)"
OUT="${1:?pass an output directory}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/naxui-background-ab.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

python3 - "$ROOT" "$BENCH" "$WORK" "$OUT" <<'PY'
from pathlib import Path
import sys

root, bench, work, output = map(Path, sys.argv[1:])
native = root / "native"
source = (native / "macos.m").read_text()
anchor = "static int nui_update_background_damage(nu_surface_t *surface) {\n"
if source.count(anchor) != 1:
    sys.exit("The full-background control needs the damage-aware renderer.")
source = source.replace(anchor, anchor + "    (void)surface;\n    return 0;\n", 1)
for header in ("glyph_atlas.h", "platform.h"):
    source = source.replace(f'#include "{header}"', f'#include "{native / header}"', 1)
(work / "full-background.m").write_text(source)
wrapper = (bench / "naxui-frames.m").read_text()
(work / "full-frames.m").write_text(wrapper.replace(
    '"../../native/macos.m"', f'"{work / "full-background.m"}"', 1))
(output / "intervention.txt").write_text(
    "Full-background control returns 0 from nui_update_background_damage. "
    "Both variants reuse a bitmap when the rectangle sequence is identical.\n")
PY

for pair in 1 2 3 4; do
    variants=(damage full)
    if (( pair % 2 == 0 )); then variants=(full damage); fi
    for variant in "${variants[@]}"; do
        source="$BENCH/naxui-frames.m"
        if [[ "$variant" == full ]]; then source="$WORK/full-frames.m"; fi
        NAXUI_BENCH_NATIVE_SOURCE="$source" "$BENCH/run-recorded.sh" \
            "$OUT/$pair-$variant" -only naxui -scene grid -runs 1 -warmup 20 -frames 120
    done
done
