#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MAKE="$ROOT/scripts/make-update-manifest.sh"
VERIFY="$ROOT/scripts/verify-update-manifest.sh"

for tool in jq openssl; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: ${tool} is required for update-manifest tests" >&2
        exit 2
    fi
done

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-manifest-test.XXXXXX")"
cleanup() {
    find "$TMP_DIR" -depth -delete 2>/dev/null || true
}
trap cleanup EXIT

ARTIFACT="$TMP_DIR/naxui-test-macos-arm64.dmg"
printf 'naxui manifest fixture %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$ARTIFACT"
KEY="$TMP_DIR/test-ed25519-private.pem"
PUBLIC="$TMP_DIR/test-ed25519-public.pem"
openssl genpkey -algorithm ED25519 -out "$KEY" >/dev/null 2>&1
openssl pkey -in "$KEY" -pubout -out "$PUBLIC" >/dev/null 2>&1

SIGNED="$TMP_DIR/signed.json"
"$MAKE" --file "$ARTIFACT" --platform macos --arch arm64 --kind dmg \
    --path "$(basename "$ARTIFACT")" \
    --key "$KEY" --key-id test-key-2026 --out "$SIGNED"

jq -e '.schemaVersion == 1 and .artifacts[0].platform == "macos" and
       .artifacts[0].arch == "arm64" and .artifacts[0].kind == "dmg" and
       .signature.algorithm == "ed25519" and .signature.keyId == "test-key-2026" and
       (.signature.value | length > 40)' "$SIGNED" >/dev/null

"$VERIFY" --manifest "$SIGNED" --file "$ARTIFACT" \
    --platform macos --arch arm64 --kind dmg \
    --public-key "$PUBLIC" --require-signature
echo "signed manifest verification passed"

mkdir -p "$TMP_DIR/tamper-size"
cp "$ARTIFACT" "$TMP_DIR/tamper-size/$(basename "$ARTIFACT")"
printf 'tamper\n' >> "$TMP_DIR/tamper-size/$(basename "$ARTIFACT")"
if "$VERIFY" --manifest "$SIGNED" --file "$TMP_DIR/tamper-size/$(basename "$ARTIFACT")" \
    --platform macos --arch arm64 --public-key "$PUBLIC" --require-signature \
    >"$TMP_DIR/tamper.log" 2>&1; then
    echo "error: tampered archive unexpectedly verified" >&2
    exit 1
fi
grep -Fq 'size mismatch' "$TMP_DIR/tamper.log"
echo "size-tamper detection passed"

mkdir -p "$TMP_DIR/tamper-sha"
cp "$ARTIFACT" "$TMP_DIR/tamper-sha/$(basename "$ARTIFACT")"
printf 'X' | dd of="$TMP_DIR/tamper-sha/$(basename "$ARTIFACT")" bs=1 seek=0 conv=notrunc 2>/dev/null
if "$VERIFY" --manifest "$SIGNED" --file "$TMP_DIR/tamper-sha/$(basename "$ARTIFACT")" \
    --platform macos --arch arm64 --public-key "$PUBLIC" --require-signature \
    >"$TMP_DIR/tamper-sha.log" 2>&1; then
    echo "error: same-size tampered archive unexpectedly verified" >&2
    exit 1
fi
grep -Fq 'SHA-256 mismatch' "$TMP_DIR/tamper-sha.log"
echo "same-size SHA-256 tamper detection passed"

if "$VERIFY" --manifest "$SIGNED" --file "$ARTIFACT" \
    --platform linux --arch x86_64 --public-key "$PUBLIC" --require-signature \
    >"$TMP_DIR/wrong-platform.log" 2>&1; then
    echo "error: wrong platform unexpectedly verified" >&2
    exit 1
fi
grep -Fq 'no artifact for linux/x86_64' "$TMP_DIR/wrong-platform.log"
echo "wrong-platform rejection passed"

if "$VERIFY" --manifest "$SIGNED" --file "$ARTIFACT" \
    --platform macos --arch x86_64 --public-key "$PUBLIC" --require-signature \
    >"$TMP_DIR/wrong-arch.log" 2>&1; then
    echo "error: wrong arch unexpectedly verified" >&2
    exit 1
fi
grep -Fq 'no artifact for macos/x86_64' "$TMP_DIR/wrong-arch.log"
echo "wrong-arch rejection passed"

UNSIGNED="$TMP_DIR/unsigned.json"
"$MAKE" --file "$ARTIFACT" --platform macos --arch arm64 --kind dmg \
    --out "$UNSIGNED"
if jq -e 'has("signature")' "$UNSIGNED" >/dev/null; then
    echo "error: unsigned manifest unexpectedly carries a signature field" >&2
    exit 1
fi
"$VERIFY" --manifest "$UNSIGNED" --file "$ARTIFACT" \
    --platform macos --arch arm64 --kind dmg
if "$VERIFY" --manifest "$UNSIGNED" --file "$ARTIFACT" \
    --platform macos --arch arm64 --public-key "$PUBLIC" --require-signature \
    >"$TMP_DIR/unsigned-required.log" 2>&1; then
    echo "error: unsigned manifest passed --require-signature" >&2
    exit 1
fi
grep -Fq 'signature is required but missing' "$TMP_DIR/unsigned-required.log"
echo "unsigned-when-required rejection passed"

if "$VERIFY" --manifest "$SIGNED" --file "$ARTIFACT" \
    --platform macos --arch arm64 --require-signature \
    >"$TMP_DIR/no-public-key.log" 2>&1; then
    echo "error: --require-signature without a public key unexpectedly succeeded" >&2
    exit 1
fi
grep -Fq 'requires --public-key' "$TMP_DIR/no-public-key.log"
echo "missing-public-key rejection passed"

BAD_SIGNATURE="$TMP_DIR/bad-signature.json"
jq '.signature.value = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"' \
    "$SIGNED" > "$BAD_SIGNATURE"
if "$VERIFY" --manifest "$BAD_SIGNATURE" --file "$ARTIFACT" \
    --platform macos --arch arm64 --public-key "$PUBLIC" --require-signature \
    >"$TMP_DIR/bad-signature.log" 2>&1; then
    echo "error: invalid signature unexpectedly verified" >&2
    exit 1
fi
grep -Fq 'signature verification failed' "$TMP_DIR/bad-signature.log"
echo "invalid-signature rejection passed"

if "$MAKE" --file "$ARTIFACT" --platform macos --arch arm64 --kind dmg \
    --key "$KEY" --out "$TMP_DIR/no-key-id.json" \
    >"$TMP_DIR/no-key-id.log" 2>&1; then
    echo "error: --key without --key-id unexpectedly succeeded" >&2
    exit 1
fi
if [[ -e "$TMP_DIR/no-key-id.json" ]]; then
    echo "error: failed key configuration left a manifest behind" >&2
    exit 1
fi
grep -Fq -- '--key requires --key-id' "$TMP_DIR/no-key-id.log"
echo "missing-key-id fail-closed check passed"

echo "update-manifest-tests: PASS"
