#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

usage() {
    cat <<'EOF'
usage: make-update-manifest.sh --file <archive> --platform <linux|macos|windows> \
       --arch <x86_64|arm64> --kind <tar.gz|zip|dmg|deb|rpm|nsis> \
       [--version <version>] [--url <url>] [--path <path>] [--out <manifest.json>] \
       [--key <ed25519-private.pem> --key-id <id>]

The manifest records the archive's real size and SHA-256. When --key is set,
the manifest is signed over a canonical JSON encoding with the signature field
removed. Private keys must stay outside the repository.
EOF
}

FILE=""
PLATFORM=""
ARCH=""
KIND=""
VERSION=""
URL=""
MANIFEST_PATH=""
OUT=""
KEY=""
KEY_ID=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --file) FILE="${2:-}"; shift 2 ;;
        --platform) PLATFORM="${2:-}"; shift 2 ;;
        --arch) ARCH="${2:-}"; shift 2 ;;
        --kind) KIND="${2:-}"; shift 2 ;;
        --version) VERSION="${2:-}"; shift 2 ;;
        --url) URL="${2:-}"; shift 2 ;;
        --path) MANIFEST_PATH="${2:-}"; shift 2 ;;
        --out) OUT="${2:-}"; shift 2 ;;
        --key) KEY="${2:-}"; shift 2 ;;
        --key-id) KEY_ID="${2:-}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "error: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ -z "$FILE" || -z "$PLATFORM" || -z "$ARCH" || -z "$KIND" ]]; then
    usage >&2
    exit 2
fi
if [[ ! -f "$FILE" ]]; then
    echo "error: archive not found: $FILE" >&2
    exit 2
fi
case "$PLATFORM" in
    linux|macos|windows) ;;
    *)
        echo "error: --platform must be linux, macos, or windows" >&2
        exit 2
        ;;
esac
case "$ARCH" in
    x86_64|arm64) ;;
    *)
        echo "error: --arch must be x86_64 or arm64" >&2
        exit 2
        ;;
esac
case "$KIND" in
    tar.gz|zip|dmg|deb|rpm|nsis) ;;
    *)
        echo "error: --kind must be tar.gz, zip, dmg, deb, rpm, or nsis" >&2
        exit 2
        ;;
esac

if [[ -n "$KEY" && -z "$KEY_ID" ]]; then
    echo "error: --key requires --key-id" >&2
    exit 2
fi
if [[ -z "$KEY" && -n "$KEY_ID" ]]; then
    echo "error: --key-id requires --key" >&2
    exit 2
fi
if [[ -n "$KEY" && ! -f "$KEY" ]]; then
    echo "error: private key not found: $KEY" >&2
    exit 2
fi

for tool in jq openssl; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: ${tool} is required to build update manifests." >&2
        exit 2
    fi
done

if [[ -z "$VERSION" ]]; then
    VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/package.toml")"
fi
if [[ -z "$VERSION" ]]; then
    echo "error: could not determine version; pass --version" >&2
    exit 2
fi
if [[ -z "$MANIFEST_PATH" ]]; then
    MANIFEST_PATH="$(basename "$FILE")"
fi
if [[ -z "$OUT" ]]; then
    OUT="$(dirname "$FILE")/update-$(basename "$FILE").json"
fi

SIZE="$(wc -c < "$FILE" | tr -d '[:space:]')"
if command -v sha256sum >/dev/null 2>&1; then
    SHA256="$(sha256sum "$FILE" | awk '{print $1}')"
else
    SHA256="$(shasum -a 256 "$FILE" | awk '{print $1}')"
fi
if [[ ! "$SHA256" =~ ^[0-9a-f]{64}$ ]]; then
    echo "error: computed SHA-256 is not lowercase hex: $SHA256" >&2
    exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-update-manifest.XXXXXX")"
cleanup() {
    find "$TMP_DIR" -depth -delete 2>/dev/null || true
}
trap cleanup EXIT
UNSIGNED="$TMP_DIR/manifest.unsigned.json"

if [[ -n "$URL" ]]; then
    jq -n \
        --argjson schemaVersion 1 \
        --arg version "$VERSION" \
        --arg platform "$PLATFORM" \
        --arg arch "$ARCH" \
        --arg kind "$KIND" \
        --arg path "$MANIFEST_PATH" \
        --arg url "$URL" \
        --argjson size "$SIZE" \
        --arg sha256 "$SHA256" \
        '{
            schemaVersion: $schemaVersion,
            version: $version,
            artifacts: [{
                platform: $platform,
                arch: $arch,
                kind: $kind,
                archive: {path: $path, url: $url},
                size: $size,
                sha256: $sha256
            }]
        }' > "$UNSIGNED"
else
    jq -n \
        --argjson schemaVersion 1 \
        --arg version "$VERSION" \
        --arg platform "$PLATFORM" \
        --arg arch "$ARCH" \
        --arg kind "$KIND" \
        --arg path "$MANIFEST_PATH" \
        --argjson size "$SIZE" \
        --arg sha256 "$SHA256" \
        '{
            schemaVersion: $schemaVersion,
            version: $version,
            artifacts: [{
                platform: $platform,
                arch: $arch,
                kind: $kind,
                archive: {path: $path},
                size: $size,
                sha256: $sha256
            }]
        }' > "$UNSIGNED"
fi

mkdir -p "$(dirname "$OUT")"
TMP_OUT="$OUT.tmp.$$"
trap 'find "$TMP_DIR" -depth -delete 2>/dev/null || true; rm -f "$TMP_OUT"' EXIT

if [[ -n "$KEY" ]]; then
    PUBLIC="$TMP_DIR/public.pem"
    openssl pkey -in "$KEY" -pubout -out "$PUBLIC" >/dev/null 2>&1
    if ! openssl pkey -pubin -in "$PUBLIC" -text -noout 2>/dev/null | grep -q 'ED25519'; then
        echo "error: --key is not an Ed25519 private key" >&2
        exit 2
    fi

    jq -cS 'del(.signature)' "$UNSIGNED" > "$TMP_DIR/canonical.json"
    if ! openssl pkeyutl -sign -inkey "$KEY" -rawin \
        -in "$TMP_DIR/canonical.json" -out "$TMP_DIR/signature.bin" >/dev/null 2>&1; then
        echo "error: Ed25519 signing failed" >&2
        exit 1
    fi
    SIGNATURE_B64="$(base64 < "$TMP_DIR/signature.bin" | tr -d '\n')"
    if [[ -z "$SIGNATURE_B64" ]]; then
        echo "error: Ed25519 signing produced an empty signature" >&2
        exit 1
    fi
    jq \
        --arg keyId "$KEY_ID" \
        --arg value "$SIGNATURE_B64" \
        '.signature = {algorithm: "ed25519", keyId: $keyId, value: $value}' \
        "$UNSIGNED" > "$TMP_OUT"
else
    cp "$UNSIGNED" "$TMP_OUT"
fi

mv "$TMP_OUT" "$OUT"
SUCCESS=1

echo "wrote $OUT"
echo "version: $VERSION"
echo "artifact: $PLATFORM/$ARCH $KIND $(basename "$FILE")"
echo "size: $SIZE"
echo "sha256: $SHA256"
if [[ -n "$KEY" ]]; then
    echo "signing: ed25519 (keyId: $KEY_ID)"
else
    echo "signing: unsigned"
fi
