#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"

HOST_OS="$(uname -s)"
HOST_ARCH="$(uname -m)"
VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/package.toml")"
DIST="$ROOT/dist"
SIGNING_REQUIRED="${NAXUI_REQUIRE_SIGNING:-0}"
SIGNING_STATE=""

case "${HOST_OS}:${HOST_ARCH}" in
    Linux:x86_64)
        PLATFORM="linux-x86_64"
        BACKEND="linux-gtk3"
        BUILD_SCRIPT="$ROOT/scripts/build-native.sh"
        BUILT_BINARY="$ROOT/native_counter"
        BINARY_NAME="naxui-native"
        ARCHIVE_KIND="tar.gz"
        ;;
    Darwin:arm64)
        PLATFORM="macos-arm64"
        BACKEND="macos-cocoa-metal-coregraphics"
        BUILD_SCRIPT="$ROOT/scripts/build-native-macos.sh"
        BUILT_BINARY="$ROOT/build-macos/native_counter"
        BINARY_NAME="naxui-native"
        ARCHIVE_KIND="tar.gz"
        ;;
    *)
        echo "error: native packaging is implemented only for Linux x86_64 and macOS arm64." >&2
        echo "       On Windows run: pwsh -NoProfile -File scripts/package-native.ps1" >&2
        echo "       This host reports ${HOST_OS} ${HOST_ARCH}." >&2
        exit 2
        ;;
esac

if [[ -n "${NAXUI_PLATFORM:-}" && "${NAXUI_PLATFORM}" != "${PLATFORM}" ]]; then
    echo "error: this host produces ${PLATFORM} artifacts; got NAXUI_PLATFORM=${NAXUI_PLATFORM}" >&2
    exit 2
fi
if [[ -z "$VERSION" ]]; then
    echo "error: could not read version from package.toml" >&2
    exit 2
fi

case "${SIGNING_REQUIRED}" in
    0|false|no) SIGNING_REQUIRED=0 ;;
    1|true|yes) SIGNING_REQUIRED=1 ;;
    *)
        echo "error: NAXUI_REQUIRE_SIGNING must be 0 or 1" >&2
        exit 2
        ;;
esac

NAME="naxui-native-${VERSION}-${PLATFORM}"
STAGE="$DIST/$NAME"
ARCHIVE="$DIST/$NAME.${ARCHIVE_KIND}"
CHECKSUM="$ARCHIVE.sha256"

sign_macos_binary() {
    local binary="$1"
    local identity="${NAXUI_MACOS_SIGNING_IDENTITY:-}"
    local codesign_tool="${NAXUI_MACOS_CODESIGN:-}"

    if [[ -n "$identity" ]]; then
        if [[ -z "$codesign_tool" ]]; then
            codesign_tool="$(command -v codesign || true)"
        fi
        if [[ -z "$codesign_tool" || ! -x "$codesign_tool" ]]; then
            echo "error: codesign is required because NAXUI_MACOS_SIGNING_IDENTITY is set." >&2
            exit 1
        fi
        echo "signing macOS binary with codesign"
        if ! "$codesign_tool" --force --sign "$identity" "$binary"; then
            echo "error: codesign failed; refusing to package an unsigned artifact" >&2
            exit 1
        fi
        if ! "$codesign_tool" --verify --strict --verbose=2 "$binary"; then
            echo "error: codesign verification failed" >&2
            exit 1
        fi
        SIGNING_STATE="signed (codesign verify passed; notarization not performed)"
    elif (( SIGNING_REQUIRED )); then
        echo "error: NAXUI_REQUIRE_SIGNING=1 but NAXUI_MACOS_SIGNING_IDENTITY is not set." >&2
        exit 1
    else
        SIGNING_STATE="skipped (NAXUI_MACOS_SIGNING_IDENTITY not configured)"
    fi
}

write_checksum() {
    local archive_name
    archive_name="$(basename "$ARCHIVE")"
    (
        cd "$DIST"
        if command -v sha256sum >/dev/null 2>&1; then
            sha256sum "$archive_name" > "$archive_name.sha256"
        elif command -v shasum >/dev/null 2>&1; then
            shasum -a 256 "$archive_name" > "$archive_name.sha256"
        else
            echo "error: sha256sum or shasum is required" >&2
            exit 2
        fi
    )
}

verify_checksum() {
    local archive_name
    archive_name="$(basename "$ARCHIVE")"
    (
        cd "$DIST"
        if command -v sha256sum >/dev/null 2>&1; then
            sha256sum -c "$archive_name.sha256"
        else
            shasum -a 256 -c "$archive_name.sha256"
        fi
    )
}

archive_tar_gz() {
    if [[ "$HOST_OS" == "Linux" ]]; then
        tar --format=ustar --sort=name --mtime='@946684800' --owner=0 --group=0 --numeric-owner \
            -C "$DIST" -cf - "$NAME" | gzip -n > "$ARCHIVE"
    else
        (
            cd "$DIST"
            find "$NAME" -print | LC_ALL=C sort | \
                env COPYFILE_DISABLE=1 tar --format=ustar --no-recursion \
                    --uid 0 --gid 0 --uname root --gname root \
                    -cf - -T - | gzip -n > "$ARCHIVE"
        )
    fi
}

verify_archive_contents() {
    local entries
    entries="$(tar -tzf "$ARCHIVE")"
    for file_name in BUILD_INFO DESIGN.md README.md package.toml "$BINARY_NAME"; do
        if ! printf '%s\n' "$entries" | grep -Fxq "$NAME/$file_name"; then
            echo "error: archive is missing $NAME/$file_name" >&2
            exit 1
        fi
    done
    grep -q "^version: ${VERSION}$" "$STAGE/BUILD_INFO"
    grep -q "^platform: ${PLATFORM}$" "$STAGE/BUILD_INFO"
    grep -q "^backend: ${BACKEND}$" "$STAGE/BUILD_INFO"
    grep -q "^signing: " "$STAGE/BUILD_INFO"
    if ! grep -aF "$BACKEND" "$STAGE/$BINARY_NAME" >/dev/null 2>&1; then
        echo "error: packaged binary does not contain backend marker $BACKEND" >&2
        exit 1
    fi
}

rm -rf "$STAGE"
rm -f "$ARCHIVE" "$CHECKSUM"

bash "$BUILD_SCRIPT"

mkdir -p "$STAGE"
cp "$BUILT_BINARY" "$STAGE/$BINARY_NAME"
cp "$ROOT/README.md" "$ROOT/DESIGN.md" "$ROOT/package.toml" "$STAGE/"
chmod 755 "$STAGE/$BINARY_NAME"

if [[ "$HOST_OS" == "Darwin" ]]; then
    sign_macos_binary "$STAGE/$BINARY_NAME"
else
    if (( SIGNING_REQUIRED )); then
        echo "error: Linux packaging performs no native code signing and cannot satisfy NAXUI_REQUIRE_SIGNING=1." >&2
        exit 1
    fi
    SIGNING_STATE="not-applicable (Linux packaging performs no native code signing)"
fi

cat > "$STAGE/BUILD_INFO" <<EOF
format: 1
version: ${VERSION}
platform: ${PLATFORM}
backend: ${BACKEND}
binary: ${BINARY_NAME}
signing: ${SIGNING_STATE}
EOF

find "$STAGE" -exec env TZ=UTC touch -t 200001010000 {} +
archive_tar_gz
verify_archive_contents
write_checksum
verify_checksum

rm -rf "$STAGE"

echo "wrote $ARCHIVE"
echo "wrote $CHECKSUM"
echo "signing: $SIGNING_STATE"
