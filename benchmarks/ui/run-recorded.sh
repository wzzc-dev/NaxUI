#!/usr/bin/env bash
set -euo pipefail

BENCH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$BENCH/../.." && pwd)"
ALLOW_LOCKED=0
if [[ "${1:-}" == "--allow-locked" ]]; then
    ALLOW_LOCKED=1
    shift
fi
OUT="${1:?pass the output directory, optionally preceded by --allow-locked}"
shift
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

session_is_unlocked() {
    grep -Exq 'CGSSessionScreenIsLocked=(0|\(null\))' "$1" &&
        grep -Fxq 'kCGSSessionOnConsoleKey=1' "$1" &&
        grep -Fxq 'kCGSessionLoginDoneKey=1' "$1"
}

{
    date -u '+%Y-%m-%dT%H:%M:%SZ'
    sw_vers
    sysctl hw.model hw.memsize machdep.cpu.brand_string
    xcrun clang --version
} > "$OUT/system.txt"
git -C "$ROOT" diff --binary HEAD -- core desktop native package.toml \
    > "$OUT/implementation.diff"

"$BENCH/experiments/run.sh" session | tee "$OUT/display-before.txt"
if [[ "$ALLOW_LOCKED" == 0 ]] && ! session_is_unlocked "$OUT/display-before.txt"; then
    echo 'An unlocked console session is required for the three-framework comparison.' >&2
    exit 2
fi

result=0
NAXUI_BENCH_OUTPUT="$OUT/results.json" \
    caffeinate -di "$BENCH/run.sh" "$@" 2>&1 | tee "$OUT/run.log" || result=$?
"$BENCH/experiments/run.sh" session | tee "$OUT/display-after.txt"
if [[ "$result" != 0 ]]; then exit "$result"; fi
python3 "$BENCH/validate-results.py" "$OUT/results.json" "$OUT/run.log" \
    --samples-output "$OUT/samples.json"
if [[ "$ALLOW_LOCKED" == 0 ]] && ! session_is_unlocked "$OUT/display-after.txt"; then
    echo 'The console locked during the run. Keep this result as a diagnostic.' >&2
    exit 2
fi
