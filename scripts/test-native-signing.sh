#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_OS="$(uname -s)"
HOST_ARCH="$(uname -m)"

if [[ "$HOST_OS" != "Darwin" ]]; then
    echo "skip: macOS native signing test requires Darwin; this host is ${HOST_OS}."
    exit 0
fi
if [[ "$HOST_ARCH" != "arm64" ]]; then
    echo "error: the macOS packaging test requires arm64; this host reports ${HOST_ARCH}." >&2
    exit 2
fi

VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/package.toml")"
NAME="naxui-native-${VERSION}-macos-arm64"
ARTIFACT="$ROOT/dist/${NAME}.tar.gz"
CHECKSUM="$ARTIFACT.sha256"
BUILT_BINARY="$ROOT/build-macos/native_counter"
TMP_DIRS=()
MKTEMP_DIR=""

cleanup() {
    local dir
    for dir in "${TMP_DIRS[@]}"; do
        find "$dir" -depth -delete 2>/dev/null || true
    done
}
trap cleanup EXIT

remove_path() {
    local path="$1"
    if [[ -e "$path" ]]; then
        find "$path" -depth -delete
    fi
}

new_tmp_dir() {
    MKTEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-signing-test.XXXXXX")"
    TMP_DIRS+=("$MKTEMP_DIR")
}

expect_missing_config_failure() {
    local label="$1"
    local expected_message="$2"
    shift 2

    mkdir -p "$ROOT/dist"
    printf 'stale archive from a previous run\n' > "$ARTIFACT"
    printf 'stale checksum from a previous run\n' > "$CHECKSUM"
    local log_dir
    new_tmp_dir
    log_dir="$MKTEMP_DIR"
    local log="$log_dir/package.log"

    if "$@" >"$log" 2>&1; then
        echo "error: ${label} unexpectedly succeeded" >&2
        cat "$log" >&2
        exit 1
    fi
    if ! grep -Fq "$expected_message" "$log"; then
        echo "error: ${label} failed without the expected message '${expected_message}'" >&2
        cat "$log" >&2
        exit 1
    fi
    if [[ -e "$ARTIFACT" || -e "$CHECKSUM" ]]; then
        echo "error: ${label} left a stale archive or checksum behind" >&2
        exit 1
    fi
    echo "expected fail-closed: ${label}"
}

if [[ ! -x "$BUILT_BINARY" ]]; then
    bash "$ROOT/scripts/build-native-macos.sh"
fi
if [[ ! -x "$BUILT_BINARY" ]]; then
    echo "error: expected built macOS binary at $BUILT_BINARY" >&2
    exit 2
fi

CLEAN_ENV=(
    env
    -u NAXUI_REQUIRE_SIGNING
    -u NAXUI_MACOS_SIGNING_IDENTITY
    -u NAXUI_MACOS_ADHOC
    -u NAXUI_MACOS_CODESIGN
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
)

expect_missing_config_failure \
    "missing Developer ID identity" \
    "NAXUI_MACOS_SIGNING_IDENTITY is not set" \
    "${CLEAN_ENV[@]}" NAXUI_REQUIRE_SIGNING=1 NAXUI_PACKAGE_SKIP_BUILD=1 \
    "$ROOT/scripts/package-native.sh"

expect_missing_config_failure \
    "missing notarization credentials" \
    "requires notarization credentials" \
    "${CLEAN_ENV[@]}" \
    NAXUI_REQUIRE_SIGNING=1 \
    NAXUI_PACKAGE_SKIP_BUILD=1 \
    "NAXUI_MACOS_SIGNING_IDENTITY=Developer ID Application: NaxUI Test (TEST)" \
    "$ROOT/scripts/package-native.sh"

remove_path "$ARTIFACT"
remove_path "$CHECKSUM"
"${CLEAN_ENV[@]}" NAXUI_PACKAGE_SKIP_BUILD=1 "$ROOT/scripts/package-native.sh"

"$ROOT/scripts/verify-native-artifact.sh" "$ARTIFACT"

new_tmp_dir
extract_dir="$MKTEMP_DIR"
tar -xzf "$ARTIFACT" -C "$extract_dir"
stage="$extract_dir/$NAME"
if [[ ! -x "$stage/naxui-native" ]]; then
    echo "error: extracted archive is missing executable $NAME/naxui-native" >&2
    exit 1
fi
if ! grep -Fqx "signing: ad-hoc (not notarized)" "$stage/BUILD_INFO"; then
    echo "error: BUILD_INFO does not record the ad-hoc signing state" >&2
    cat "$stage/BUILD_INFO" >&2
    exit 1
fi

codesign --verify --strict --verbose=2 "$stage/naxui-native"
signature_details="$(codesign -d --verbose=4 "$stage/naxui-native" 2>&1)"
if ! printf '%s\n' "$signature_details" | grep -q '^Signature=adhoc$'; then
    echo "error: extracted binary does not have an ad-hoc signature" >&2
    printf '%s\n' "$signature_details" >&2
    exit 1
fi
if ! printf '%s\n' "$signature_details" | grep -Eq 'flags=0x[0-9a-f]+\(adhoc,runtime\)'; then
    echo "error: extracted binary is missing the hardened runtime flag" >&2
    printf '%s\n' "$signature_details" >&2
    exit 1
fi

echo "ad-hoc signing passed: $(basename "$ARTIFACT")"
echo "verify-native-artifact passed; codesign --verify --strict passed; runtime flag present"
echo "fail-closed checks passed for missing identity and missing notarization credentials"
