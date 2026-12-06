#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARTIFACTS="${1:-$ROOT/artifacts}"
MANIFEST_DIR="$ARTIFACTS/update-manifests"
VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/package.toml")"
TMP_DIR=""
UPDATE_KEY=""
UPDATE_PUBLIC=""
UPDATE_KEY_ID=""

cleanup() {
    if [[ -n "$TMP_DIR" ]]; then
        find "$TMP_DIR" -depth -delete 2>/dev/null || true
    fi
}
trap cleanup EXIT

fail() {
    echo "error: $*" >&2
    exit 1
}

find_one_file() {
    local pattern="$1"
    local -a matches
    mapfile -t matches < <(
        find "$ARTIFACTS" -maxdepth 1 -type f -name "$pattern" -print | LC_ALL=C sort
    )
    if [[ ${#matches[@]} -ne 1 ]]; then
        fail "expected exactly one file matching ${pattern}, found ${#matches[@]}"
    fi
    printf '%s\n' "${matches[0]}"
}

find_one_dir() {
    local pattern="$1"
    local -a matches
    mapfile -t matches < <(
        find "$ARTIFACTS" -maxdepth 1 -type d -name "$pattern" -print | LC_ALL=C sort
    )
    if [[ ${#matches[@]} -ne 1 ]]; then
        fail "expected exactly one directory matching ${pattern}, found ${#matches[@]}"
    fi
    printf '%s\n' "${matches[0]}"
}

norm_bool() {
    local name="$1"
    local value="$2"
    case "$value" in
        0|false|no) printf '0\n' ;;
        1|true|yes) printf '1\n' ;;
        *) fail "${name} must be 0 or 1" ;;
    esac
}

[[ -d "$ARTIFACTS" ]] || fail "artifact directory not found: $ARTIFACTS"
[[ -n "$VERSION" ]] || fail "could not read version from package.toml"

for tool in jq openssl sha256sum unzip dpkg-deb rpm od; do
    command -v "$tool" >/dev/null 2>&1 || fail "${tool} is required for release verification"
done

mapfile -t checksums < <(find "$ARTIFACTS" -type f -name '*.sha256' -print | LC_ALL=C sort)
[[ ${#checksums[@]} -eq 7 ]] || fail "expected 7 artifact checksum files, found ${#checksums[@]}"
for checksum in "${checksums[@]}"; do
    (
        cd "$(dirname "$checksum")"
        sha256sum -c "$(basename "$checksum")"
    )
done

mapfile -t native_archives < <(
    find "$ARTIFACTS" -maxdepth 1 -type f \( -name '*.tar.gz' -o -name '*.zip' \) -print |
        LC_ALL=C sort
)
[[ ${#native_archives[@]} -eq 3 ]] || fail "expected 3 native archives, found ${#native_archives[@]}"
for archive in "${native_archives[@]}"; do
    "$ROOT/scripts/verify-native-artifact.sh" "$archive" "$archive.sha256"
done

DEB="$(find_one_file 'naxui_*.deb')"
RPM="$(find_one_file 'naxui-*.rpm')"
DMG="$(find_one_file 'naxui-*-macos-arm64.dmg')"
MAC_INFO="$(find_one_file 'naxui-*-macos-arm64.BUILD_INFO')"
MAC_APP="$(find_one_dir 'NaxUI.app')"
SETUP="$(find_one_file 'naxui-*-windows-x86_64-setup.exe')"
SETUP_INFO="$(find_one_file 'naxui-*-windows-x86_64-setup.INFO')"

DEB_LISTING="$(dpkg-deb -c "$DEB")"
for path in \
    ./opt/naxui/naxui-native \
    ./usr/share/applications/naxui.desktop \
    ./usr/share/icons/hicolor/512x512/apps/naxui.png \
    ./usr/share/doc/naxui/BUILD_INFO; do
    printf '%s\n' "$DEB_LISTING" | grep -Fq " ${path}" ||
        fail "Debian package is missing ${path}"
done
printf '%s\n' "$DEB_LISTING" |
    grep -Fq './usr/bin/naxui -> /opt/naxui/naxui-native' ||
    fail "Debian /usr/bin/naxui is not the expected symlink"
[[ "$(dpkg-deb -f "$DEB" Package)" == "naxui" ]] || fail "Debian package name is not naxui"
[[ "$(dpkg-deb -f "$DEB" Version)" == "$VERSION" ]] ||
    fail "Debian package version does not match package.toml"

RPM_LISTING="$(rpm -qpl "$RPM")"
for path in \
    /opt/naxui/naxui-native \
    /usr/bin/naxui \
    /usr/share/applications/naxui.desktop \
    /usr/share/icons/hicolor/512x512/apps/naxui.png \
    /usr/share/doc/naxui/BUILD_INFO; do
    printf '%s\n' "$RPM_LISTING" | grep -Fxq "$path" ||
        fail "RPM package is missing ${path}"
done
[[ "$(rpm -qp --qf '%{NAME}' "$RPM")" == "naxui" ]] || fail "RPM package name is not naxui"
[[ "$(rpm -qp --qf '%{VERSION}' "$RPM")" == "$VERSION" ]] ||
    fail "RPM package version does not match package.toml"

DMG_SIGNATURE="$(tail -c 512 "$DMG" | head -c 4)"
[[ "$DMG_SIGNATURE" == "koly" ]] || fail "DMG does not have a UDIF trailer"
grep -Fqx "dmg: $(basename "$DMG")" "$MAC_INFO" ||
    fail "macOS BUILD_INFO does not name the uploaded DMG"
for field in signing notarization stapling dmg_notarization dmg_stapling; do
    grep -q "^${field}: " "$MAC_INFO" ||
        fail "macOS BUILD_INFO is missing the ${field} field"
done

APP_PLIST="$MAC_APP/Contents/Info.plist"
[[ -f "$APP_PLIST" ]] || fail "uploaded NaxUI.app is missing Contents/Info.plist"
[[ -f "$MAC_APP/Contents/MacOS/naxui-native" ]] ||
    fail "uploaded NaxUI.app is missing Contents/MacOS/naxui-native"
for value in \
    "<string>dev.naxui.desktop</string>" \
    "<string>naxui-native</string>" \
    "<string>${VERSION}</string>"; do
    grep -Fq "$value" "$APP_PLIST" || fail "uploaded Info.plist is missing ${value}"
done

INSTALLER_MAGIC="$(od -An -tx1 -N2 "$SETUP" | tr -d '[:space:]')"
[[ "$INSTALLER_MAGIC" == "4d5a" ]] || fail "Windows installer is not a PE image"
grep -Fqx 'platform: windows-x86_64' "$SETUP_INFO" ||
    fail "Windows installer INFO has the wrong platform"
grep -Fqx 'packaging: nsis-per-user' "$SETUP_INFO" ||
    fail "Windows installer INFO has the wrong packaging mode"
for field in native_signing installer_signing silent_install uninstaller; do
    grep -q "^${field}: " "$SETUP_INFO" ||
        fail "Windows installer INFO is missing the ${field} field"
done

REQUIRE_UPDATE_SIGNATURE="$(norm_bool NAXUI_REQUIRE_UPDATE_SIGNING \
    "${NAXUI_REQUIRE_UPDATE_SIGNING:-0}")"
KEY_B64="${NAXUI_UPDATE_ED25519_PRIVATE_KEY_BASE64:-}"
KEY_ID="${NAXUI_UPDATE_ED25519_KEY_ID:-}"
if [[ -n "$KEY_B64" || -n "$KEY_ID" ]]; then
    [[ -n "$KEY_B64" && -n "$KEY_ID" ]] ||
        fail "NAXUI_UPDATE_ED25519_PRIVATE_KEY_BASE64 and NAXUI_UPDATE_ED25519_KEY_ID must be set together"
    TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-release-verify.XXXXXX")"
    UPDATE_KEY="$TMP_DIR/update-ed25519-private.pem"
    printf '%s' "$KEY_B64" | base64 -d > "$UPDATE_KEY"
    chmod 600 "$UPDATE_KEY"
    UPDATE_KEY_ID="$KEY_ID"
elif [[ "$REQUIRE_UPDATE_SIGNATURE" == "1" ]]; then
    fail "NAXUI_REQUIRE_UPDATE_SIGNING=1 but no Ed25519 update-signing secret is configured"
fi

mkdir -p "$MANIFEST_DIR"
SIGN_ARGS=()
VERIFY_ARGS=()
if [[ -n "$UPDATE_KEY" ]]; then
    UPDATE_PUBLIC="$MANIFEST_DIR/naxui-update-ed25519-public.pem"
    openssl pkey -in "$UPDATE_KEY" -pubout -out "$UPDATE_PUBLIC"
    openssl pkey -pubin -in "$UPDATE_PUBLIC" -text -noout 2>/dev/null |
        grep -q 'ED25519' ||
        fail "configured update manifest key is not Ed25519"
    SIGN_ARGS=(--key "$UPDATE_KEY" --key-id "$UPDATE_KEY_ID")
    VERIFY_ARGS=(--public-key "$UPDATE_PUBLIC" --require-signature)
fi

emit_manifest() {
    local file="$1"
    local platform="$2"
    local arch="$3"
    local kind="$4"
    local out="$MANIFEST_DIR/$(basename "$file").json"
    "$ROOT/scripts/make-update-manifest.sh" \
        --file "$file" \
        --platform "$platform" \
        --arch "$arch" \
        --kind "$kind" \
        --version "$VERSION" \
        --path "$(basename "$file")" \
        --out "$out" \
        "${SIGN_ARGS[@]}"
    "$ROOT/scripts/verify-update-manifest.sh" \
        --manifest "$out" \
        --file "$file" \
        --platform "$platform" \
        --arch "$arch" \
        --kind "$kind" \
        "${VERIFY_ARGS[@]}"
}

LINUX_ARCHIVE="$(find_one_file 'naxui-native-*-linux-x86_64.tar.gz')"
MAC_ARCHIVE="$(find_one_file 'naxui-native-*-macos-arm64.tar.gz')"
WINDOWS_ARCHIVE="$(find_one_file 'naxui-native-*-windows-x86_64.zip')"

emit_manifest "$LINUX_ARCHIVE" linux x86_64 tar.gz
emit_manifest "$DEB" linux x86_64 deb
emit_manifest "$RPM" linux x86_64 rpm
emit_manifest "$MAC_ARCHIVE" macos arm64 tar.gz
emit_manifest "$DMG" macos arm64 dmg
emit_manifest "$WINDOWS_ARCHIVE" windows x86_64 zip
emit_manifest "$SETUP" windows x86_64 nsis

if [[ -n "$UPDATE_KEY" ]]; then
    echo "release-artifact verification: PASS (Ed25519 update manifests verified)"
else
    echo "release-artifact verification: PASS (update manifests unsigned)"
fi
