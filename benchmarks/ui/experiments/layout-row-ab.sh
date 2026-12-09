#!/usr/bin/env bash
set -euo pipefail

EXPERIMENTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BENCH="$(dirname "$EXPERIMENTS")"
ROOT="$(cd "$BENCH/../.." && pwd)"
OUT="${1:?pass an output directory}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/naxui-layout-row.XXXXXX")"
GENERIC_ROOT="$WORK/generic"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

cleanup() {
    git -C "$ROOT" worktree remove --force "$GENERIC_ROOT" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

git -C "$ROOT" worktree add --detach "$GENERIC_ROOT" HEAD
rsync -a --exclude=.git --exclude=.toolchain --exclude=build-macos \
    "$ROOT/" "$GENERIC_ROOT/"
python3 - "$GENERIC_ROOT/core/layout.n" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
source = path.read_text()
start = source.index("fn node_t.fixed_text_row(self):bool {")
end = source.index("\nfn main_base", start)
path.write_text(source[:start] + "fn node_t.fixed_text_row(self):bool {\n    return false\n}\n" + source[end:])
PY

for pair in 1 2 3 4; do
    variants=(optimized generic)
    if (( pair % 2 == 0 )); then variants=(generic optimized); fi
    for variant in "${variants[@]}"; do
        variant_root="$ROOT"
        if [[ "$variant" == generic ]]; then variant_root="$GENERIC_ROOT"; fi
        for scene in list grid; do
            "$variant_root/benchmarks/ui/run-recorded.sh" \
                "$OUT/$pair-$variant-$scene" \
                -only naxui -scene "$scene" -runs 1 -warmup 20 -frames 120
        done
    done
done
