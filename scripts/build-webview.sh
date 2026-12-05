#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
SOURCE="${1:-$ROOT/examples/webview_demo/webview_demo.n}"
OUTPUT="${2:-$ROOT/webview_demo}"

case "$(uname -s):$(uname -m)" in
    Linux:x86_64)
        naxui_init_linux_build

        mkdir -p "$ROOT/webview/lib"
        gcc -O2 -fPIC -c "$ROOT/webview/shim.c" -o "$ROOT/webview/shim.o"
        ar rcs "$ROOT/webview/lib/libnaxui_webview.a" "$ROOT/webview/shim.o"

        cd "$ROOT"
        NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build "$SOURCE" -o "$OUTPUT" \
          --ld "$NAX_LD" \
          --ldflags "-lc -ldl $ROOT/webview/lib/libnaxui_webview.a -dynamic-linker $NAX_DYNAMIC_LINKER"
        ;;
    Darwin:arm64)
        naxui_init_macos_build
        OBJ_DIR="$ROOT/webview/lib"
        OBJ="$OBJ_DIR/macos.o"
        mkdir -p "$OBJ_DIR" "$(dirname "$OUTPUT")"

        echo "== compile Objective-C WKWebView backend =="
        xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra \
            -Wno-unused-parameter \
            -c "$ROOT/webview/macos.m" -o "$OBJ"

        cd "$ROOT"
        echo "== link $(basename "$OUTPUT") =="
        NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build --target darwin_arm64 \
            -o "$OUTPUT" \
            --ldflags "$OBJ -framework Cocoa -framework Foundation -framework WebKit -framework CoreGraphics -lobjc" \
            "$SOURCE"
        file "$OUTPUT"
        file "$OUTPUT" | grep -F "Mach-O 64-bit executable arm64"
        strings "$OUTPUT" | grep -F "webview-macos-wkwebview" >/dev/null
        echo "built $(basename "$OUTPUT") ($(stat -f%z "$OUTPUT") bytes)"
        ;;
    *)
        echo "error: the WebView target is validated only on Linux x86_64 and macOS arm64." >&2
        echo "       This host reports $(uname -s) $(uname -m)" >&2
        exit 2
        ;;
esac
