#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "usage: $0 <artifact.tar.gz|artifact.zip> [artifact.sha256]" >&2
    exit 2
fi

ARTIFACT="$1"
CHECKSUM="${2:-$ARTIFACT.sha256}"
ARTIFACT_DIR="$(cd "$(dirname "$ARTIFACT")" && pwd)"
ARTIFACT_NAME="$(basename "$ARTIFACT")"
CHECKSUM_NAME="$(basename "$CHECKSUM")"

if [[ ! -f "$ARTIFACT" ]]; then
    echo "error: artifact not found: $ARTIFACT" >&2
    exit 2
fi
if [[ ! -f "$CHECKSUM" ]]; then
    echo "error: checksum not found: $CHECKSUM" >&2
    exit 2
fi

(
    cd "$ARTIFACT_DIR"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum -c "$CHECKSUM_NAME"
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 -c "$CHECKSUM_NAME"
    else
        echo "error: sha256sum or shasum is required" >&2
        exit 2
    fi
)

WORK_DIR="$(mktemp -d)"
cleanup() {
    find "$WORK_DIR" -depth -delete 2>/dev/null || true
}
trap cleanup EXIT

case "$ARTIFACT_NAME" in
    *.tar.gz)
        tar -xzf "$ARTIFACT" -C "$WORK_DIR"
        ;;
    *.zip)
        if ! command -v unzip >/dev/null 2>&1; then
            echo "error: unzip is required to verify Windows artifacts" >&2
            exit 2
        fi
        unzip -q "$ARTIFACT" -d "$WORK_DIR"
        ;;
    *)
        echo "error: unsupported artifact extension: $ARTIFACT_NAME" >&2
        exit 2
        ;;
esac

ROOT_DIR="$(find "$WORK_DIR" -mindepth 1 -maxdepth 1 -type d -print -quit)"
if [[ -z "$ROOT_DIR" ]]; then
    echo "error: artifact does not contain a top-level directory" >&2
    exit 1
fi

if [[ -f "$ROOT_DIR/naxui-native" ]]; then
    BINARY="$ROOT_DIR/naxui-native"
elif [[ -f "$ROOT_DIR/naxui-native.exe" ]]; then
    BINARY="$ROOT_DIR/naxui-native.exe"
else
    echo "error: artifact is missing naxui-native or naxui-native.exe" >&2
    exit 1
fi

for file_name in BUILD_INFO DESIGN.md README.md package.toml; do
    if [[ ! -f "$ROOT_DIR/$file_name" ]]; then
        echo "error: artifact is missing $file_name" >&2
        exit 1
    fi
done

VERSION="$(sed -n 's/^version: //p' "$ROOT_DIR/BUILD_INFO")"
PLATFORM="$(sed -n 's/^platform: //p' "$ROOT_DIR/BUILD_INFO")"
BACKEND="$(sed -n 's/^backend: //p' "$ROOT_DIR/BUILD_INFO")"
SIGNING="$(sed -n 's/^signing: //p' "$ROOT_DIR/BUILD_INFO")"

if [[ -z "$VERSION" || -z "$PLATFORM" || -z "$BACKEND" || -z "$SIGNING" ]]; then
    echo "error: BUILD_INFO is missing required fields" >&2
    exit 1
fi
if [[ "$ARTIFACT_NAME" != *"$VERSION"* || "$ARTIFACT_NAME" != *"$PLATFORM"* ]]; then
    echo "error: artifact name does not match BUILD_INFO version/platform" >&2
    exit 1
fi
if ! grep -aF "$BACKEND" "$BINARY" >/dev/null 2>&1; then
    echo "error: binary does not contain backend marker $BACKEND" >&2
    exit 1
fi

echo "verified $ARTIFACT_NAME"
echo "  version: $VERSION"
echo "  platform: $PLATFORM"
echo "  backend: $BACKEND"
echo "  signing: $SIGNING"
