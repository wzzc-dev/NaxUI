#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"

NAX_TARGET_ARGS=()
case "$(uname -s):$(uname -m)" in
    Linux:x86_64)
        naxui_init_linux_build
        ;;
    Darwin:arm64)
        naxui_init_macos_build
        NAX_TARGET_ARGS=(--target darwin_arm64)
        ;;
    *)
        echo "error: the Web target is validated only on Linux x86_64 and macOS arm64." >&2
        echo "       This host reports $(uname -s) $(uname -m)" >&2
        exit 2
        ;;
esac

SOURCE="${1:-$ROOT/examples/web_counter/web_counter.n}"
OUTPUT="${2:-$ROOT/web_counter}"
WORKDIR="${NAXUI_PROJECT_DIR:-$ROOT}"
if [[ ! -d "$WORKDIR" ]]; then
    echo "error: NAXUI_PROJECT_DIR does not exist: $WORKDIR" >&2
    exit 2
fi
WORKDIR="$(cd "$WORKDIR" && pwd -P)"
case "$SOURCE" in
    /*) ;;
    *) SOURCE="$WORKDIR/$SOURCE" ;;
esac
case "$OUTPUT" in
    /*) ;;
    *) OUTPUT="$WORKDIR/$OUTPUT" ;;
esac
mkdir -p "$(dirname "$OUTPUT")"

cd "$WORKDIR"
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" build ${NAX_TARGET_ARGS[@]+"${NAX_TARGET_ARGS[@]}"} \
    "$SOURCE" -o "$OUTPUT"
