#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_linux_build
SOURCE="${1:-$ROOT/examples/headless_report/headless_report.n}"
OUTPUT="${2:-$ROOT/headless_report}"

cd "$ROOT"
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$SOURCE" -o "$OUTPUT"
