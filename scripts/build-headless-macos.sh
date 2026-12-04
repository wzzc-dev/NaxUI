#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_macos_build

SOURCE="${1:-$ROOT/examples/headless_report/headless_report.n}"
OUTPUT="${2:-$ROOT/build-macos/headless_report}"

mkdir -p "$(dirname "$OUTPUT")"
cd "$ROOT"
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build --target darwin_arm64 -o "$OUTPUT" "$SOURCE"

file "$OUTPUT"
echo "built $(basename "$OUTPUT") ($(stat -f%z "$OUTPUT") bytes)"
