#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
usage: verify-update-manifest.sh --manifest <manifest.json> --file <archive> \
       --platform <linux|macos|windows> --arch <x86_64|arm64> \
       [--kind <tar.gz|zip|dmg|deb|rpm|nsis>] \
       [--public-key <ed25519-public.pem>] [--require-signature]

The verifier selects exactly one platform/arch artifact, checks its recorded
size and SHA-256 against the local file, and verifies the manifest Ed25519
signature when present. --require-signature fails closed without one.
EOF
}

MANIFEST=""
FILE=""
PLATFORM=""
ARCH=""
KIND=""
PUBLIC_KEY=""
REQUIRE_SIGNATURE=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --manifest) MANIFEST="${2:-}"; shift 2 ;;
        --file) FILE="${2:-}"; shift 2 ;;
        --platform) PLATFORM="${2:-}"; shift 2 ;;
        --arch) ARCH="${2:-}"; shift 2 ;;
        --kind) KIND="${2:-}"; shift 2 ;;
        --public-key) PUBLIC_KEY="${2:-}"; shift 2 ;;
        --require-signature) REQUIRE_SIGNATURE=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "error: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ -z "$MANIFEST" || -z "$FILE" || -z "$PLATFORM" || -z "$ARCH" ]]; then
    usage >&2
    exit 2
fi
if [[ ! -f "$MANIFEST" ]]; then
    echo "error: manifest not found: $MANIFEST" >&2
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
if [[ -n "$KIND" ]]; then
    case "$KIND" in
        tar.gz|zip|dmg|deb|rpm|nsis) ;;
        *)
            echo "error: --kind must be tar.gz, zip, dmg, deb, rpm, or nsis" >&2
            exit 2
            ;;
    esac
fi
if [[ "$REQUIRE_SIGNATURE" == 1 && -z "$PUBLIC_KEY" ]]; then
    echo "error: --require-signature requires --public-key" >&2
    exit 2
fi
if [[ -n "$PUBLIC_KEY" && ! -f "$PUBLIC_KEY" ]]; then
    echo "error: public key not found: $PUBLIC_KEY" >&2
    exit 2
fi

for tool in jq openssl; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: ${tool} is required to verify update manifests." >&2
        exit 2
    fi
done

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-verify-manifest.XXXXXX")"
cleanup() {
    find "$TMP_DIR" -depth -delete 2>/dev/null || true
}
trap cleanup EXIT

if ! jq -e '
    .schemaVersion == 1 and
    (.version | type == "string" and length > 0) and
    (.artifacts | type == "array" and length > 0) and
    (all(.artifacts[]; (
        (.platform == "linux" or .platform == "macos" or .platform == "windows") and
        (.arch == "x86_64" or .arch == "arm64") and
        (.kind == "tar.gz" or .kind == "zip" or .kind == "dmg" or .kind == "deb" or .kind == "rpm" or .kind == "nsis") and
        (.archive | type == "object") and
        (.archive.path | type == "string" and length > 0) and
        ((.archive.url == null) or (.archive.url | type == "string" and length > 0)) and
        (.size | type == "number" and . >= 0 and floor == .) and
        (.sha256 | type == "string" and test("^[0-9a-f]{64}$"))
    )))
' "$MANIFEST" >/dev/null; then
    echo "error: manifest does not satisfy the NaxUI update-manifest schema" >&2
    exit 1
fi

MATCHES="$(jq --arg platform "$PLATFORM" --arg arch "$ARCH" \
    '[.artifacts[] | select(.platform == $platform and .arch == $arch)] | length' "$MANIFEST")"
if [[ "$MATCHES" == "0" ]]; then
    echo "error: manifest has no artifact for ${PLATFORM}/${ARCH}" >&2
    exit 1
fi
if [[ "$MATCHES" != "1" ]]; then
    echo "error: manifest has ambiguous artifacts for ${PLATFORM}/${ARCH} (${MATCHES} matches)" >&2
    exit 1
fi

ARTIFACT_KIND="$(jq -r --arg platform "$PLATFORM" --arg arch "$ARCH" \
    '.artifacts[] | select(.platform == $platform and .arch == $arch) | .kind' "$MANIFEST")"
ARTIFACT_PATH="$(jq -r --arg platform "$PLATFORM" --arg arch "$ARCH" \
    '.artifacts[] | select(.platform == $platform and .arch == $arch) | .archive.path' "$MANIFEST")"
ARTIFACT_SIZE="$(jq -r --arg platform "$PLATFORM" --arg arch "$ARCH" \
    '.artifacts[] | select(.platform == $platform and .arch == $arch) | .size' "$MANIFEST")"
ARTIFACT_SHA="$(jq -r --arg platform "$PLATFORM" --arg arch "$ARCH" \
    '.artifacts[] | select(.platform == $platform and .arch == $arch) | .sha256' "$MANIFEST")"

if [[ -n "$KIND" && "$ARTIFACT_KIND" != "$KIND" ]]; then
    echo "error: manifest kind ${ARTIFACT_KIND} does not match expected ${KIND}" >&2
    exit 1
fi
if [[ "$(basename "$ARTIFACT_PATH")" != "$(basename "$FILE")" ]]; then
    echo "error: manifest archive.path basename does not match the local file" >&2
    echo "       manifest: $(basename "$ARTIFACT_PATH")" >&2
    echo "       file:     $(basename "$FILE")" >&2
    exit 1
fi

ACTUAL_SIZE="$(wc -c < "$FILE" | tr -d '[:space:]')"
if [[ "$ACTUAL_SIZE" != "$ARTIFACT_SIZE" ]]; then
    echo "error: size mismatch for $(basename "$FILE"): manifest=${ARTIFACT_SIZE} actual=${ACTUAL_SIZE}" >&2
    exit 1
fi
if command -v sha256sum >/dev/null 2>&1; then
    ACTUAL_SHA="$(sha256sum "$FILE" | awk '{print $1}')"
else
    ACTUAL_SHA="$(shasum -a 256 "$FILE" | awk '{print $1}')"
fi
if [[ "$ACTUAL_SHA" != "$ARTIFACT_SHA" ]]; then
    echo "error: SHA-256 mismatch for $(basename "$FILE"): manifest=${ARTIFACT_SHA} actual=${ACTUAL_SHA}" >&2
    exit 1
fi

SIGNATURE_PRESENT="$(jq '.signature != null and (.signature | type) == "object"' "$MANIFEST")"
if [[ "$REQUIRE_SIGNATURE" == 1 && "$SIGNATURE_PRESENT" != "true" ]]; then
    echo "error: manifest signature is required but missing" >&2
    exit 1
fi

if [[ "$SIGNATURE_PRESENT" == "true" ]]; then
    if [[ -z "$PUBLIC_KEY" ]]; then
        echo "error: manifest carries a signature but no --public-key was provided" >&2
        exit 1
    fi
    ALGORITHM="$(jq -r '.signature.algorithm // empty' "$MANIFEST")"
    KEY_ID="$(jq -r '.signature.keyId // empty' "$MANIFEST")"
    SIGNATURE_VALUE="$(jq -r '.signature.value // empty' "$MANIFEST")"
    if [[ "$ALGORITHM" != "ed25519" || -z "$KEY_ID" || -z "$SIGNATURE_VALUE" ]]; then
        echo "error: manifest signature object is incomplete or not Ed25519" >&2
        exit 1
    fi
    jq -cS 'del(.signature)' "$MANIFEST" > "$TMP_DIR/canonical.json"
    if ! printf '%s' "$SIGNATURE_VALUE" | openssl base64 -d -A > "$TMP_DIR/signature.bin" 2>/dev/null; then
        echo "error: manifest signature is not valid base64" >&2
        exit 1
    fi
    if [[ ! -s "$TMP_DIR/signature.bin" ]]; then
        echo "error: manifest signature decoded to an empty value" >&2
        exit 1
    fi
    if ! openssl pkeyutl -verify -pubin -inkey "$PUBLIC_KEY" -rawin \
        -in "$TMP_DIR/canonical.json" -sigfile "$TMP_DIR/signature.bin" >/dev/null 2>&1; then
        echo "error: Ed25519 signature verification failed" >&2
        exit 1
    fi
    SIGNATURE_STATE="ed25519 verified (keyId: ${KEY_ID})"
else
    SIGNATURE_STATE="unsigned"
fi

echo "verified $(basename "$FILE")"
echo "  manifest: $(basename "$MANIFEST")"
echo "  version: $(jq -r '.version' "$MANIFEST")"
echo "  artifact: ${PLATFORM}/${ARCH} ${ARTIFACT_KIND}"
echo "  size: ${ACTUAL_SIZE}"
echo "  sha256: ${ACTUAL_SHA}"
echo "  signature: ${SIGNATURE_STATE}"
