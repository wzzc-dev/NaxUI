#!/usr/bin/env bash
set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARCHIVE_HELPER="$SCRIPT_DIR/naxui_update_archive.py"

DEFAULT_TIMEOUT=300
DEFAULT_MAX_MANIFEST_BYTES=1048576
DEFAULT_MAX_ARCHIVE_BYTES=268435456
DEFAULT_MAX_EXTRACTED_BYTES=536870912
DEFAULT_MAX_ENTRIES=20000

COMMAND=""
STATE_DIR=""
KEYRING=""
KEYRING_EXPLICIT=0
TARGET_ARG=""
PLATFORM=""
ARCH=""
CURRENT_VERSION_ARG=""
MANIFEST_ARG=""
ARTIFACT_ARG=""
TIMEOUT="$DEFAULT_TIMEOUT"
MAX_MANIFEST_BYTES="$DEFAULT_MAX_MANIFEST_BYTES"
MAX_ARCHIVE_BYTES="$DEFAULT_MAX_ARCHIVE_BYTES"
MAX_EXTRACTED_BYTES="$DEFAULT_MAX_EXTRACTED_BYTES"
MAX_ENTRIES="$DEFAULT_MAX_ENTRIES"
ALLOW_INSECURE_HTTP=0

OPENSSL_BIN="${NAXUI_OPENSSL:-openssl}"
WORK_TMP=""
STAGE_TMP=""
NEW_TMP=""
HELD_TMP=""
LOCK_DIR=""
MANIFEST_LOCAL=""
MANIFEST_SOURCE=""
MANIFEST_DIR=""
MANIFEST_ORIGINAL=""
MANIFEST_VERSION=""
ARTIFACT_KIND=""
ARTIFACT_PATH=""
ARTIFACT_URL=""
ARTIFACT_SIZE=""
ARTIFACT_SHA=""
SIGNATURE_KEY_ID=""
TARGET_ABS=""
TARGET_KIND=""
CURRENT_VERSION=""

usage() {
    cat <<'EOF'
usage: naxui-update.sh <check|stage|apply|rollback|status> [options]

Commands:
  check     Validate a local/HTTPS manifest and compare its version to the
            installed version. Prints status=up-to-date, update-available, or
            downgrade-rejected (exit 1).
  stage     Verify the signed manifest and tar.gz artifact, extract it safely,
            and put a validated candidate under the state directory without
            touching the installed target.
  apply     Atomically install the staged candidate, preserving a backup of the
            previous target. The application must already be stopped.
  rollback  Restore the most recent backup from the state directory.
  status    Print state directory, target, current/staged versions, and the
            most recent backup.

Common options:
  --state-dir <dir>          State directory. Default: macOS
                             ~/Library/Application Support/NaxUI/updater;
                             Linux ${XDG_STATE_HOME:-~/.local/state}/naxui/updater
  --keyring <dir>            Directory of <keyId>.pem Ed25519 public keys.
                             Default: <state-dir>/keyring
  --platform <macos|linux>   Override detected platform (normally auto-detected)
  --arch <arm64|x86_64>      Override detected architecture (normally detected)
  --current-version <ver>    Installed version for check/stage/apply. If omitted,
                             read currentVersion from <state-dir>/state.json.
  --timeout <seconds>        Network timeout in seconds (default: 300)
  --max-manifest-bytes <n>   Manifest download limit (default: 1048576)
  --max-archive-bytes <n>    Archive download limit (default: 268435456)
  --max-extracted-bytes <n>  Extracted payload limit (default: 536870912)
  --max-entries <n>          Archive entry limit (default: 20000)
  --allow-insecure-http      Allow http:// only for loopback test servers.
                             HTTPS certificate verification is never disabled.
  -h, --help                 Show this help.

check/stage options:
  --manifest <path|url>      Local manifest path, file:// URL, or HTTPS URL.
                             http:// is accepted only with
                             --allow-insecure-http and a loopback host.

stage options:
  --target <path>            Existing application directory or single-file target.
  --artifact <path|url>      Optional local/file:// /HTTPS artifact override. The
                             manifest signature, size, and SHA-256 still apply.

apply/rollback options:
  --target <path>            Optional; defaults to the staged/state target and
                             must match it exactly when supplied.

Versions must be stable MAJOR.MINOR.PATCH. Pre-release/build metadata is rejected,
as are downgrades. Runtime payloads are single-root tar.gz archives only.
EOF
}

error() {
    printf 'error: %s\n' "$*" >&2
}

die() {
    error "$*"
    exit 1
}

usage_error() {
    error "$*"
    usage >&2
    exit 2
}

remove_path() {
    local path="$1"
    if [[ -e "$path" || -L "$path" ]]; then
        find "$path" -depth -delete >/dev/null 2>&1 || true
    fi
}

cleanup() {
    if [[ -n "$WORK_TMP" ]]; then
        remove_path "$WORK_TMP"
    fi
    if [[ -n "$STAGE_TMP" ]]; then
        remove_path "$STAGE_TMP"
    fi
    if [[ -n "$NEW_TMP" ]]; then
        remove_path "$NEW_TMP"
    fi
    if [[ -n "$HELD_TMP" ]]; then
        :
    fi
    if [[ -n "$LOCK_DIR" && -d "$LOCK_DIR" ]]; then
        rmdir "$LOCK_DIR" 2>/dev/null || true
    fi
}
trap cleanup EXIT

require_positive_integer() {
    local value="$1"
    local option="$2"
    [[ "$value" =~ ^[1-9][0-9]*$ ]] || usage_error "$option must be a positive integer"
}

require_tools() {
    local tools="$1"
    local tool
    for tool in $tools; do
        command -v "$tool" >/dev/null 2>&1 || die "$tool is required"
    done
    if ! command -v sha256sum >/dev/null 2>&1 &&
        ! command -v shasum >/dev/null 2>&1; then
        die "sha256sum or shasum is required"
    fi
    if [[ " $tools " == *" openssl "* ]]; then
        command -v "$OPENSSL_BIN" >/dev/null 2>&1 || die "$OPENSSL_BIN is required"
        if ! "$OPENSSL_BIN" pkeyutl -help 2>&1 | grep -q -- '-rawin'; then
            local candidate=""
            if command -v brew >/dev/null 2>&1; then
                candidate="$(brew --prefix openssl@3 2>/dev/null || true)"
                if [[ -n "$candidate" && -x "$candidate/bin/openssl" ]]; then
                    candidate="$candidate/bin/openssl"
                else
                    candidate=""
                fi
            fi
            if [[ -n "$candidate" ]] &&
                "$candidate" pkeyutl -help 2>&1 | grep -q -- '-rawin'; then
                OPENSSL_BIN="$candidate"
            else
                die "OpenSSL 3+ with Ed25519 pkeyutl -rawin is required; set NAXUI_OPENSSL"
            fi
        fi
    fi
}

sha256_file() {
    local file="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$file" | awk '{print $1}'
    else
        shasum -a 256 "$file" | awk '{print $1}'
    fi
}

file_size() {
    wc -c < "$1" | tr -d '[:space:]'
}

timestamp_utc() {
    date -u '+%Y-%m-%dT%H:%M:%SZ'
}

validate_version() {
    local value="$1"
    local label="$2"
    if [[ "$value" == *-* || "$value" == *+* ]]; then
        die "$label must be stable MAJOR.MINOR.PATCH; pre-release/build metadata is not supported: $value"
    fi
    if [[ ! "$value" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
        die "$label is not a valid stable MAJOR.MINOR.PATCH version: $value"
    fi
}

semver_compare() {
    local left="$1"
    local right="$2"
    local l1 l2 l3 r1 r2 r3
    IFS=. read -r l1 l2 l3 <<< "$left"
    IFS=. read -r r1 r2 r3 <<< "$right"
    local pairs=("$l1:$r1" "$l2:$r2" "$l3:$r3")
    local pair left_part right_part
    for pair in "${pairs[@]}"; do
        left_part="${pair%%:*}"
        right_part="${pair#*:}"
        if (( ${#left_part} < ${#right_part} )); then
            printf '%s\n' -1
            return 0
        fi
        if (( ${#left_part} > ${#right_part} )); then
            printf '%s\n' 1
            return 0
        fi
        if [[ "$left_part" < "$right_part" ]]; then
            printf '%s\n' -1
            return 0
        fi
        if [[ "$left_part" > "$right_part" ]]; then
            printf '%s\n' 1
            return 0
        fi
    done
    printf '%s\n' 0
}

default_state_dir() {
    if [[ -n "${NAXUI_UPDATE_STATE_DIR:-}" ]]; then
        printf '%s\n' "$NAXUI_UPDATE_STATE_DIR"
        return 0
    fi
    case "$(uname -s)" in
        Darwin)
            printf '%s\n' "$HOME/Library/Application Support/NaxUI/updater"
            ;;
        Linux)
            printf '%s\n' "${XDG_STATE_HOME:-$HOME/.local/state}/naxui/updater"
            ;;
        *)
            printf '%s\n' "${XDG_STATE_HOME:-$HOME/.local/state}/naxui/updater"
            ;;
    esac
}

detect_platform() {
    if [[ -n "$PLATFORM" ]]; then
        return 0
    fi
    case "$(uname -s)" in
        Darwin)
            PLATFORM=macos
            ;;
        Linux)
            PLATFORM=linux
            ;;
        MINGW*|MSYS*|CYGWIN*)
            die "the POSIX updater does not implement Windows; use a native Windows updater path"
            ;;
        *)
            die "unsupported host platform: $(uname -s)"
            ;;
    esac
}

detect_arch() {
    if [[ -n "$ARCH" ]]; then
        return 0
    fi
    case "$(uname -m)" in
        arm64|aarch64)
            ARCH=arm64
            ;;
        x86_64|amd64)
            ARCH=x86_64
            ;;
        *)
            die "unsupported host architecture: $(uname -m)"
            ;;
    esac
}

absolute_existing_file() {
    local input="$1"
    local label="$2"
    local path parent
    if [[ "$input" == /* ]]; then
        path="$input"
    else
        path="$(pwd)/$input"
    fi
    parent="$(cd "$(dirname "$path")" 2>/dev/null && pwd -P)" ||
        die "$label directory does not exist: $input"
    path="$parent/$(basename "$path")"
    [[ -f "$path" ]] || die "$label not found: $input"
    printf '%s\n' "$path"
}

canonicalize_target() {
    local input="$1"
    local parent name
    [[ -n "$input" ]] || die "--target is required"
    [[ ! -L "$input" ]] || die "target must not be a symlink: $input"
    [[ -e "$input" ]] || die "target does not exist: $input"
    parent="$(cd "$(dirname "$input")" 2>/dev/null && pwd -P)" ||
        die "target parent directory does not exist: $input"
    name="$(basename "$input")"
    if [[ "$name" == "/" || "$name" == "." || "$name" == ".." ]]; then
        die "target path is not a replaceable file or directory: $input"
    fi
    TARGET_ABS="$parent/$name"
    if [[ -d "$TARGET_ABS" ]]; then
        TARGET_KIND="directory"
    elif [[ -f "$TARGET_ABS" ]]; then
        TARGET_KIND="file"
    else
        die "target is not a regular file or directory: $input"
    fi
}

ensure_state_dir() {
    mkdir -p "$STATE_DIR"
    chmod 700 "$STATE_DIR"
    STATE_DIR="$(cd "$STATE_DIR" && pwd -P)"
    if [[ "$KEYRING_EXPLICIT" != 1 ]]; then
        KEYRING="$STATE_DIR/keyring"
    fi
}

absolute_state_path() {
    if [[ "$STATE_DIR" == /* ]]; then
        printf '%s\n' "$STATE_DIR"
    else
        printf '%s\n' "$(pwd)/$STATE_DIR"
    fi
}

acquire_lock() {
    LOCK_DIR="$STATE_DIR/.lock"
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        die "another updater operation is running, or a stale lock exists at $LOCK_DIR"
    fi
}

cleanup_abandoned_temps() {
    local path
    for path in "$STATE_DIR"/staging/.tmp.* "$STATE_DIR"/backups/.tmp.* \
        "$STATE_DIR"/.state.json.tmp.*; do
        if [[ -e "$path" || -L "$path" ]]; then
            remove_path "$path"
        fi
    done
}

manifest_is_remote() {
    [[ "$1" == http://* || "$1" == https://* ]]
}

is_loopback_http_url() {
    [[ "$1" =~ ^http://(127\.0\.0\.1|localhost|\[::1\])(:[0-9]+)?/ ]]
}

download_url() {
    local url="$1"
    local output="$2"
    local max_bytes="$3"
    local label="$4"
    local actual

    remove_path "$output"
    case "$url" in
        https://*)
            if ! curl --fail --silent --show-error --location --max-redirs 5 \
                --proto '=https' --proto-redir '=https' --tlsv1.2 \
                --connect-timeout 15 --max-time "$TIMEOUT" \
                --max-filesize "$max_bytes" --output "$output" "$url"; then
                remove_path "$output"
                die "failed to download $label over HTTPS (TLS verification required): $url"
            fi
            ;;
        http://*)
            [[ "$ALLOW_INSECURE_HTTP" == 1 ]] ||
                die "HTTP is disabled for production paths; use HTTPS or pass --allow-insecure-http for a loopback test server"
            is_loopback_http_url "$url" ||
                die "HTTP is allowed only for loopback test servers: $url"
            if ! curl --fail --silent --show-error --max-redirs 0 \
                --proto '=http' --proto-redir '=http' \
                --connect-timeout 15 --max-time "$TIMEOUT" \
                --max-filesize "$max_bytes" --output "$output" "$url"; then
                remove_path "$output"
                die "failed to download $label from loopback HTTP server: $url"
            fi
            ;;
        file://*)
            local file_path
            file_path="$(python3 "$ARCHIVE_HELPER" file-url --url "$url")" ||
                die "invalid file URL: $url"
            copy_local_file_limited "$file_path" "$output" "$max_bytes" "$label"
            return 0
            ;;
        *)
            die "unsupported URL scheme for $label (HTTPS, file, or local path required): $url"
            ;;
    esac

    [[ -f "$output" ]] || die "$label download did not create a file"
    actual="$(file_size "$output")"
    if (( actual > max_bytes )); then
        remove_path "$output"
        die "$label exceeds the limit of $max_bytes bytes"
    fi
    if (( actual == 0 )); then
        remove_path "$output"
        die "$label is empty"
    fi
}

copy_local_file_limited() {
    local input="$1"
    local output="$2"
    local max_bytes="$3"
    local label="$4"
    local source actual
    source="$(absolute_existing_file "$input" "$label")"
    actual="$(file_size "$source")"
    if (( actual > max_bytes )); then
        die "$label exceeds the limit of $max_bytes bytes"
    fi
    cp "$source" "$output"
}

resolve_manifest() {
    local input="$1"
    local size
    MANIFEST_ORIGINAL="$input"
    MANIFEST_SOURCE=local
    MANIFEST_DIR=""
    remove_path "$WORK_TMP/manifest.json"

    case "$input" in
        https://*)
            MANIFEST_SOURCE=remote
            download_url "$input" "$WORK_TMP/manifest.json" \
                "$MAX_MANIFEST_BYTES" "manifest"
            MANIFEST_LOCAL="$WORK_TMP/manifest.json"
            ;;
        http://*)
            MANIFEST_SOURCE=remote
            download_url "$input" "$WORK_TMP/manifest.json" \
                "$MAX_MANIFEST_BYTES" "manifest"
            MANIFEST_LOCAL="$WORK_TMP/manifest.json"
            ;;
        file://*)
            MANIFEST_LOCAL="$(python3 "$ARCHIVE_HELPER" file-url --url "$input")" ||
                die "invalid file URL: $input"
            MANIFEST_LOCAL="$(absolute_existing_file "$MANIFEST_LOCAL" "manifest")"
            MANIFEST_DIR="$(dirname "$MANIFEST_LOCAL")"
            ;;
        *://*)
            die "unsupported manifest URL scheme: $input"
            ;;
        *)
            MANIFEST_LOCAL="$(absolute_existing_file "$input" "manifest")"
            MANIFEST_DIR="$(dirname "$MANIFEST_LOCAL")"
            ;;
    esac

    size="$(file_size "$MANIFEST_LOCAL")"
    if (( size > MAX_MANIFEST_BYTES )); then
        die "manifest exceeds the limit of $MAX_MANIFEST_BYTES bytes"
    fi
}

validate_manifest_schema() {
    local manifest="$1"
    if ! jq -e '
        def exact_keys($keys): (keys_unsorted | sort) == ($keys | sort);
        def no_control_chars:
            type == "string" and length > 0 and
            ((explode | map(select(. < 32 or . == 127)) | length) == 0);
        def artifact_ok:
            type == "object" and
            exact_keys(["platform", "arch", "kind", "archive", "size", "sha256"]) and
            (.platform == "linux" or .platform == "macos" or .platform == "windows") and
            (.arch == "x86_64" or .arch == "arm64") and
            (.kind == "tar.gz" or .kind == "zip" or .kind == "dmg" or
             .kind == "deb" or .kind == "rpm" or .kind == "nsis") and
            (.archive | type == "object" and
                ((keys_unsorted | sort) == ["path"] or
                 (keys_unsorted | sort) == ["path", "url"]) and
                (.path | no_control_chars) and
                ((.url == null) or (.url | no_control_chars))) and
            (.size | type == "number" and . >= 0 and floor == .) and
            (.sha256 | type == "string" and test("^[0-9a-f]{64}$"));
        type == "object" and
        ((keys_unsorted | sort) == ["artifacts", "schemaVersion", "version"] or
         (keys_unsorted | sort) == ["artifacts", "schemaVersion", "signature", "version"]) and
        .schemaVersion == 1 and
        (.version | type == "string" and length > 0) and
        (.artifacts | type == "array" and length > 0 and all(.[]; artifact_ok)) and
        ((.signature == null) or
         (.signature | type == "object" and
            exact_keys(["algorithm", "keyId", "value"]) and
            .algorithm == "ed25519" and
            (.keyId | type == "string" and
                test("^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")) and
            (.value | type == "string" and length > 0 and
                test("^[A-Za-z0-9+/]+={0,2}$"))))
    ' "$manifest" >/dev/null; then
        die "manifest does not satisfy the NaxUI update-manifest schema"
    fi
}

load_manifest_artifact() {
    local manifest="$1"
    local matches
    matches="$(jq --arg platform "$PLATFORM" --arg arch "$ARCH" \
        '[.artifacts[] | select(.platform == $platform and .arch == $arch)] | length' \
        "$manifest")"
    if [[ "$matches" == "0" ]]; then
        die "manifest has no artifact for ${PLATFORM}/${ARCH}"
    fi
    if [[ "$matches" != "1" ]]; then
        die "manifest has ambiguous artifacts for ${PLATFORM}/${ARCH} (${matches} matches)"
    fi

    MANIFEST_VERSION="$(jq -r '.version' "$manifest")"
    ARTIFACT_KIND="$(jq -r --arg platform "$PLATFORM" --arg arch "$ARCH" \
        '.artifacts[] | select(.platform == $platform and .arch == $arch) | .kind' \
        "$manifest")"
    ARTIFACT_PATH="$(jq -r --arg platform "$PLATFORM" --arg arch "$ARCH" \
        '.artifacts[] | select(.platform == $platform and .arch == $arch) | .archive.path' \
        "$manifest")"
    ARTIFACT_URL="$(jq -r --arg platform "$PLATFORM" --arg arch "$ARCH" \
        '.artifacts[] | select(.platform == $platform and .arch == $arch) | .archive.url // empty' \
        "$manifest")"
    ARTIFACT_SIZE="$(jq -r --arg platform "$PLATFORM" --arg arch "$ARCH" \
        '.artifacts[] | select(.platform == $platform and .arch == $arch) | .size' \
        "$manifest")"
    ARTIFACT_SHA="$(jq -r --arg platform "$PLATFORM" --arg arch "$ARCH" \
        '.artifacts[] | select(.platform == $platform and .arch == $arch) | .sha256' \
        "$manifest")"

    if [[ "$ARTIFACT_KIND" != "tar.gz" ]]; then
        die "runtime updater supports tar.gz artifacts only; manifest kind is ${ARTIFACT_KIND}"
    fi
}

reject_oversized_manifest_artifact() {
    local manifest="$1"
    local result
    result="$(jq -r \
        --arg platform "$PLATFORM" \
        --arg arch "$ARCH" \
        --arg max "$MAX_ARCHIVE_BYTES" \
        '[.artifacts[] |
          select(.platform == $platform and .arch == $arch) |
          (.size > ($max | tonumber))] | any' \
        "$manifest")" || die "could not evaluate manifest artifact size"
    case "$result" in
        true)
            die "manifest artifact size exceeds the limit of $MAX_ARCHIVE_BYTES bytes"
            ;;
        false)
            ;;
        *)
            die "could not evaluate manifest artifact size"
            ;;
    esac
}

verify_manifest_signature() {
    local manifest="$1"
    local algorithm key_id value key_path canonical signature_bin

    if ! jq -e '.signature | type == "object"' "$manifest" >/dev/null; then
        die "manifest signature is required but missing"
    fi

    algorithm="$(jq -r '.signature.algorithm' "$manifest")"
    key_id="$(jq -r '.signature.keyId' "$manifest")"
    value="$(jq -r '.signature.value' "$manifest")"
    if [[ "$algorithm" != "ed25519" ]]; then
        die "manifest signature algorithm must be ed25519"
    fi
    if [[ ! "$key_id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]]; then
        die "manifest signature keyId is unsafe: $key_id"
    fi
    [[ -d "$KEYRING" ]] || die "keyring directory not found: $KEYRING"

    key_path="$KEYRING/${key_id}.pem"
    if [[ -L "$key_path" ]]; then
        die "keyring entry must not be a symlink: $key_path"
    fi
    if [[ ! -f "$key_path" ]]; then
        die "public key not found for keyId ${key_id}: $key_path"
    fi
    if ! grep -Eq '^-----BEGIN PUBLIC KEY-----$' "$key_path" ||
        grep -Eq -- '-----BEGIN ([A-Z0-9]+ )?PRIVATE KEY-----' "$key_path"; then
        die "keyring entry is not an Ed25519 public key: $key_path"
    fi
    if ! "$OPENSSL_BIN" pkey -pubin -in "$key_path" -text -noout 2>/dev/null |
        grep -q 'ED25519'; then
        die "keyring entry is not an Ed25519 public key: $key_path"
    fi

    canonical="$WORK_TMP/manifest.canonical.json"
    signature_bin="$WORK_TMP/manifest.signature.bin"
    jq -cS 'del(.signature)' "$manifest" > "$canonical"
    if ! printf '%s' "$value" |
        "$OPENSSL_BIN" base64 -d -A > "$signature_bin" 2>/dev/null; then
        die "manifest signature is not valid base64"
    fi
    if [[ "$(file_size "$signature_bin")" != "64" ]]; then
        die "manifest Ed25519 signature must decode to exactly 64 bytes"
    fi
    if ! "$OPENSSL_BIN" pkeyutl -verify -pubin -inkey "$key_path" -rawin \
        -in "$canonical" -sigfile "$signature_bin" >/dev/null 2>&1; then
        die "Ed25519 signature verification failed"
    fi
    SIGNATURE_KEY_ID="$key_id"
}

resolve_current_version() {
    local state_file="$STATE_DIR/state.json"
    if [[ -n "$CURRENT_VERSION_ARG" ]]; then
        CURRENT_VERSION="$CURRENT_VERSION_ARG"
    elif [[ -f "$state_file" ]]; then
        CURRENT_VERSION="$(jq -r '.currentVersion // empty' "$state_file")"
    fi
    if [[ -z "$CURRENT_VERSION" || "$CURRENT_VERSION" == "null" ]]; then
        die "--current-version is required because no installed version is recorded under $STATE_DIR"
    fi
    validate_version "$CURRENT_VERSION" "current version"
}

validate_state_file() {
    local state_file="$STATE_DIR/state.json"
    [[ -f "$state_file" ]] || die "state is not initialized: $state_file"
    if ! jq -e '
        def backup_entry_ok:
            type == "object" and
            (.id | type == "string" and test("^[A-Za-z0-9._-]+$")) and
            (.version | type == "string" and length > 0) and
            (.createdAt | type == "string" and length > 0);
        type == "object" and
        .schemaVersion == 1 and
        (.target | type == "string" and length > 0) and
        (.currentVersion | type == "string" and length > 0) and
        (.backupQueue | type == "array" and all(.[]; backup_entry_ok))
    ' "$state_file" >/dev/null; then
        die "state file is invalid: $state_file"
    fi
}

write_state_json() {
    local content="$1"
    local state_file="$STATE_DIR/state.json"
    local temp_file="$STATE_DIR/.state.json.tmp.$$"
    printf '%s\n' "$content" > "$temp_file"
    chmod 600 "$temp_file"
    mv "$temp_file" "$state_file"
}

initialize_state_for_stage() {
    local state_file="$STATE_DIR/state.json"
    local existing_target=""
    if [[ -f "$state_file" ]]; then
        validate_state_file
        existing_target="$(jq -r '.target' "$state_file")"
        if [[ "$existing_target" != "$TARGET_ABS" ]]; then
            die "state already manages $existing_target; use a different --state-dir for $TARGET_ABS"
        fi
        local state_version
        state_version="$(jq -r '.currentVersion' "$state_file")"
        if [[ "$state_version" != "$CURRENT_VERSION" ]]; then
            die "state currentVersion ($state_version) does not match --current-version ($CURRENT_VERSION)"
        fi
    else
        local now
        now="$(timestamp_utc)"
        write_state_json "$(jq -n \
            --arg target "$TARGET_ABS" \
            --arg currentVersion "$CURRENT_VERSION" \
            --arg at "$now" \
            '{
                schemaVersion: 1,
                target: $target,
                currentVersion: $currentVersion,
                backupQueue: [],
                lastApply: null,
                lastRollback: null,
                createdAt: $at,
                updatedAt: $at
            }')"
    fi
}

choose_artifact_source() {
    local manifest="$1"
    if [[ -n "$ARTIFACT_ARG" ]]; then
        case "$ARTIFACT_ARG" in
            https://*|http://*)
                ARTIFACT_SOURCE="$ARTIFACT_ARG"
                ARTIFACT_SOURCE_KIND=url
                ;;
            file://*)
                ARTIFACT_SOURCE="$(python3 "$ARCHIVE_HELPER" file-url \
                    --url "$ARTIFACT_ARG")" ||
                    die "invalid artifact file URL: $ARTIFACT_ARG"
                ARTIFACT_SOURCE="$(absolute_existing_file "$ARTIFACT_SOURCE" "artifact")"
                ARTIFACT_SOURCE_KIND=local
                ;;
            *://*)
                die "unsupported artifact URL scheme: $ARTIFACT_ARG"
                ;;
            *)
                ARTIFACT_SOURCE="$(absolute_existing_file "$ARTIFACT_ARG" "artifact")"
                ARTIFACT_SOURCE_KIND=local
                ;;
        esac
        return 0
    fi
    if [[ -n "$ARTIFACT_URL" ]]; then
        if [[ "$ARTIFACT_URL" == file://* ]]; then
            ARTIFACT_SOURCE="$(python3 "$ARCHIVE_HELPER" file-url \
                --url "$ARTIFACT_URL")" ||
                die "invalid artifact file URL: $ARTIFACT_URL"
            ARTIFACT_SOURCE="$(absolute_existing_file "$ARTIFACT_SOURCE" "artifact")"
            ARTIFACT_SOURCE_KIND=local
        else
            ARTIFACT_SOURCE="$ARTIFACT_URL"
            ARTIFACT_SOURCE_KIND=url
        fi
        return 0
    fi
    if [[ "$MANIFEST_SOURCE" == "remote" ]]; then
        die "remote manifest must specify archive.url or an explicit --artifact"
    fi
    ARTIFACT_SOURCE="$MANIFEST_DIR/$(basename "$ARTIFACT_PATH")"
    ARTIFACT_SOURCE="$(absolute_existing_file "$ARTIFACT_SOURCE" "artifact")"
    ARTIFACT_SOURCE_KIND=local
}

copy_artifact_source() {
    local source="$1"
    local source_kind="$2"
    local destination="$3"
    local basename_expected="$4"
    if [[ "$source_kind" == "local" ]]; then
        if [[ "$(basename "$source")" != "$(basename "$basename_expected")" ]]; then
            die "local artifact basename does not match manifest archive.path"
        fi
        copy_local_file_limited "$source" "$destination" \
            "$MAX_ARCHIVE_BYTES" "artifact"
    else
        download_url "$source" "$destination" "$MAX_ARCHIVE_BYTES" "artifact"
    fi
}

replace_staged_candidate() {
    local candidate="$1"
    local next="$STATE_DIR/staging/next"
    remove_path "$next"
    mkdir -p "$STATE_DIR/staging"
    if ! mv "$candidate" "$next"; then
        die "could not install staged candidate at $next"
    fi
}

stage_command() {
    [[ -n "$MANIFEST_ARG" ]] || usage_error "stage requires --manifest"
    [[ -n "$TARGET_ARG" ]] || usage_error "stage requires --target"
    require_tools "jq openssl curl python3"
    detect_platform
    detect_arch
    ensure_state_dir
    canonicalize_target "$TARGET_ARG"
    resolve_current_version
    acquire_lock
    cleanup_abandoned_temps
    initialize_state_for_stage

    resolve_manifest "$MANIFEST_ARG"
    validate_manifest_schema "$MANIFEST_LOCAL"
    load_manifest_artifact "$MANIFEST_LOCAL"
    validate_version "$MANIFEST_VERSION" "manifest version"
    verify_manifest_signature "$MANIFEST_LOCAL"

    local comparison
    comparison="$(semver_compare "$MANIFEST_VERSION" "$CURRENT_VERSION")"
    if [[ "$comparison" == "0" ]]; then
        die "cannot stage: version $CURRENT_VERSION is already installed"
    fi
    if [[ "$comparison" == "-1" ]]; then
        die "downgrade rejected: manifest version $MANIFEST_VERSION is older than current $CURRENT_VERSION"
    fi
    reject_oversized_manifest_artifact "$MANIFEST_LOCAL"

    choose_artifact_source "$MANIFEST_LOCAL"

    STAGE_TMP="$STATE_DIR/staging/.tmp.$$.${RANDOM}"
    remove_path "$STAGE_TMP"
    mkdir -p "$STAGE_TMP"
    copy_artifact_source "$ARTIFACT_SOURCE" "$ARTIFACT_SOURCE_KIND" \
        "$STAGE_TMP/artifact.tar.gz" "$ARTIFACT_PATH"

    local actual_size actual_sha
    actual_size="$(file_size "$STAGE_TMP/artifact.tar.gz")"
    if [[ "$actual_size" != "$ARTIFACT_SIZE" ]]; then
        die "artifact size mismatch: manifest=$ARTIFACT_SIZE actual=$actual_size"
    fi
    actual_sha="$(sha256_file "$STAGE_TMP/artifact.tar.gz")"
    if [[ "$actual_sha" != "$ARTIFACT_SHA" ]]; then
        die "artifact SHA-256 mismatch: manifest=$ARTIFACT_SHA actual=$actual_sha"
    fi

    mkdir -p "$STAGE_TMP/extracted"
    if ! python3 "$ARCHIVE_HELPER" extract \
        --archive "$STAGE_TMP/artifact.tar.gz" \
        --dest "$STAGE_TMP/extracted" \
        --max-bytes "$MAX_EXTRACTED_BYTES" \
        --max-entries "$MAX_ENTRIES" > "$STAGE_TMP/extract.json"; then
        die "artifact archive failed safe extraction checks"
    fi

    local payload_top payload_top_type payload_entries payload_file_entries payload_bytes payload_digest
    payload_top="$(jq -r '.topLevel' "$STAGE_TMP/extract.json")"
    payload_top_type="$(jq -r '.topType' "$STAGE_TMP/extract.json")"
    payload_entries="$(jq -r '.entries' "$STAGE_TMP/extract.json")"
    payload_file_entries="$(jq -r '.fileEntries' "$STAGE_TMP/extract.json")"
    payload_bytes="$(jq -r '.bytes' "$STAGE_TMP/extract.json")"
    payload_digest="$(jq -r '.treeSha256' "$STAGE_TMP/extract.json")"

    if [[ "$payload_top_type" != "$TARGET_KIND" ]]; then
        die "archive top-level payload is ${payload_top_type}, but target is ${TARGET_KIND}"
    fi
    if [[ "$TARGET_KIND" == "directory" && "$payload_file_entries" -lt 1 ]]; then
        die "directory payload archive contains no regular files"
    fi

    if ! mv "$STAGE_TMP/extracted/$payload_top" "$STAGE_TMP/payload"; then
        die "could not normalize the staged payload root"
    fi
    remove_path "$STAGE_TMP/extracted"
    cp "$MANIFEST_LOCAL" "$STAGE_TMP/manifest.json"

    local staged_at
    staged_at="$(timestamp_utc)"
    if ! jq -n \
        --arg status staged \
        --arg version "$MANIFEST_VERSION" \
        --arg currentVersion "$CURRENT_VERSION" \
        --arg platform "$PLATFORM" \
        --arg arch "$ARCH" \
        --arg kind "$ARTIFACT_KIND" \
        --arg target "$TARGET_ABS" \
            --arg targetType "$TARGET_KIND" \
        --arg archivePath "$ARTIFACT_PATH" \
        --arg artifactUrl "$ARTIFACT_URL" \
        --arg manifestSource "$MANIFEST_ORIGINAL" \
        --arg keyId "$SIGNATURE_KEY_ID" \
        --arg stagedAt "$staged_at" \
        --arg payloadTopLevel "$payload_top" \
        --arg payloadType "$payload_top_type" \
        --arg payloadTreeSha256 "$payload_digest" \
        --arg sha256 "$ARTIFACT_SHA" \
        --argjson size "$ARTIFACT_SIZE" \
        --argjson payloadEntries "$payload_entries" \
        --argjson payloadFileEntries "$payload_file_entries" \
        --argjson payloadBytes "$payload_bytes" \
        '{
            schemaVersion: 1,
            status: $status,
            version: $version,
            currentVersion: $currentVersion,
            platform: $platform,
            arch: $arch,
            kind: $kind,
            target: $target,
            targetType: $targetType,
            archivePath: $archivePath,
            artifactUrl: $artifactUrl,
            manifestSource: $manifestSource,
            keyId: $keyId,
            stagedAt: $stagedAt,
            size: $size,
            sha256: $sha256,
            manifestFile: "manifest.json",
            artifactFile: "artifact.tar.gz",
            payloadPath: "payload",
            payloadTopLevel: $payloadTopLevel,
            payloadType: $payloadType,
            payloadEntries: $payloadEntries,
            payloadFileEntries: $payloadFileEntries,
            payloadBytes: $payloadBytes,
            payloadTreeSha256: $payloadTreeSha256
        }' > "$STAGE_TMP/metadata.json"; then
        die "could not write staged metadata"
    fi
    chmod 600 "$STAGE_TMP/metadata.json" "$STAGE_TMP/manifest.json"

    replace_staged_candidate "$STAGE_TMP"
    STAGE_TMP=""

    printf 'status=staged\n'
    printf 'version=%s\n' "$MANIFEST_VERSION"
    printf 'currentVersion=%s\n' "$CURRENT_VERSION"
    printf 'target=%s\n' "$TARGET_ABS"
    printf 'targetType=%s\n' "$TARGET_KIND"
    printf 'kind=%s\n' "$ARTIFACT_KIND"
    printf 'size=%s\n' "$ARTIFACT_SIZE"
    printf 'sha256=%s\n' "$ARTIFACT_SHA"
    printf 'keyId=%s\n' "$SIGNATURE_KEY_ID"
    printf 'stagedDir=%s\n' "$STATE_DIR/staging/next"
}

create_backup() {
    local target="$1"
    local version="$2"
    local kind="$3"
    local now id backup_dir payload_dir digest entries bytes file_entries
    now="$(timestamp_utc)"
    id="${now//[-:TZ]/}-$$-${RANDOM}"
    backup_dir="$STATE_DIR/backups/$id"
    payload_dir="$backup_dir/payload"
    remove_path "$backup_dir"
    mkdir -p "$backup_dir"

    if [[ "$kind" == "directory" ]]; then
        mkdir -p "$payload_dir"
        if ! cp -Rp "$target"/. "$payload_dir"/; then
            remove_path "$backup_dir"
            die "could not create backup of target directory"
        fi
    else
        if ! cp -p "$target" "$payload_dir"; then
            remove_path "$backup_dir"
            die "could not create backup of target file"
        fi
    fi

    digest="$(python3 "$ARCHIVE_HELPER" tree-digest --path "$payload_dir")" ||
        die "could not digest backup payload"
    entries="$(find "$payload_dir" -mindepth 1 | wc -l | tr -d '[:space:]')"
    bytes="$(du -sk "$payload_dir" | awk '{print $1}')"
    file_entries="$(find "$payload_dir" -type f | wc -l | tr -d '[:space:]')"

    if ! jq -n \
        --arg id "$id" \
        --arg version "$version" \
        --arg target "$target" \
        --arg targetType "$kind" \
        --arg createdAt "$now" \
        --arg payloadTreeSha256 "$digest" \
        --argjson entries "$entries" \
        --argjson fileEntries "$file_entries" \
        --argjson bytesKiB "$bytes" \
        '{
            schemaVersion: 1,
            id: $id,
            version: $version,
            target: $target,
            targetType: $targetType,
            createdAt: $createdAt,
            payloadPath: "payload",
            payloadTreeSha256: $payloadTreeSha256,
            entries: $entries,
            fileEntries: $fileEntries,
            bytesKiB: $bytesKiB
        }' > "$backup_dir/metadata.json"; then
        remove_path "$backup_dir"
        die "could not write backup metadata"
    fi
    chmod 600 "$backup_dir/metadata.json"
    BACKUP_ID="$id"
    BACKUP_DIR="$backup_dir"
}

copy_payload_to_sibling() {
    local payload="$1"
    local kind="$2"
    local destination="$3"
    remove_path "$destination"
    if [[ "$kind" == "directory" ]]; then
        mkdir -p "$destination"
        if ! cp -Rp "$payload"/. "$destination"/; then
            return 1
        fi
    else
        if ! cp -p "$payload" "$destination"; then
            return 1
        fi
    fi
    return 0
}

swap_with_atomic_exchange() {
    local new_path="$1"
    local target="$2"
    local output rc
    output="$WORK_TMP/exchange.out"
    if python3 "$ARCHIVE_HELPER" exchange --new "$new_path" --target "$target" \
        > "$output" 2>&1; then
        HELD_TMP="$new_path"
        NEW_TMP=""
        return 0
    fi
    rc=$?
    if [[ "$rc" == "3" ]]; then
        return 3
    fi
    error "atomic exchange failed:"
    cat "$output" >&2 || true
    return 1
}

swap_paths_with_fallback() {
    local new_path="$1"
    local target="$2"
    local old_path parent name
    parent="$(dirname "$target")"
    name="$(basename "$target")"
    old_path="$parent/.${name}.naxui-old.$$.${RANDOM}"
    remove_path "$old_path"
    if ! mv "$target" "$old_path"; then
        return 1
    fi
    if ! mv "$new_path" "$target"; then
        if ! mv "$old_path" "$target"; then
            error "critical: new payload could not be installed and old target could not be restored"
            error "old target is preserved at $old_path"
            exit 1
        fi
        return 1
    fi
    HELD_TMP="$old_path"
    NEW_TMP=""
    return 0
}

swap_new_into_target() {
    local new_path="$1"
    local target="$2"
    local rc
    if swap_with_atomic_exchange "$new_path" "$target"; then
        return 0
    else
        rc=$?
    fi
    if [[ "$rc" == "3" ]]; then
        swap_paths_with_fallback "$new_path" "$target"
        return $?
    fi
    return "$rc"
}

restore_held_target() {
    local target="$1"
    [[ -n "$HELD_TMP" && -e "$HELD_TMP" ]] || return 1
    local held="$HELD_TMP"
    if ! swap_new_into_target "$held" "$target"; then
        return 1
    fi
    remove_path "$HELD_TMP"
    HELD_TMP=""
    return 0
}

validate_staged_metadata() {
    local metadata="$1"
    if ! jq -e '
        type == "object" and
        .schemaVersion == 1 and
        .status == "staged" and
        (.version | type == "string" and length > 0) and
        (.currentVersion | type == "string" and length > 0) and
        (.platform | type == "string" and length > 0) and
        (.arch | type == "string" and length > 0) and
        (.kind == "tar.gz") and
        (.target | type == "string" and length > 0) and
        (.targetType == "directory" or .targetType == "file") and
        (.size | type == "number" and . >= 0 and floor == .) and
        (.sha256 | type == "string" and test("^[0-9a-f]{64}$")) and
        (.keyId | type == "string" and length > 0) and
        (.payloadType == "directory" or .payloadType == "file") and
        (.payloadTreeSha256 | type == "string" and test("^[0-9a-f]{64}$"))
    ' "$metadata" >/dev/null; then
        die "staged metadata is invalid: $metadata"
    fi
}

apply_command() {
    ensure_state_dir
    require_tools "jq openssl python3"
    detect_platform
    detect_arch
    validate_state_file
    acquire_lock
    cleanup_abandoned_temps

    local staged_dir="$STATE_DIR/staging/next"
    local metadata="$staged_dir/metadata.json"
    local manifest="$staged_dir/manifest.json"
    local artifact="$staged_dir/artifact.tar.gz"
    local payload="$staged_dir/payload"
    [[ -f "$metadata" ]] || die "no staged update found at $staged_dir"
    [[ -f "$manifest" ]] || die "staged manifest is missing"
    [[ -f "$artifact" ]] || die "staged artifact is missing"
    [[ -e "$payload" ]] || die "staged payload is missing"
    validate_staged_metadata "$metadata"

    local metadata_target metadata_target_type metadata_version metadata_current
    local metadata_size metadata_sha metadata_key metadata_payload_type metadata_tree
    metadata_target="$(jq -r '.target' "$metadata")"
    metadata_target_type="$(jq -r '.targetType' "$metadata")"
    metadata_version="$(jq -r '.version' "$metadata")"
    metadata_current="$(jq -r '.currentVersion' "$metadata")"
    metadata_size="$(jq -r '.size' "$metadata")"
    metadata_sha="$(jq -r '.sha256' "$metadata")"
    metadata_key="$(jq -r '.keyId' "$metadata")"
    metadata_payload_type="$(jq -r '.payloadType' "$metadata")"
    metadata_tree="$(jq -r '.payloadTreeSha256' "$metadata")"

    local selected_target="${TARGET_ARG:-$metadata_target}"
    canonicalize_target "$selected_target"
    [[ "$TARGET_ABS" == "$metadata_target" ]] ||
        die "apply target $TARGET_ABS does not match staged target $metadata_target"
    [[ "$TARGET_KIND" == "$metadata_target_type" ]] ||
        die "apply target type changed since staging"
    [[ "$metadata_payload_type" == "$TARGET_KIND" ]] ||
        die "staged payload type does not match target"

    resolve_current_version
    [[ "$CURRENT_VERSION" == "$metadata_current" ]] ||
        die "current version $CURRENT_VERSION does not match staged currentVersion $metadata_current"
    local state_current
    state_current="$(jq -r '.currentVersion' "$STATE_DIR/state.json")"
    [[ "$CURRENT_VERSION" == "$state_current" ]] ||
        die "current version $CURRENT_VERSION does not match state currentVersion $state_current"
    local comparison
    comparison="$(semver_compare "$metadata_version" "$CURRENT_VERSION")"
    if [[ "$comparison" == "0" || "$comparison" == "-1" ]]; then
        die "staged version $metadata_version is not newer than current $CURRENT_VERSION"
    fi

    validate_manifest_schema "$manifest"
    load_manifest_artifact "$manifest"
    validate_version "$MANIFEST_VERSION" "manifest version"
    verify_manifest_signature "$manifest"
    [[ "$SIGNATURE_KEY_ID" == "$metadata_key" ]] ||
        die "staged keyId $metadata_key does not match signed manifest keyId $SIGNATURE_KEY_ID"
    [[ "$MANIFEST_VERSION" == "$metadata_version" ]] ||
        die "staged version does not match signed manifest"
    [[ "$PLATFORM" == "$(jq -r '.platform' "$metadata")" ]] ||
        die "staged platform does not match current host"
    [[ "$ARCH" == "$(jq -r '.arch' "$metadata")" ]] ||
        die "staged architecture does not match current host"
    [[ "$ARTIFACT_SIZE" == "$metadata_size" ]] ||
        die "staged size does not match signed manifest"
    [[ "$ARTIFACT_SHA" == "$metadata_sha" ]] ||
        die "staged SHA-256 does not match signed manifest"

    local actual_size actual_sha
    actual_size="$(file_size "$artifact")"
    [[ "$actual_size" == "$ARTIFACT_SIZE" ]] ||
        die "staged artifact size mismatch: signed manifest=$ARTIFACT_SIZE actual=$actual_size"
    actual_sha="$(sha256_file "$artifact")"
    [[ "$actual_sha" == "$ARTIFACT_SHA" ]] ||
        die "staged artifact SHA-256 mismatch: signed manifest=$ARTIFACT_SHA actual=$actual_sha"
    if ! python3 "$ARCHIVE_HELPER" verify-tree \
        --path "$payload" --digest "$metadata_tree" >/dev/null; then
        die "staged payload failed integrity verification"
    fi

    create_backup "$TARGET_ABS" "$CURRENT_VERSION" "$TARGET_KIND"
    local backup_id="$BACKUP_ID"
    local backup_dir="$BACKUP_DIR"

    local target_parent target_name
    target_parent="$(dirname "$TARGET_ABS")"
    target_name="$(basename "$TARGET_ABS")"
    NEW_TMP="$target_parent/.${target_name}.naxui-new.$$.${RANDOM}"
    if ! copy_payload_to_sibling "$payload" "$TARGET_KIND" "$NEW_TMP"; then
        remove_path "$NEW_TMP"
        NEW_TMP=""
        remove_path "$backup_dir"
        die "could not copy staged payload to the target filesystem"
    fi
    if ! python3 "$ARCHIVE_HELPER" verify-tree \
        --path "$NEW_TMP" --digest "$metadata_tree" >/dev/null; then
        remove_path "$NEW_TMP"
        NEW_TMP=""
        remove_path "$backup_dir"
        die "copied target payload failed integrity verification"
    fi

    if ! swap_new_into_target "$NEW_TMP" "$TARGET_ABS"; then
        remove_path "$NEW_TMP"
        NEW_TMP=""
        remove_path "$backup_dir"
        die "could not atomically install the staged update"
    fi

    local now
    now="$(timestamp_utc)"
    local new_state
    if ! new_state="$(jq \
        --arg target "$TARGET_ABS" \
        --arg from "$CURRENT_VERSION" \
        --arg to "$metadata_version" \
        --arg backupId "$backup_id" \
        --arg at "$now" \
        '.schemaVersion = 1 |
         .target = $target |
         .currentVersion = $to |
         .backupQueue = ((.backupQueue // []) + [{
             id: $backupId,
             version: $from,
             createdAt: $at
         }]) |
         .lastApply = {
             fromVersion: $from,
             toVersion: $to,
             backupId: $backupId,
             at: $at
         } |
         .updatedAt = $at' \
        "$STATE_DIR/state.json")"; then
        if restore_held_target "$TARGET_ABS"; then
            remove_path "$backup_dir"
            die "could not update state; the previous target was restored"
        fi
        die "could not update state and the previous target could not be restored; backup is $backup_dir"
    fi
    if ! write_state_json "$new_state"; then
        if restore_held_target "$TARGET_ABS"; then
            remove_path "$backup_dir"
            die "could not write state; the previous target was restored"
        fi
        die "could not write state and the previous target could not be restored; backup is $backup_dir"
    fi

    remove_path "$HELD_TMP"
    HELD_TMP=""
    remove_path "$STATE_DIR/staging/next"

    printf 'status=applied\n'
    printf 'version=%s\n' "$metadata_version"
    printf 'previousVersion=%s\n' "$CURRENT_VERSION"
    printf 'target=%s\n' "$TARGET_ABS"
    printf 'targetType=%s\n' "$TARGET_KIND"
    printf 'backupId=%s\n' "$backup_id"
    printf 'backupDir=%s\n' "$backup_dir"
}

rollback_command() {
    ensure_state_dir
    require_tools "jq python3"
    validate_state_file
    acquire_lock
    cleanup_abandoned_temps

    local state_file="$STATE_DIR/state.json"
    local state_target last_id
    state_target="$(jq -r '.target' "$state_file")"
    local selected_target="${TARGET_ARG:-$state_target}"
    canonicalize_target "$selected_target"
    [[ "$TARGET_ABS" == "$state_target" ]] ||
        die "rollback target $TARGET_ABS does not match state target $state_target"

    last_id="$(jq -r '.backupQueue[-1].id // empty' "$state_file")"
    [[ -n "$last_id" ]] || die "no backup is available for rollback"
    [[ "$last_id" =~ ^[A-Za-z0-9._-]+$ ]] ||
        die "state contains an unsafe backup id: $last_id"
    local backup_entry_version
    backup_entry_version="$(jq -r '.backupQueue[-1].version // "unknown"' "$state_file")"
    local backup_dir="$STATE_DIR/backups/$last_id"
    local backup_metadata="$backup_dir/metadata.json"
    local backup_payload="$backup_dir/payload"
    [[ -f "$backup_metadata" ]] || die "backup metadata is missing: $backup_metadata"
    [[ -e "$backup_payload" ]] || die "backup payload is missing: $backup_payload"

    if ! jq -e --arg id "$last_id" --arg target "$TARGET_ABS" '
        .schemaVersion == 1 and
        .id == $id and
        .target == $target and
        (.targetType == "directory" or .targetType == "file") and
        (.payloadTreeSha256 | type == "string" and test("^[0-9a-f]{64}$"))
    ' "$backup_metadata" >/dev/null; then
        die "backup metadata is invalid: $backup_metadata"
    fi
    local backup_type backup_digest backup_version
    backup_type="$(jq -r '.targetType' "$backup_metadata")"
    backup_digest="$(jq -r '.payloadTreeSha256' "$backup_metadata")"
    backup_version="$(jq -r '.version' "$backup_metadata")"
    [[ "$backup_type" == "$TARGET_KIND" ]] || die "backup target type does not match"
    [[ "$backup_version" == "$backup_entry_version" ]] ||
        die "backup metadata version does not match state backup queue"
    if ! python3 "$ARCHIVE_HELPER" verify-tree \
        --path "$backup_payload" --digest "$backup_digest" >/dev/null; then
        die "backup payload failed integrity verification"
    fi

    local target_parent target_name current_version
    target_parent="$(dirname "$TARGET_ABS")"
    target_name="$(basename "$TARGET_ABS")"
    NEW_TMP="$target_parent/.${target_name}.naxui-rollback.$$.${RANDOM}"
    if ! copy_payload_to_sibling "$backup_payload" "$TARGET_KIND" "$NEW_TMP"; then
        remove_path "$NEW_TMP"
        NEW_TMP=""
        die "could not copy rollback payload to the target filesystem"
    fi
    if ! python3 "$ARCHIVE_HELPER" verify-tree \
        --path "$NEW_TMP" --digest "$backup_digest" >/dev/null; then
        remove_path "$NEW_TMP"
        NEW_TMP=""
        die "copied rollback payload failed integrity verification"
    fi

    current_version="$(jq -r '.currentVersion' "$state_file")"
    if ! swap_new_into_target "$NEW_TMP" "$TARGET_ABS"; then
        remove_path "$NEW_TMP"
        NEW_TMP=""
        die "could not atomically restore the backup"
    fi

    local now new_state
    now="$(timestamp_utc)"
    if ! new_state="$(jq \
        --arg target "$TARGET_ABS" \
        --arg to "$backup_version" \
        --arg from "$current_version" \
        --arg backupId "$last_id" \
        --arg at "$now" \
        '.schemaVersion = 1 |
         .target = $target |
         .currentVersion = $to |
         .backupQueue = (.backupQueue[0:-1] // []) |
         .lastRollback = {
             fromVersion: $from,
             toVersion: $to,
             backupId: $backupId,
             at: $at
         } |
         .updatedAt = $at' \
        "$state_file")"; then
        if restore_held_target "$TARGET_ABS"; then
            die "could not update state; the previous target was restored"
        fi
        die "could not update state and the previous target could not be restored"
    fi
    if ! write_state_json "$new_state"; then
        if restore_held_target "$TARGET_ABS"; then
            die "could not write state; the previous target was restored"
        fi
        die "could not write state and the previous target could not be restored"
    fi

    remove_path "$HELD_TMP"
    HELD_TMP=""
    remove_path "$backup_dir"

    printf 'status=rolled-back\n'
    printf 'version=%s\n' "$backup_version"
    printf 'previousVersion=%s\n' "$current_version"
    printf 'target=%s\n' "$TARGET_ABS"
    printf 'targetType=%s\n' "$TARGET_KIND"
    printf 'backupId=%s\n' "$last_id"
}

check_command() {
    [[ -n "$MANIFEST_ARG" ]] || usage_error "check requires --manifest"
    require_tools "jq openssl curl python3"
    detect_platform
    detect_arch
    ensure_state_dir
    resolve_current_version
    resolve_manifest "$MANIFEST_ARG"
    validate_manifest_schema "$MANIFEST_LOCAL"
    load_manifest_artifact "$MANIFEST_LOCAL"
    validate_version "$MANIFEST_VERSION" "manifest version"
    verify_manifest_signature "$MANIFEST_LOCAL"
    reject_oversized_manifest_artifact "$MANIFEST_LOCAL"

    local comparison state
    comparison="$(semver_compare "$MANIFEST_VERSION" "$CURRENT_VERSION")"
    case "$comparison" in
        0)
            state=up-to-date
            ;;
        1)
            state=update-available
            ;;
        -1)
            state=downgrade-rejected
            ;;
        *)
            die "internal semver comparison failure"
            ;;
    esac

    printf 'status=%s\n' "$state"
    printf 'currentVersion=%s\n' "$CURRENT_VERSION"
    printf 'availableVersion=%s\n' "$MANIFEST_VERSION"
    printf 'platform=%s\n' "$PLATFORM"
    printf 'arch=%s\n' "$ARCH"
    printf 'kind=%s\n' "$ARTIFACT_KIND"
    printf 'size=%s\n' "$ARTIFACT_SIZE"
    printf 'sha256=%s\n' "$ARTIFACT_SHA"
    printf 'keyId=%s\n' "$SIGNATURE_KEY_ID"
    if [[ "$state" == "downgrade-rejected" ]]; then
        exit 1
    fi
}

status_command() {
    require_tools "jq"
    local state_path
    state_path="$(absolute_state_path)"
    local state_file="$state_path/state.json"
    local staged_metadata="$state_path/staging/next/metadata.json"

    if [[ ! -f "$state_file" ]]; then
        printf 'status=not-initialized\n'
        printf 'stateDir=%s\n' "$state_path"
        if [[ -f "$staged_metadata" ]]; then
            printf 'stagedVersion=%s\n' "$(jq -r '.version' "$staged_metadata")"
            printf 'stagedPath=%s\n' "$state_path/staging/next/payload"
        fi
        return 0
    fi

    validate_state_file
    local current_version target last_id last_version last_path
    current_version="$(jq -r '.currentVersion' "$state_file")"
    target="$(jq -r '.target' "$state_file")"
    last_id="$(jq -r '.backupQueue[-1].id // empty' "$state_file")"
    last_version="unknown"
    last_path="none"
    if [[ -n "$last_id" ]]; then
        last_version="$(jq -r '.backupQueue[-1].version // "unknown"' "$state_file")"
        last_path="$state_path/backups/$last_id/payload"
    fi

    if [[ -f "$staged_metadata" ]]; then
        printf 'status=staged\n'
    else
        printf 'status=ready\n'
    fi
    printf 'stateDir=%s\n' "$state_path"
    printf 'target=%s\n' "$target"
    printf 'currentVersion=%s\n' "$current_version"
    if [[ -f "$staged_metadata" ]]; then
        printf 'stagedVersion=%s\n' "$(jq -r '.version' "$staged_metadata")"
        printf 'stagedPath=%s\n' "$state_path/staging/next/payload"
    fi
    printf 'lastBackupId=%s\n' "${last_id:-none}"
    printf 'lastBackupVersion=%s\n' "$last_version"
    printf 'lastBackupPath=%s\n' "$last_path"
    local last_apply last_rollback
    last_apply="$(jq -r '.lastApply.toVersion // empty' "$state_file")"
    last_rollback="$(jq -r '.lastRollback.toVersion // empty' "$state_file")"
    printf 'lastApplyVersion=%s\n' "${last_apply:-none}"
    printf 'lastRollbackVersion=%s\n' "${last_rollback:-none}"
}

parse_arguments() {
    [[ $# -gt 0 ]] || usage_error "a command is required"
    case "$1" in
        check|stage|apply|rollback|status)
            COMMAND="$1"
            shift
            ;;
        -h|--help|help)
            usage
            exit 0
            ;;
        *)
            usage_error "unknown command: $1"
            ;;
    esac

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --state-dir)
                [[ $# -ge 2 ]] || usage_error "--state-dir requires a value"
                STATE_DIR="$2"
                shift 2
                ;;
            --keyring)
                [[ $# -ge 2 ]] || usage_error "--keyring requires a value"
                KEYRING="$2"
                KEYRING_EXPLICIT=1
                shift 2
                ;;
            --target)
                [[ $# -ge 2 ]] || usage_error "--target requires a value"
                TARGET_ARG="$2"
                shift 2
                ;;
            --platform)
                [[ $# -ge 2 ]] || usage_error "--platform requires a value"
                PLATFORM="$2"
                shift 2
                ;;
            --arch)
                [[ $# -ge 2 ]] || usage_error "--arch requires a value"
                ARCH="$2"
                shift 2
                ;;
            --current-version)
                [[ $# -ge 2 ]] || usage_error "--current-version requires a value"
                CURRENT_VERSION_ARG="$2"
                shift 2
                ;;
            --manifest)
                [[ $# -ge 2 ]] || usage_error "--manifest requires a value"
                MANIFEST_ARG="$2"
                shift 2
                ;;
            --artifact)
                [[ $# -ge 2 ]] || usage_error "--artifact requires a value"
                ARTIFACT_ARG="$2"
                shift 2
                ;;
            --timeout)
                [[ $# -ge 2 ]] || usage_error "--timeout requires a value"
                TIMEOUT="$2"
                require_positive_integer "$TIMEOUT" "--timeout"
                shift 2
                ;;
            --max-manifest-bytes)
                [[ $# -ge 2 ]] || usage_error "--max-manifest-bytes requires a value"
                MAX_MANIFEST_BYTES="$2"
                require_positive_integer "$MAX_MANIFEST_BYTES" "--max-manifest-bytes"
                shift 2
                ;;
            --max-archive-bytes)
                [[ $# -ge 2 ]] || usage_error "--max-archive-bytes requires a value"
                MAX_ARCHIVE_BYTES="$2"
                require_positive_integer "$MAX_ARCHIVE_BYTES" "--max-archive-bytes"
                shift 2
                ;;
            --max-extracted-bytes)
                [[ $# -ge 2 ]] || usage_error "--max-extracted-bytes requires a value"
                MAX_EXTRACTED_BYTES="$2"
                require_positive_integer "$MAX_EXTRACTED_BYTES" "--max-extracted-bytes"
                shift 2
                ;;
            --max-entries)
                [[ $# -ge 2 ]] || usage_error "--max-entries requires a value"
                MAX_ENTRIES="$2"
                require_positive_integer "$MAX_ENTRIES" "--max-entries"
                shift 2
                ;;
            --allow-insecure-http)
                ALLOW_INSECURE_HTTP=1
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            --)
                shift
                [[ $# -eq 0 ]] || usage_error "unexpected positional arguments"
                break
                ;;
            *)
                usage_error "unknown option: $1"
                ;;
        esac
    done

    case "$PLATFORM" in
        ""|macos|linux) ;;
        *)
            usage_error "--platform must be macos or linux"
            ;;
    esac
    case "$ARCH" in
        ""|arm64|x86_64) ;;
        *)
            usage_error "--arch must be arm64 or x86_64"
            ;;
    esac
}

main() {
    parse_arguments "$@"
    STATE_DIR="${STATE_DIR:-$(default_state_dir)}"
    if [[ "$KEYRING_EXPLICIT" != 1 ]]; then
        KEYRING="$STATE_DIR/keyring"
    fi
    WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/naxui-update.XXXXXX")"

    case "$COMMAND" in
        check)
            check_command
            ;;
        stage)
            stage_command
            ;;
        apply)
            apply_command
            ;;
        rollback)
            rollback_command
            ;;
        status)
            status_command
            ;;
        *)
            usage_error "unknown command: $COMMAND"
            ;;
    esac
}

main "$@"
