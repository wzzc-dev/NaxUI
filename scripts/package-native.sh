#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_require_linux_x86_64
VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/package.toml")"
PLATFORM="linux-x86_64"
if [[ -n "${NAXUI_PLATFORM:-}" && "${NAXUI_PLATFORM}" != "${PLATFORM}" ]]; then
    echo "error: this packaging path only produces ${PLATFORM} artifacts; got NAXUI_PLATFORM=${NAXUI_PLATFORM}" >&2
    echo "       cross-platform packaging needs its own build and runtime evidence." >&2
    exit 2
fi
DIST="$ROOT/dist"
NAME="naxui-native-$VERSION-$PLATFORM"
STAGE="$DIST/$NAME"

bash "$ROOT/scripts/build-native.sh"

rm -rf "$STAGE"
mkdir -p "$STAGE"
cp "$ROOT/native_counter" "$STAGE/naxui-native"
cp "$ROOT/README.md" "$ROOT/DESIGN.md" "$ROOT/package.toml" "$STAGE/"
printf 'NaxUI %s\nplatform: %s\nbackend: linux-gtk3 (runtime verified on Linux)\nbinary: naxui-native\n' \
  "$VERSION" "$PLATFORM" > "$STAGE/BUILD_INFO.txt"
chmod 755 "$STAGE/naxui-native"

tar --sort=name --owner=0 --group=0 --numeric-owner \
  -C "$DIST" -czf "$DIST/$NAME.tar.gz" "$NAME"
rm -rf "$STAGE"

( cd "$DIST" && sha256sum "$NAME.tar.gz" > "$NAME.tar.gz.sha256" )
echo "wrote $DIST/$NAME.tar.gz"
echo "wrote $DIST/$NAME.tar.gz.sha256"
