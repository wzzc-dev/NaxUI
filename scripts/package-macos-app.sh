#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"

HOST_OS="$(uname -s)"
HOST_ARCH="$(uname -m)"
if [[ "$HOST_OS" != "Darwin" || "$HOST_ARCH" != "arm64" ]]; then
    echo "error: the .app/DMG builder requires macOS arm64; this host reports ${HOST_OS} ${HOST_ARCH}." >&2
    exit 2
fi

VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/package.toml")"
if [[ -z "$VERSION" ]]; then
    echo "error: could not read version from package.toml" >&2
    exit 2
fi

DIST="$ROOT/dist"
APP_NAME="${NAXUI_MACOS_APP_NAME:-NaxUI}"
APP="$DIST/$APP_NAME.app"
DMG="$DIST/naxui-${VERSION}-macos-arm64.dmg"
DMG_CHECKSUM="$DMG.sha256"
PACKAGING_MANIFEST="$DIST/naxui-${VERSION}-macos-arm64.BUILD_INFO"
VOLUME_NAME="${NAXUI_MACOS_DMG_VOLUME:-NaxUI ${VERSION}}"
BUNDLE_ID="${NAXUI_MACOS_BUNDLE_ID:-dev.naxui.desktop}"
MIN_MACOS="${NAXUI_MACOS_MIN_VERSION:-13.0}"
BACKEND="macos-cocoa-metal-coregraphics"
BUILT_BINARY="${NAXUI_MACOS_BINARY:-$ROOT/build-macos/native_counter}"
SKIP_BUILD="${NAXUI_PACKAGE_SKIP_BUILD:-0}"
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
CODESIGN_TOOL=""
STAPLER_TOOL=()
NOTARYTOOL=()
TMP_DIR=""
MOUNT_DIR=""
SIGNING_STATE=""
NOTARY_STATE="not-attempted (credentials not configured)"
STAPLE_STATE="not-attempted (credentials not configured)"
DMG_NOTARY_STATE=""
DMG_STAPLE_STATE=""
SUCCESS=0

cleanup() {
    local status=$?
    if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
        hdiutil detach "$MOUNT_DIR" -quiet >/dev/null 2>&1 || true
    fi
    if [[ -n "$TMP_DIR" ]]; then
        find "$TMP_DIR" -depth -delete 2>/dev/null || true
    fi
    if (( status != 0 || SUCCESS == 0 )); then
        rm -rf "$APP" "$DMG" "$DMG_CHECKSUM" "$PACKAGING_MANIFEST"
    fi
}
trap cleanup EXIT

normalize_bool() {
    local name="$1"
    local value="$2"
    case "$value" in
        0|false|no) printf '0\n' ;;
        1|true|yes) printf '1\n' ;;
        *)
            echo "error: ${name} must be 0 or 1" >&2
            exit 2
            ;;
    esac
}

SIGNING_REQUIRED="$(normalize_bool NAXUI_REQUIRE_SIGNING "$SIGNING_REQUIRED")"
MACOS_ADHOC="$(normalize_bool NAXUI_MACOS_ADHOC "$MACOS_ADHOC")"
SKIP_BUILD="$(normalize_bool NAXUI_PACKAGE_SKIP_BUILD "$SKIP_BUILD")"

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
        echo "error: codesign is required for macOS app packaging." >&2
        exit 1
    fi
}

resolve_stapler() {
    local configured="${NAXUI_MACOS_STAPLER:-}"
    if [[ -n "$configured" ]]; then
        if [[ ! -x "$configured" ]]; then
            echo "error: NAXUI_MACOS_STAPLER is not executable: $configured" >&2
            exit 1
        fi
        STAPLER_TOOL=("$configured")
        return
    fi
    if command -v stapler >/dev/null 2>&1; then
        STAPLER_TOOL=("$(command -v stapler)")
        return
    fi
    if command -v xcrun >/dev/null 2>&1 && xcrun stapler -h >/dev/null 2>&1; then
        STAPLER_TOOL=("$(command -v xcrun)" stapler)
        return
    fi
    echo "error: stapler is required when notarization credentials are configured." >&2
    exit 1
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
    if command -v xcrun >/dev/null 2>&1 && xcrun notarytool --version >/dev/null 2>&1; then
        NOTARYTOOL=("$(command -v xcrun)" notarytool)
        return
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
        macos_notary_config_ready
        resolve_notarytool
        resolve_stapler
    elif (( SIGNING_REQUIRED )); then
        echo "error: NAXUI_REQUIRE_SIGNING=1 requires Developer ID and notarization credentials for the .app/DMG pipeline." >&2
        echo "       Set NAXUI_MACOS_NOTARY_PROFILE, API-key variables, or Apple ID variables." >&2
        exit 1
    fi
}

sign_app_bundle() {
    local executable="$APP/Contents/MacOS/naxui-native"
    local details

    if [[ -n "$MACOS_SIGNING_IDENTITY" ]]; then
        echo "signing macOS app bundle with Developer ID identity"
        "$CODESIGN_TOOL" --force --options runtime --timestamp \
            --sign "$MACOS_SIGNING_IDENTITY" "$executable"
        "$CODESIGN_TOOL" --force --options runtime --timestamp \
            --sign "$MACOS_SIGNING_IDENTITY" "$APP"
        "$CODESIGN_TOOL" --verify --strict --verbose=2 "$APP"

        details="$("$CODESIGN_TOOL" -d --verbose=4 "$APP" 2>&1)"
        if ! printf '%s\n' "$details" | grep -q '^Authority=Developer ID Application:'; then
            echo "error: codesign did not produce a Developer ID Application authority; refusing to label the bundle as Developer ID." >&2
            exit 1
        fi
        SIGNING_STATE="Developer ID signed (codesign verify passed; notarization pending)"
    elif [[ "$MACOS_ADHOC" == 1 ]]; then
        echo "signing macOS app bundle ad-hoc"
        "$CODESIGN_TOOL" --force --options runtime --sign - "$executable"
        "$CODESIGN_TOOL" --force --options runtime --sign - "$APP"
        "$CODESIGN_TOOL" --verify --strict --verbose=2 "$APP"

        details="$("$CODESIGN_TOOL" -d --verbose=4 "$APP" 2>&1)"
        if ! printf '%s\n' "$details" | grep -q '^Signature=adhoc$'; then
            echo "error: codesign did not produce an ad-hoc signature." >&2
            exit 1
        fi
        if ! printf '%s\n' "$details" | grep -Eq 'flags=0x[0-9a-f]+\(adhoc,runtime\)'; then
            echo "error: ad-hoc app signature is missing the hardened runtime flag." >&2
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

notary_args() {
    case "$(macos_notary_config_mode)" in
        profile)
            printf '%s\n' --keychain-profile "$MACOS_NOTARY_PROFILE"
            if [[ -n "$MACOS_NOTARY_KEYCHAIN" ]]; then
                printf '%s\n' --keychain "$MACOS_NOTARY_KEYCHAIN"
            fi
            ;;
        api-key)
            printf '%s\n' --key "$MACOS_NOTARY_KEY_PATH" --key-id "$MACOS_NOTARY_KEY_ID"
            if [[ -n "$MACOS_NOTARY_ISSUER_ID" ]]; then
                printf '%s\n' --issuer "$MACOS_NOTARY_ISSUER_ID"
            fi
            ;;
        apple-id)
            printf '%s\n' \
                --apple-id "$MACOS_NOTARY_APPLE_ID" \
                --password "$MACOS_NOTARY_PASSWORD" \
                --team-id "$MACOS_NOTARY_TEAM_ID"
            ;;
        *)
            echo "error: notarization credentials are not configured." >&2
            exit 1
            ;;
    esac
}

notarize_path() {
    local label="$1"
    local path="$2"
    local log="$3"
    local status id
    local -a args=()
    while IFS= read -r arg; do
        args+=("$arg")
    done < <(notary_args)

    echo "submitting ${label} to Apple notary service" >&2
    if ! "${NOTARYTOOL[@]}" submit "$path" --wait "${args[@]}" >"$log" 2>&1; then
        cat "$log" >&2
        echo "error: notarytool submission failed for ${label}; refusing to publish it." >&2
        exit 1
    fi
    cat "$log" >&2
    status="$(sed -n 's/^[[:space:]]*status:[[:space:]]*//p' "$log" | tail -n 1)"
    id="$(sed -n 's/^[[:space:]]*id:[[:space:]]*//p' "$log" | head -n 1)"
    if [[ "$status" != "Accepted" ]]; then
        echo "error: notarytool did not report Accepted for ${label} (status: ${status:-missing})." >&2
        exit 1
    fi
    printf 'Accepted%s\n' "${id:+ (${id})}"
}

staple_and_validate() {
    local label="$1"
    local path="$2"
    echo "stapling ${label}"
    "${STAPLER_TOOL[@]}" staple "$path"
    "${STAPLER_TOOL[@]}" validate "$path"
}

notarize_and_staple_app() {
    local zip="$TMP_DIR/NaxUI-notary.zip"
    local result
    mkdir -p "$TMP_DIR/notary-payload"
    ditto -c -k --keepParent "$APP" "$zip"
    result="$(notarize_path "$APP_NAME.app" "$zip" "$TMP_DIR/notary-app.log")"
    NOTARY_STATE="$result"
    staple_and_validate "$APP_NAME.app" "$APP"
    STAPLE_STATE="app stapled and validated"
    SIGNING_STATE="Developer ID signed (codesign verify passed; notarization ${NOTARY_STATE}; app stapled)"
}

write_checksum() {
    (
        cd "$DIST"
        if command -v sha256sum >/dev/null 2>&1; then
            sha256sum "$(basename "$DMG")" > "$(basename "$DMG_CHECKSUM")"
        else
            shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG_CHECKSUM")"
        fi
    )
}

verify_checksum() {
    (
        cd "$DIST"
        if command -v sha256sum >/dev/null 2>&1; then
            sha256sum -c "$(basename "$DMG_CHECKSUM")"
        else
            shasum -a 256 -c "$(basename "$DMG_CHECKSUM")"
        fi
    )
}

if [[ -n "${NAXUI_PLATFORM:-}" && "${NAXUI_PLATFORM}" != "macos-arm64" ]]; then
    echo "error: this host produces macos-arm64 artifacts; got NAXUI_PLATFORM=${NAXUI_PLATFORM}" >&2
    exit 2
fi

rm -rf "$APP"
rm -f "$DMG" "$DMG_CHECKSUM" "$PACKAGING_MANIFEST"
macos_signing_preflight

if [[ "$SKIP_BUILD" == 1 ]]; then
    if [[ ! -x "$BUILT_BINARY" ]]; then
        echo "error: NAXUI_PACKAGE_SKIP_BUILD=1 but built binary is missing: $BUILT_BINARY" >&2
        exit 2
    fi
    echo "using existing native binary $BUILT_BINARY"
else
    bash "$ROOT/scripts/build-native-macos.sh"
fi

if [[ ! -x "$BUILT_BINARY" ]]; then
    echo "error: expected built macOS binary at $BUILT_BINARY" >&2
    exit 2
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-macos-app.XXXXXX")"
ICON_PNG="$ROOT/packaging/icons/naxui-1024.png"
if [[ ! -f "$ICON_PNG" ]]; then
    echo "error: missing project icon $ICON_PNG" >&2
    exit 2
fi

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Documentation"
cp "$BUILT_BINARY" "$APP/Contents/MacOS/naxui-native"
chmod 755 "$APP/Contents/MacOS/naxui-native"

cp "$ROOT/README.md" "$APP/Contents/Resources/Documentation/README.md"
cp "$ROOT/DESIGN.md" "$APP/Contents/Resources/Documentation/DESIGN.md"
cp "$ROOT/docs/packaging.md" "$APP/Contents/Resources/Documentation/packaging.md"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/Documentation/LICENSE"
cp "$ROOT/package.toml" "$APP/Contents/Resources/Documentation/package.toml"

ICONSET="$TMP_DIR/NaxUI.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ICON_PNG" \
        --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$ICON_PNG" \
        --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/naxui.icns"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>naxui-native</string>
    <key>CFBundleIconFile</key>
    <string>naxui.icns</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>${BUNDLE_ID}.naxui</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>naxui</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>NaxUI Document</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>dev.naxui.naxdoc</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>naxdoc</string>
            </array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>dev.naxui.naxdoc</string>
            <key>UTTypeDescription</key>
            <string>NaxUI Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.json</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>naxdoc</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>application/vnd.naxui.naxdoc+json</string>
                </array>
            </dict>
        </dict>
    </array>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright (c) 2026 ZC Wang. MIT licensed.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF
printf 'APPL????' > "$APP/Contents/PkgInfo"

sign_app_bundle

if macos_notary_config_any; then
    APP_SIGNING_STATE="Developer ID signed (codesign verify passed; notarization deferred to external packaging manifest)"
    APP_NOTARY_STATE="deferred to external packaging manifest (notarization runs after the final signature)"
elif [[ -n "$MACOS_SIGNING_IDENTITY" ]]; then
    APP_SIGNING_STATE="Developer ID signed (codesign verify passed; notarization skipped: credentials not configured; not stapled)"
    APP_NOTARY_STATE="not-attempted (credentials not configured; see external packaging manifest)"
elif [[ "$MACOS_ADHOC" == 1 ]]; then
    APP_SIGNING_STATE="ad-hoc (not notarized)"
    APP_NOTARY_STATE="not-attempted (ad-hoc app; see external packaging manifest)"
else
    APP_SIGNING_STATE="skipped (ad-hoc disabled; NAXUI_MACOS_SIGNING_IDENTITY not configured)"
    APP_NOTARY_STATE="not-attempted (unsigned app; see external packaging manifest)"
fi

cat > "$APP/Contents/Resources/BUILD_INFO" <<EOF
format: 1
version: ${VERSION}
platform: macos-arm64
backend: ${BACKEND}
binary: Contents/MacOS/naxui-native
bundle: ${APP_NAME}.app
bundle_id: ${BUNDLE_ID}
minimum_macos: ${MIN_MACOS}
packaging: app-bundle+dmg
signing: ${APP_SIGNING_STATE}
notarization: ${APP_NOTARY_STATE}
EOF

# Re-seal the bundle after adding BUILD_INFO. The first signature proves the
# state; this second signature makes codesign cover every resource.
sign_app_bundle

if macos_notary_config_any; then
    notarize_and_staple_app
    DMG_NOTARY_STATE="not-attempted (app bundle notarized; DMG container not separately notarized)"
    DMG_STAPLE_STATE="not-applicable (app bundle stapled; DMG container not separately stapled)"
elif [[ -n "$MACOS_SIGNING_IDENTITY" ]]; then
    SIGNING_STATE="Developer ID signed (codesign verify passed; notarization skipped: credentials not configured; not stapled)"
    NOTARY_STATE="not-attempted (credentials not configured)"
    STAPLE_STATE="not-attempted (credentials not configured)"
    DMG_NOTARY_STATE="not-applicable (no notarization was performed)"
    DMG_STAPLE_STATE="not-applicable (no stapling was performed)"
else
    DMG_NOTARY_STATE="not-applicable (ad-hoc or unsigned app; no notarization was performed)"
    DMG_STAPLE_STATE="not-applicable (ad-hoc or unsigned app; no stapling was performed)"
fi

DMG_ROOT="$TMP_DIR/dmg-root"
mkdir -p "$DMG_ROOT"
ditto "$APP" "$DMG_ROOT/$APP_NAME.app"
ln -s /Applications "$DMG_ROOT/Applications"

echo "creating DMG with volume name '${VOLUME_NAME}'"
hdiutil create -volname "$VOLUME_NAME" -srcfolder "$DMG_ROOT" \
    -ov -format UDZO -fs HFS+ "$DMG"
hdiutil verify "$DMG"

MOUNT_DIR="$TMP_DIR/mnt"
mkdir -p "$MOUNT_DIR"
hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT_DIR" "$DMG" >/dev/null

if [[ ! -d "$MOUNT_DIR/$APP_NAME.app" ]]; then
    echo "error: mounted DMG is missing ${APP_NAME}.app" >&2
    exit 1
fi
if [[ ! -x "$MOUNT_DIR/$APP_NAME.app/Contents/MacOS/naxui-native" ]]; then
    echo "error: mounted app is missing an executable naxui-native" >&2
    exit 1
fi
if [[ "$(readlink "$MOUNT_DIR/Applications")" != "/Applications" ]]; then
    echo "error: mounted DMG Applications link does not point to /Applications" >&2
    exit 1
fi
if [[ "$SIGNING_STATE" != skipped* ]]; then
    "$CODESIGN_TOOL" --verify --strict --verbose=2 "$MOUNT_DIR/$APP_NAME.app"
    "$CODESIGN_TOOL" --verify --strict --verbose=2 \
        "$MOUNT_DIR/$APP_NAME.app/Contents/MacOS/naxui-native"
fi

hdiutil detach "$MOUNT_DIR" -quiet
MOUNT_DIR=""

write_checksum
verify_checksum

DMG_SHA256="$(awk '{print $1}' "$DMG_CHECKSUM")"
cat > "$PACKAGING_MANIFEST" <<EOF
format: 1
version: ${VERSION}
platform: macos-arm64
backend: ${BACKEND}
app: ${APP_NAME}.app
dmg: $(basename "$DMG")
dmg_sha256: ${DMG_SHA256}
signing: ${SIGNING_STATE}
notarization: ${NOTARY_STATE}
stapling: ${STAPLE_STATE}
dmg_notarization: ${DMG_NOTARY_STATE}
dmg_stapling: ${DMG_STAPLE_STATE}
EOF
SUCCESS=1

echo "wrote $APP"
echo "wrote $DMG"
echo "wrote $DMG_CHECKSUM"
echo "wrote $PACKAGING_MANIFEST"
echo "signing: $SIGNING_STATE"
echo "notarization: $NOTARY_STATE"
echo "dmg notarization: $DMG_NOTARY_STATE"
