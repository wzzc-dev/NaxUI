#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_OS="$(uname -s)"
HOST_ARCH="$(uname -m)"

if [[ "$HOST_OS" != "Darwin" || "$HOST_ARCH" != "arm64" ]]; then
    echo "skip: macOS app/DMG test requires Darwin arm64; this host reports ${HOST_OS} ${HOST_ARCH}."
    exit 0
fi

VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/package.toml")"
APP="$ROOT/dist/NaxUI.app"
DMG="$ROOT/dist/naxui-${VERSION}-macos-arm64.dmg"
CHECKSUM="$DMG.sha256"
PACKAGING_MANIFEST="$ROOT/dist/naxui-${VERSION}-macos-arm64.BUILD_INFO"
BUILT_BINARY="$ROOT/build-macos/native_counter"
MOUNT_DIR=""

cleanup() {
    if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
        hdiutil detach "$MOUNT_DIR" -quiet >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

remove_path() {
    local path="$1"
    if [[ -e "$path" ]]; then
        find "$path" -depth -delete
    fi
}

CLEAN_ENV=(
    env
    -u NAXUI_REQUIRE_SIGNING
    -u NAXUI_MACOS_SIGNING_IDENTITY
    -u NAXUI_MACOS_ADHOC
    -u NAXUI_MACOS_CODESIGN
    -u NAXUI_MACOS_STAPLER
    -u NAXUI_MACOS_NOTARY_PROFILE
    -u NAXUI_MACOS_NOTARY_APPLE_ID
    -u NAXUI_MACOS_NOTARY_TEAM_ID
    -u NAXUI_MACOS_NOTARY_PASSWORD
    -u NAXUI_MACOS_NOTARY_KEY_PATH
    -u NAXUI_MACOS_NOTARY_KEY_ID
    -u NAXUI_MACOS_NOTARY_ISSUER_ID
    -u NAXUI_MACOS_NOTARY_KEYCHAIN
    -u NAXUI_MACOS_NOTARYTOOL
    -u NAXUI_PACKAGE_SKIP_BUILD
    -u NAXUI_MACOS_BINARY
)

if [[ ! -x "$BUILT_BINARY" ]]; then
    bash "$ROOT/scripts/build-native-macos.sh"
fi
if [[ ! -x "$BUILT_BINARY" ]]; then
    echo "error: expected built macOS binary at $BUILT_BINARY" >&2
    exit 2
fi

remove_path "$APP"
remove_path "$DMG"
remove_path "$CHECKSUM"
remove_path "$PACKAGING_MANIFEST"
"${CLEAN_ENV[@]}" NAXUI_PACKAGE_SKIP_BUILD=1 "$ROOT/scripts/package-macos-app.sh"

if [[ ! -d "$APP" ]]; then
    echo "error: expected app bundle at $APP" >&2
    exit 1
fi
if [[ ! -f "$DMG" || ! -f "$CHECKSUM" ]]; then
    echo "error: expected DMG and checksum at $DMG" >&2
    exit 1
fi
if [[ ! -f "$PACKAGING_MANIFEST" ]]; then
    echo "error: expected external packaging manifest at $PACKAGING_MANIFEST" >&2
    exit 1
fi

PLIST="$APP/Contents/Info.plist"
plutil -lint "$PLIST"
if [[ "$(plutil -extract CFBundleIdentifier raw "$PLIST")" != "dev.naxui.desktop" ]]; then
    echo "error: unexpected CFBundleIdentifier" >&2
    exit 1
fi
if [[ "$(plutil -extract CFBundleShortVersionString raw "$PLIST")" != "$VERSION" ]]; then
    echo "error: CFBundleShortVersionString does not match package.toml" >&2
    exit 1
fi
if [[ "$(plutil -extract LSMinimumSystemVersion raw "$PLIST")" != "13.0" ]]; then
    echo "error: unexpected LSMinimumSystemVersion" >&2
    exit 1
fi
if [[ "$(plutil -extract NSHighResolutionCapable raw "$PLIST")" != "true" ]]; then
    echo "error: NSHighResolutionCapable is not true" >&2
    exit 1
fi
if [[ "$(plutil -extract LSApplicationCategoryType raw "$PLIST")" != "public.app-category.developer-tools" ]]; then
    echo "error: unexpected LSApplicationCategoryType" >&2
    exit 1
fi
if ! plutil -extract CFBundleURLTypes json -o - "$PLIST" | grep -F '"naxui"' >/dev/null; then
    echo "error: app Info.plist is missing the naxui CFBundleURLSchemes entry" >&2
    plutil -extract CFBundleURLTypes json -o - "$PLIST" >&2 || true
    exit 1
fi
for resource in naxui.icns BUILD_INFO Documentation/README.md Documentation/packaging.md; do
    if [[ ! -f "$APP/Contents/Resources/$resource" ]]; then
        echo "error: app bundle is missing Contents/Resources/$resource" >&2
        exit 1
    fi
done
codesign --verify --strict --verbose=2 "$APP"
details="$(codesign -d --verbose=4 "$APP" 2>&1)"
if ! printf '%s\n' "$details" | grep -q '^Signature=adhoc$'; then
    echo "error: expected ad-hoc app signature" >&2
    printf '%s\n' "$details" >&2
    exit 1
fi
if ! printf '%s\n' "$details" | grep -Eq 'flags=0x[0-9a-f]+\(adhoc,runtime\)'; then
    echo "error: expected hardened runtime on the ad-hoc app signature" >&2
    exit 1
fi
if ! grep -Fqx 'signing: ad-hoc (not notarized)' "$APP/Contents/Resources/BUILD_INFO"; then
    echo "error: BUILD_INFO does not record ad-hoc (not notarized)" >&2
    cat "$APP/Contents/Resources/BUILD_INFO" >&2
    exit 1
fi
if ! grep -Fqx 'signing: ad-hoc (not notarized)' "$PACKAGING_MANIFEST"; then
    echo "error: external packaging manifest does not record ad-hoc (not notarized)" >&2
    cat "$PACKAGING_MANIFEST" >&2
    exit 1
fi
if ! grep -Fqx 'notarization: not-attempted (ad-hoc app; see external packaging manifest)' \
    "$APP/Contents/Resources/BUILD_INFO"; then
    echo "error: app BUILD_INFO does not defer notarization state honestly" >&2
    cat "$APP/Contents/Resources/BUILD_INFO" >&2
    exit 1
fi

(
    cd "$ROOT/dist"
    shasum -a 256 -c "$(basename "$CHECKSUM")"
)
hdiutil verify "$DMG"

MOUNT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-app-mount.XXXXXX")"
hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT_DIR" "$DMG" >/dev/null
if [[ ! -d "$MOUNT_DIR/NaxUI.app" ]]; then
    echo "error: mounted DMG is missing NaxUI.app" >&2
    exit 1
fi
if [[ "$(readlink "$MOUNT_DIR/Applications")" != "/Applications" ]]; then
    echo "error: mounted DMG Applications link is wrong" >&2
    exit 1
fi
if [[ "$(diskutil info "$MOUNT_DIR" | sed -n 's/^ *Volume Name: *//p')" != "NaxUI ${VERSION}" ]]; then
    echo "error: DMG volume name is not deterministic" >&2
    diskutil info "$MOUNT_DIR" >&2
    exit 1
fi
codesign --verify --strict --verbose=2 "$MOUNT_DIR/NaxUI.app"
hdiutil detach "$MOUNT_DIR" -quiet
MOUNT_DIR=""
echo "ad-hoc app/DMG build, mount, volume-name, and codesign checks passed"

remove_path "$APP"
remove_path "$DMG"
remove_path "$CHECKSUM"
remove_path "$PACKAGING_MANIFEST"
mkdir -p "$ROOT/dist"
printf 'stale app from a previous run\n' > "$APP"
printf 'stale DMG from a previous run\n' > "$DMG"
printf 'stale checksum from a previous run\n' > "$CHECKSUM"
printf 'stale packaging manifest from a previous run\n' > "$PACKAGING_MANIFEST"

if "${CLEAN_ENV[@]}" NAXUI_REQUIRE_SIGNING=1 NAXUI_PACKAGE_SKIP_BUILD=1 \
    "$ROOT/scripts/package-macos-app.sh" > "$ROOT/dist/macos-app-failclosed.log" 2>&1; then
    echo "error: NAXUI_REQUIRE_SIGNING=1 without a Developer ID identity unexpectedly succeeded" >&2
    cat "$ROOT/dist/macos-app-failclosed.log" >&2
    exit 1
fi
if ! grep -Fq 'NAXUI_MACOS_SIGNING_IDENTITY is not set' "$ROOT/dist/macos-app-failclosed.log"; then
    echo "error: missing-identity failure did not explain the blocker" >&2
    cat "$ROOT/dist/macos-app-failclosed.log" >&2
    exit 1
fi
if [[ -e "$APP" || -e "$DMG" || -e "$CHECKSUM" || -e "$PACKAGING_MANIFEST" ]]; then
    echo "error: missing-identity failure left app/DMG/checksum/manifest artifacts behind" >&2
    exit 1
fi
echo "missing Developer ID fail-closed check passed"

printf 'stale app from a previous run\n' > "$APP"
printf 'stale DMG from a previous run\n' > "$DMG"
printf 'stale checksum from a previous run\n' > "$CHECKSUM"
printf 'stale packaging manifest from a previous run\n' > "$PACKAGING_MANIFEST"
if "${CLEAN_ENV[@]}" \
    NAXUI_REQUIRE_SIGNING=1 \
    NAXUI_PACKAGE_SKIP_BUILD=1 \
    "NAXUI_MACOS_SIGNING_IDENTITY=Developer ID Application: NaxUI Test (TEST)" \
    "$ROOT/scripts/package-macos-app.sh" > "$ROOT/dist/macos-app-notary-failclosed.log" 2>&1; then
    echo "error: NAXUI_REQUIRE_SIGNING=1 without notarization credentials unexpectedly succeeded" >&2
    cat "$ROOT/dist/macos-app-notary-failclosed.log" >&2
    exit 1
fi
if ! grep -Fq 'requires Developer ID and notarization credentials' "$ROOT/dist/macos-app-notary-failclosed.log"; then
    echo "error: missing-notarization failure did not explain the blocker" >&2
    cat "$ROOT/dist/macos-app-notary-failclosed.log" >&2
    exit 1
fi
if [[ -e "$APP" || -e "$DMG" || -e "$CHECKSUM" || -e "$PACKAGING_MANIFEST" ]]; then
    echo "error: missing-notarization failure left app/DMG/checksum/manifest artifacts behind" >&2
    exit 1
fi
echo "missing notarization credentials fail-closed check passed"

remove_path "$ROOT/dist/macos-app-failclosed.log"
remove_path "$ROOT/dist/macos-app-notary-failclosed.log"
echo "macos-app-bundle-tests: PASS"
