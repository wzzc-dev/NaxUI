#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOLCHAIN_DIR="${1:-${NAX_TOOLCHAIN_DIR:-$ROOT/.toolchain}}"
TAG="weekly.2026.50"
SHA256="b2698f41c1cc4005069b14ec1fa2069e537913d57baeb3a6ab6a6fca983e0a40"
ARCHIVE="nax-${TAG}-darwin-arm64.tar.gz"
INSTALL_DIR="$TOOLCHAIN_DIR/$TAG"

if [[ "$(uname -s)" != "Darwin" || "$(uname -m)" != "arm64" ]]; then
    printf 'The UI benchmark compiler bootstrap supports macOS arm64 only.\n' >&2
    exit 2
fi

mkdir -p "$INSTALL_DIR"
if [[ ! -f "$INSTALL_DIR/$ARCHIVE" ]]; then
    curl --fail --location --silent --show-error --retry 3 \
        "https://github.com/naxlang/nax/releases/download/$TAG/$ARCHIVE" \
        -o "$INSTALL_DIR/$ARCHIVE.part"
    mv "$INSTALL_DIR/$ARCHIVE.part" "$INSTALL_DIR/$ARCHIVE"
fi

printf '%s  %s\n' "$SHA256" "$INSTALL_DIR/$ARCHIVE" | shasum -a 256 -c -
tar -xzf "$INSTALL_DIR/$ARCHIVE" -C "$INSTALL_DIR"
NAX_ROOT="$INSTALL_DIR/nax" \
    "$INSTALL_DIR/nax/bin/nax" --version
