#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_linux_build
SOURCE="${1:-$ROOT/examples/webview_demo/webview_demo.n}"
OUTPUT="${2:-$ROOT/webview_demo}"

mkdir -p "$ROOT/webview/lib"
gcc -O2 -fPIC -c "$ROOT/webview/shim.c" -o "$ROOT/webview/shim.o"
ar rcs "$ROOT/webview/lib/libnaxui_webview.a" "$ROOT/webview/shim.o"

cd "$ROOT"
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$SOURCE" -o "$OUTPUT" \
  --ld "$NAX_LD" \
  --ldflags "-lc -ldl $ROOT/webview/lib/libnaxui_webview.a -dynamic-linker $NAX_DYNAMIC_LINKER"
