#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"

HOST_OS="$(uname -s)"
HOST_ARCH="$(uname -m)"
VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/package.toml")"
DIST="$ROOT/dist"
SIGNING_REQUIRED="${NAXUI_REQUIRE_SIGNING:-0}"
MACOS_SIGNING_IDENTITY="${NAXUI_MACOS_SIGNING_IDENTITY:-}"
MACOS_ADHOC="${NAXUI_MACOS_ADHOC:-1}"
MACOS_NOTARY_PROFILE="${NAXUI_MACOS_NOTARY_PROFILE:-}"
MACOS_NOTARY_APPLE_ID="${NAXUI_MACOS_NOTARY_APPLE_ID:-}"
MACOS_NOTARY_TEAM_ID="${NAXUI_MACOS_NOTARY_TEAM_ID:-}"
MACOS_NOTARY_PASSWORD="${NAXUI_MACOS_NOTARY_PASSWORD:-}"
MACOS_NOTARY_KEY_PATH="${NAXUI_MACOS_NOTARY_KEY_PATH:-}"
MACOS_NOTARY_KEY_ID="${NAXUI_MACOS_NOTARY_KEY_ID:-}"
MACOS_NOTARY_ISSUER_ID="${NAXUI_MACOS_NOTARY_ISSUER_ID:-}"
MACOS_NOTARY_KEYCHAIN="${NAXUI_MACOS_NOTARY_KEYCHAIN:-}"
PACKAGE_SKIP_BUILD="${NAXUI_PACKAGE_SKIP_BUILD:-0}"
SIGNING_STATE=""
CODESIGN_TOOL=""
NOTARYTOOL=()
NOTARY_TMPDIR=""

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
case "${MACOS_ADHOC}" in
    0|false|no) MACOS_ADHOC=0 ;;
    1|true|yes) MACOS_ADHOC=1 ;;
    *)
        echo "error: NAXUI_MACOS_ADHOC must be 0 or 1" >&2
        exit 2
        ;;
esac
case "${PACKAGE_SKIP_BUILD}" in
    0|false|no) PACKAGE_SKIP_BUILD=0 ;;
    1|true|yes) PACKAGE_SKIP_BUILD=1 ;;
    *)
        echo "error: NAXUI_PACKAGE_SKIP_BUILD must be 0 or 1" >&2
        exit 2
        ;;
esac

NAME="naxui-native-${VERSION}-${PLATFORM}"
STAGE="$DIST/$NAME"
ARCHIVE="$DIST/$NAME.${ARCHIVE_KIND}"
CHECKSUM="$ARCHIVE.sha256"

cleanup() {
    if [[ -n "${NOTARY_TMPDIR:-}" ]]; then
        find "$NOTARY_TMPDIR" -depth -delete 2>/dev/null || true
    fi
}
trap cleanup EXIT

resolve_codesign() {
    local configured="${NAXUI_MACOS_CODESIGN:-}"
    if [[ -n "$configured" ]]; then
        if [[ ! -x "$configured" ]]; then
            echo "error: NAXUI_MACOS_CODESIGN is not executable: $configured" >&2
            exit 1
        fi
        CODESIGN_TOOL="$configured"
        return
    fi
    CODESIGN_TOOL="$(command -v codesign || true)"
    if [[ -z "$CODESIGN_TOOL" || ! -x "$CODESIGN_TOOL" ]]; then
        echo "error: codesign is required for macOS packaging." >&2
        exit 1
    fi
}

resolve_notarytool() {
    local configured="${NAXUI_MACOS_NOTARYTOOL:-}"
    if [[ -n "$configured" ]]; then
        if [[ ! -x "$configured" ]]; then
            echo "error: NAXUI_MACOS_NOTARYTOOL is not executable: $configured" >&2
            exit 1
        fi
        NOTARYTOOL=("$configured")
        return
    fi
    if command -v notarytool >/dev/null 2>&1; then
        NOTARYTOOL=("$(command -v notarytool)")
        return
    fi
    if command -v xcrun >/dev/null 2>&1; then
        if xcrun notarytool --version >/dev/null 2>&1; then
            NOTARYTOOL=("$(command -v xcrun)" notarytool)
            return
        fi
    fi
    echo "error: notarytool is required when notarization credentials are configured." >&2
    exit 1
}

macos_notary_config_any() {
    [[ -n "$MACOS_NOTARY_PROFILE" || -n "$MACOS_NOTARY_APPLE_ID" ||
        -n "$MACOS_NOTARY_TEAM_ID" || -n "$MACOS_NOTARY_PASSWORD" ||
        -n "$MACOS_NOTARY_KEY_PATH" || -n "$MACOS_NOTARY_KEY_ID" ||
        -n "$MACOS_NOTARY_ISSUER_ID" || -n "$MACOS_NOTARY_KEYCHAIN" ]]
}

macos_notary_config_mode() {
    local modes=0
    local mode="none"
    if [[ -n "$MACOS_NOTARY_PROFILE" ]]; then
        modes=$((modes + 1))
        mode="profile"
    fi
    if [[ -n "$MACOS_NOTARY_KEY_PATH" || -n "$MACOS_NOTARY_KEY_ID" ||
        -n "$MACOS_NOTARY_ISSUER_ID" ]]; then
        modes=$((modes + 1))
        mode="api-key"
    fi
    if [[ -n "$MACOS_NOTARY_APPLE_ID" || -n "$MACOS_NOTARY_TEAM_ID" ||
        -n "$MACOS_NOTARY_PASSWORD" ]]; then
        modes=$((modes + 1))
        mode="apple-id"
    fi
    if (( modes > 1 )); then
        echo "error: configure only one notarization credential mode (profile, API key, or Apple ID)." >&2
        exit 1
    fi
    printf '%s\n' "$mode"
}

macos_notary_config_ready() {
    local mode
    mode="$(macos_notary_config_mode)"
    case "$mode" in
        none)
            return 1
            ;;
        profile)
            if [[ -z "$MACOS_NOTARY_PROFILE" ]]; then
                echo "error: NAXUI_MACOS_NOTARY_PROFILE is required." >&2
                exit 1
            fi
            ;;
        api-key)
            if [[ -z "$MACOS_NOTARY_KEY_PATH" || -z "$MACOS_NOTARY_KEY_ID" ]]; then
                echo "error: API-key notarization requires NAXUI_MACOS_NOTARY_KEY_PATH and NAXUI_MACOS_NOTARY_KEY_ID." >&2
                exit 1
            fi
            if [[ ! -f "$MACOS_NOTARY_KEY_PATH" ]]; then
                echo "error: NAXUI_MACOS_NOTARY_KEY_PATH does not exist: $MACOS_NOTARY_KEY_PATH" >&2
                exit 1
            fi
            ;;
        apple-id)
            if [[ -z "$MACOS_NOTARY_APPLE_ID" || -z "$MACOS_NOTARY_TEAM_ID" ||
                -z "$MACOS_NOTARY_PASSWORD" ]]; then
                echo "error: Apple ID notarization requires NAXUI_MACOS_NOTARY_APPLE_ID, NAXUI_MACOS_NOTARY_TEAM_ID, and NAXUI_MACOS_NOTARY_PASSWORD." >&2
                exit 1
            fi
            ;;
    esac
    return 0
}

macos_signing_preflight() {
    if [[ -n "$MACOS_SIGNING_IDENTITY" ]]; then
        resolve_codesign
    elif (( SIGNING_REQUIRED )); then
        echo "error: NAXUI_REQUIRE_SIGNING=1 but NAXUI_MACOS_SIGNING_IDENTITY is not set." >&2
        exit 1
    elif [[ "$MACOS_ADHOC" == 1 ]]; then
        resolve_codesign
    fi

    if macos_notary_config_any; then
        if [[ -z "$MACOS_SIGNING_IDENTITY" ]]; then
            echo "error: notarization credentials require NAXUI_MACOS_SIGNING_IDENTITY." >&2
            exit 1
        fi
        if ! macos_notary_config_ready; then
            echo "error: notarization credentials are incomplete." >&2
            exit 1
        fi
        resolve_notarytool
    elif (( SIGNING_REQUIRED )); then
        echo "error: NAXUI_REQUIRE_SIGNING=1 requires notarization credentials." >&2
        echo "       Set NAXUI_MACOS_NOTARY_PROFILE, API-key variables, or Apple ID variables." >&2
        exit 1
    fi
}

verify_macos_signature() {
    local binary="$1"
    if ! "$CODESIGN_TOOL" --verify --strict --verbose=2 "$binary"; then
        echo "error: codesign verification failed; refusing to package an invalidly signed artifact" >&2
        exit 1
    fi
}

notarize_macos_binary() {
    local binary="$1"
    local notary_archive notary_log notary_status notary_id
    local -a notary_args=()

    NOTARY_TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-notary.XXXXXX")"
    notary_archive="$NOTARY_TMPDIR/$NAME.zip"
    notary_log="$NOTARY_TMPDIR/notary.log"
    mkdir -p "$NOTARY_TMPDIR/payload/$NAME"
    cp "$binary" "$NOTARY_TMPDIR/payload/$NAME/$BINARY_NAME"
    (
        cd "$NOTARY_TMPDIR/payload"
        ditto -c -k --keepParent "$NAME" "$notary_archive"
    )

    case "$(macos_notary_config_mode)" in
        profile)
            notary_args+=(--keychain-profile "$MACOS_NOTARY_PROFILE")
            if [[ -n "$MACOS_NOTARY_KEYCHAIN" ]]; then
                notary_args+=(--keychain "$MACOS_NOTARY_KEYCHAIN")
            fi
            ;;
        api-key)
            notary_args+=(--key "$MACOS_NOTARY_KEY_PATH" --key-id "$MACOS_NOTARY_KEY_ID")
            if [[ -n "$MACOS_NOTARY_ISSUER_ID" ]]; then
                notary_args+=(--issuer "$MACOS_NOTARY_ISSUER_ID")
            fi
            ;;
        apple-id)
            notary_args+=(
                --apple-id "$MACOS_NOTARY_APPLE_ID"
                --password "$MACOS_NOTARY_PASSWORD"
                --team-id "$MACOS_NOTARY_TEAM_ID"
            )
            ;;
        *)
            echo "error: notarization credentials are not configured." >&2
            exit 1
            ;;
    esac

    echo "submitting signed macOS binary to Apple notary service"
    if ! "${NOTARYTOOL[@]}" submit "$notary_archive" --wait "${notary_args[@]}" 2>&1 | tee "$notary_log"; then
        echo "error: notarytool submission failed; refusing to package a non-notarized artifact" >&2
        exit 1
    fi

    notary_status="$(sed -n 's/^[[:space:]]*status:[[:space:]]*//p' "$notary_log" | tail -n 1)"
    notary_id="$(sed -n 's/^[[:space:]]*id:[[:space:]]*//p' "$notary_log" | head -n 1)"
    if [[ "$notary_status" != "Accepted" ]]; then
        echo "error: notarytool did not report Accepted (status: ${notary_status:-missing})." >&2
        exit 1
    fi
    if [[ -n "$notary_id" ]]; then
        NOTARY_STATE="notarization Accepted (submission ${notary_id})"
    else
        NOTARY_STATE="notarization Accepted"
    fi

    find "$NOTARY_TMPDIR" -depth -delete
    NOTARY_TMPDIR=""
}

sign_macos_binary() {
    local binary="$1"
    local details
    if [[ -n "$MACOS_SIGNING_IDENTITY" ]]; then
        echo "signing macOS binary with Developer ID identity"
        if ! "$CODESIGN_TOOL" --force --sign "$MACOS_SIGNING_IDENTITY" \
            --options runtime --timestamp "$binary"; then
            echo "error: Developer ID codesign failed; refusing to package an unsigned artifact" >&2
            exit 1
        fi
        details="$("$CODESIGN_TOOL" -d --verbose=4 "$binary" 2>&1)"
        if ! printf '%s\n' "$details" | grep -q '^Authority=Developer ID Application:'; then
            echo "error: codesign did not produce a Developer ID Application authority; refusing to label it as Developer ID." >&2
            exit 1
        fi
        verify_macos_signature "$binary"
        if macos_notary_config_any; then
            notarize_macos_binary "$binary"
            SIGNING_STATE="Developer ID signed (codesign verify passed; ${NOTARY_STATE}; not stapled)"
        else
            SIGNING_STATE="Developer ID signed (codesign verify passed; notarization skipped: credentials not configured; not stapled)"
        fi
    elif [[ "$MACOS_ADHOC" == 1 ]]; then
        echo "signing macOS binary ad-hoc"
        if ! "$CODESIGN_TOOL" --force --options runtime --sign - "$binary"; then
            echo "error: ad-hoc codesign failed; refusing to package an unsigned artifact" >&2
            exit 1
        fi
        verify_macos_signature "$binary"
        details="$("$CODESIGN_TOOL" -d --verbose=4 "$binary" 2>&1)"
        if ! printf '%s\n' "$details" | grep -q '^Signature=adhoc$'; then
            echo "error: codesign did not produce an ad-hoc signature." >&2
            exit 1
        fi
        if ! printf '%s\n' "$details" | grep -Eq 'flags=0x[0-9a-f]+\(adhoc,runtime\)'; then
            echo "error: ad-hoc signature is missing the hardened runtime flag." >&2
            exit 1
        fi
        SIGNING_STATE="ad-hoc (not notarized)"
    else
        if (( SIGNING_REQUIRED )); then
            echo "error: NAXUI_REQUIRE_SIGNING=1 but macOS ad-hoc signing is disabled." >&2
            exit 1
        fi
        SIGNING_STATE="skipped (ad-hoc disabled; NAXUI_MACOS_SIGNING_IDENTITY not configured)"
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
    grep -q "^format: 1$" "$STAGE/BUILD_INFO"
    grep -q "^version: ${VERSION}$" "$STAGE/BUILD_INFO"
    grep -q "^platform: ${PLATFORM}$" "$STAGE/BUILD_INFO"
    grep -q "^backend: ${BACKEND}$" "$STAGE/BUILD_INFO"
    grep -Fqx "signing: ${SIGNING_STATE}" "$STAGE/BUILD_INFO"
    if ! grep -aF "$BACKEND" "$STAGE/$BINARY_NAME" >/dev/null 2>&1; then
        echo "error: packaged binary does not contain backend marker $BACKEND" >&2
        exit 1
    fi
}

rm -rf "$STAGE"
rm -f "$ARCHIVE" "$CHECKSUM"

if [[ "$HOST_OS" == "Darwin" ]]; then
    macos_signing_preflight
elif (( SIGNING_REQUIRED )); then
    echo "error: Linux packaging performs no native code signing and cannot satisfy NAXUI_REQUIRE_SIGNING=1." >&2
    exit 1
fi

if [[ "$PACKAGE_SKIP_BUILD" == 1 ]]; then
    if [[ ! -x "$BUILT_BINARY" ]]; then
        echo "error: NAXUI_PACKAGE_SKIP_BUILD=1 but built binary is missing: $BUILT_BINARY" >&2
        exit 2
    fi
    echo "using existing native binary $BUILT_BINARY"
else
    bash "$BUILD_SCRIPT"
fi

mkdir -p "$STAGE"
cp "$BUILT_BINARY" "$STAGE/$BINARY_NAME"
cp "$ROOT/README.md" "$ROOT/DESIGN.md" "$ROOT/package.toml" "$STAGE/"
chmod 755 "$STAGE/$BINARY_NAME"

if [[ "$HOST_OS" == "Darwin" ]]; then
    sign_macos_binary "$STAGE/$BINARY_NAME"
else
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
