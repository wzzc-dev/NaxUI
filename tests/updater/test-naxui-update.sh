#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
UPDATER="$ROOT/scripts/naxui-update.sh"
MAKE_MANIFEST="$ROOT/scripts/make-update-manifest.sh"
ARCHIVE_HELPER="$ROOT/scripts/naxui_update_archive.py"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-updater-test.XXXXXX")"
EVIDENCE_DIR="${NAXUI_UPDATER_EVIDENCE_DIR:-$ROOT/test-results/updater}"
LOG="$EVIDENCE_DIR/naxui-update-posix-$(uname -s)-$(uname -m).log"
HTTP_PID=""
HTTP_PORT=""
POSITIVE_COMMANDS=0
ASSERTIONS=0
NEGATIVE_CHECKS=0
CMD_OUTPUT=""

cleanup() {
    if [[ -n "$HTTP_PID" ]]; then
        kill "$HTTP_PID" >/dev/null 2>&1 || true
        wait "$HTTP_PID" 2>/dev/null || true
    fi
    find "$TMP_DIR" -depth -delete 2>/dev/null || true
}
trap cleanup EXIT

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

say() {
    printf '%s\n' "$*" | tee -a "$LOG"
}

log_command() {
    {
        printf '$'
        printf ' %q' "$@"
        printf '\n'
    } >> "$LOG"
}

run_fixture() {
    local output="$TMP_DIR/fixture.out"
    local rc
    log_command "$@"
    set +e
    "$@" > "$output" 2>&1
    rc=$?
    set -e
    cat "$output" >> "$LOG"
    printf 'exit=%s\n' "$rc" >> "$LOG"
    if (( rc != 0 )); then
        cat "$output" >&2
        fail "fixture command failed with exit $rc"
    fi
}

run_ok() {
    local output="$TMP_DIR/command.out"
    local rc
    log_command "$@"
    set +e
    "$@" > "$output" 2>&1
    rc=$?
    set -e
    cat "$output" >> "$LOG"
    printf 'exit=%s\n' "$rc" >> "$LOG"
    CMD_OUTPUT="$(cat "$output")"
    if (( rc != 0 )); then
        printf '%s\n' "$CMD_OUTPUT" >&2
        fail "expected exit 0, got $rc"
    fi
    POSITIVE_COMMANDS=$((POSITIVE_COMMANDS + 1))
}

run_fail() {
    local expected="$1"
    shift
    local output="$TMP_DIR/command.out"
    local rc
    log_command "$@"
    set +e
    "$@" > "$output" 2>&1
    rc=$?
    set -e
    cat "$output" >> "$LOG"
    printf 'exit=%s\n' "$rc" >> "$LOG"
    CMD_OUTPUT="$(cat "$output")"
    if (( rc == 0 )); then
        printf '%s\n' "$CMD_OUTPUT" >&2
        fail "command unexpectedly succeeded"
    fi
    if ! grep -Fq -- "$expected" "$output"; then
        printf '%s\n' "$CMD_OUTPUT" >&2
        fail "expected failure text not found: $expected"
    fi
    NEGATIVE_CHECKS=$((NEGATIVE_CHECKS + 1))
}

assert_contains() {
    local value="$1"
    local expected="$2"
    if ! printf '%s\n' "$value" | grep -Fq -- "$expected"; then
        fail "expected output to contain: $expected"
    fi
    ASSERTIONS=$((ASSERTIONS + 1))
}

assert_file_contains() {
    local path="$1"
    local expected="$2"
    grep -Fq -- "$expected" "$path" ||
        fail "expected $path to contain: $expected"
    ASSERTIONS=$((ASSERTIONS + 1))
}

assert_equal() {
    local actual="$1"
    local expected="$2"
    local label="$3"
    [[ "$actual" == "$expected" ]] ||
        fail "$label: expected '$expected', got '$actual'"
    ASSERTIONS=$((ASSERTIONS + 1))
}

assert_exists() {
    local path="$1"
    [[ -e "$path" ]] || fail "expected path to exist: $path"
    ASSERTIONS=$((ASSERTIONS + 1))
}

assert_absent() {
    local path="$1"
    [[ ! -e "$path" ]] || fail "expected path to be absent: $path"
    ASSERTIONS=$((ASSERTIONS + 1))
}

assert_executable() {
    local path="$1"
    [[ -x "$path" ]] || fail "expected executable file: $path"
    ASSERTIONS=$((ASSERTIONS + 1))
}

assert_symlink() {
    local path="$1"
    [[ -L "$path" ]] || fail "expected symlink: $path"
    ASSERTIONS=$((ASSERTIONS + 1))
}

require_tools() {
    local tool
    for tool in jq openssl python3 curl tar; do
        command -v "$tool" >/dev/null 2>&1 || fail "$tool is required"
    done
    if ! openssl pkeyutl -help 2>&1 | grep -q -- '-rawin'; then
        if command -v brew >/dev/null 2>&1; then
            local candidate
            candidate="$(brew --prefix openssl@3 2>/dev/null || true)"
            if [[ -n "$candidate" && -x "$candidate/bin/openssl" ]]; then
                export PATH="$candidate/bin:$PATH"
            fi
        fi
        if ! openssl pkeyutl -help 2>&1 | grep -q -- '-rawin'; then
            fail "OpenSSL 3+ with Ed25519 pkeyutl -rawin is required"
        fi
    fi
    local openssl_path
    openssl_path="$(command -v openssl)"
    export NAXUI_OPENSSL="$openssl_path"
}

generate_key() {
    local id="$1"
    local private="$TMP_DIR/private-${id}.pem"
    mkdir -p "$KEYRING"
    openssl genpkey -algorithm ED25519 -out "$private" >/dev/null 2>&1
    openssl pkey -in "$private" -pubout -out "$KEYRING/${id}.pem" >/dev/null 2>&1
    printf '%s\n' "$private"
}

make_app_archive() {
    local version="$1"
    local output="$2"
    local fixture="$TMP_DIR/fixtures/app-${version}"
    mkdir -p "$fixture/NaxUI.app/Contents/MacOS"
    printf 'version=%s\n' "$version" > "$fixture/NaxUI.app/Contents/Info.plist"
    printf '#!/bin/sh\nprintf "runtime %s\\n"\n' "$version" \
        > "$fixture/NaxUI.app/Contents/MacOS/naxui-native"
    chmod 755 "$fixture/NaxUI.app/Contents/MacOS/naxui-native"
    mkdir -p "$(dirname "$output")"
    (
        cd "$fixture"
        COPYFILE_DISABLE=1 tar -czf "$output" NaxUI.app
    )
}

make_file_archive() {
    local version="$1"
    local output="$2"
    local fixture="$TMP_DIR/fixtures/file-${version}"
    mkdir -p "$fixture"
    printf '#!/bin/sh\nprintf "runtime %s\\n"\n' "$version" \
        > "$fixture/naxui native"
    chmod 755 "$fixture/naxui native"
    mkdir -p "$(dirname "$output")"
    (
        cd "$fixture"
        COPYFILE_DISABLE=1 tar -czf "$output" "naxui native"
    )
}

make_signed_manifest() {
    local archive="$1"
    local version="$2"
    local output="$3"
    shift 3
    run_fixture "$MAKE_MANIFEST" \
        --file "$archive" \
        --platform "$PLATFORM" \
        --arch "$ARCH" \
        --kind tar.gz \
        --version "$version" \
        --path "$(basename "$archive")" \
        --key "$PRIVATE_A" \
        --key-id release-a \
        --out "$output" \
        "$@"
}

make_unsigned_manifest() {
    local archive="$1"
    local version="$2"
    local output="$3"
    run_fixture "$MAKE_MANIFEST" \
        --file "$archive" \
        --platform "$PLATFORM" \
        --arch "$ARCH" \
        --kind tar.gz \
        --version "$version" \
        --path "$(basename "$archive")" \
        --out "$output"
}

create_target_app() {
    local target="$1"
    mkdir -p "$target/Contents/MacOS"
    printf 'version=0.2.6\n' > "$target/Contents/Info.plist"
    printf '#!/bin/sh\nprintf "runtime 0.2.6\\n"\n' \
        > "$target/Contents/MacOS/naxui-native"
    chmod 755 "$target/Contents/MacOS/naxui-native"
}

create_target_file() {
    local target="$1"
    mkdir -p "$(dirname "$target")"
    printf '#!/bin/sh\nprintf "runtime 0.2.6\\n"\n' > "$target"
    chmod 755 "$target"
}

start_http_server() {
    local directory="$1"
    local port
    local attempts
    port="$(python3 -c '
import socket
sock = socket.socket()
sock.bind(("127.0.0.1", 0))
print(sock.getsockname()[1])
sock.close()
')"
    python3 -m http.server "$port" --bind 127.0.0.1 --directory "$directory" \
        > "$TMP_DIR/http-server.log" 2>&1 &
    HTTP_PID=$!
    HTTP_PORT="$port"
    attempts=0
    while (( attempts < 50 )); do
        if curl -fsS --max-time 1 "http://127.0.0.1:$port/" >/dev/null 2>&1; then
            return 0
        fi
        attempts=$((attempts + 1))
        sleep 0.1
    done
    fail "loopback HTTP server did not start"
}

stop_http_server() {
    if [[ -n "$HTTP_PID" ]]; then
        kill "$HTTP_PID" >/dev/null 2>&1 || true
        wait "$HTTP_PID" 2>/dev/null || true
        HTTP_PID=""
    fi
}

make_raw_tar() {
    local output="$1"
    local mode="$2"
    local extra="${3:-}"
    python3 - "$output" "$mode" "$extra" <<'PY'
import io
import sys
import tarfile
import time

output, mode, extra = sys.argv[1], sys.argv[2], sys.argv[3]
with tarfile.open(output, "w:gz") as archive:
    if mode == "traversal":
        entry = tarfile.TarInfo("../escape")
        data = b"escaped\n"
        entry.size = len(data)
        entry.mtime = 0
        archive.addfile(entry, io.BytesIO(data))
    elif mode == "absolute":
        entry = tarfile.TarInfo(extra)
        data = b"escaped\n"
        entry.size = len(data)
        entry.mtime = 0
        archive.addfile(entry, io.BytesIO(data))
    elif mode == "symlink-escape":
        root = tarfile.TarInfo("NaxUI.app")
        root.type = tarfile.DIRTYPE
        root.mode = 0o755
        root.mtime = 0
        archive.addfile(root)
        link = tarfile.TarInfo("NaxUI.app/escape")
        link.type = tarfile.SYMTYPE
        link.linkname = "../../outside"
        link.mode = 0o777
        link.mtime = 0
        archive.addfile(link)
    elif mode == "hardlink":
        entry = tarfile.TarInfo("NaxUI.app")
        entry.type = tarfile.DIRTYPE
        entry.mode = 0o755
        entry.mtime = 0
        archive.addfile(entry)
        target = tarfile.TarInfo("NaxUI.app/target")
        data = b"target\n"
        target.size = len(data)
        target.mtime = 0
        archive.addfile(target, io.BytesIO(data))
        link = tarfile.TarInfo("NaxUI.app/hardlink")
        link.type = tarfile.LNKTYPE
        link.linkname = "NaxUI.app/target"
        link.mtime = 0
        archive.addfile(link)
    elif mode == "large":
        root = tarfile.TarInfo("NaxUI.app")
        root.type = tarfile.DIRTYPE
        root.mode = 0o755
        root.mtime = 0
        archive.addfile(root)
        entry = tarfile.TarInfo("NaxUI.app/large.bin")
        data = b"x" * 4096
        entry.size = len(data)
        entry.mtime = 0
        archive.addfile(entry, io.BytesIO(data))
    else:
        raise SystemExit(f"unknown mode: {mode}")
PY
}

main() {
    mkdir -p "$EVIDENCE_DIR"
    : > "$LOG"
    require_tools
    chmod +x "$UPDATER" "$ARCHIVE_HELPER"

    PLATFORM="$(uname -s)"
    case "$PLATFORM" in
        Darwin) PLATFORM=macos ;;
        Linux) PLATFORM=linux ;;
        *) fail "unsupported test host: $PLATFORM" ;;
    esac
    ARCH="$(uname -m)"
    case "$ARCH" in
        arm64|aarch64) ARCH=arm64 ;;
        x86_64|amd64) ARCH=x86_64 ;;
        *) fail "unsupported test arch: $ARCH" ;;
    esac

    say "host=$(uname -s) $(uname -m) platform=$PLATFORM arch=$ARCH"
    say "openssl=$("$NAXUI_OPENSSL" version 2>/dev/null || openssl version)"
    say "evidence=$LOG"

    KEYRING="$TMP_DIR/keyring"
    mkdir -p "$KEYRING"
    PRIVATE_A="$(generate_key release-a)"
    PRIVATE_B="$(generate_key release-b)"
    grep -Rq 'PRIVATE KEY' "$KEYRING" &&
        fail "private key unexpectedly present in keyring" || true
    ASSERTIONS=$((ASSERTIONS + 1))

    local app_archive_026="$TMP_DIR/app-0.2.6.tar.gz"
    local app_archive_027="$TMP_DIR/app-0.2.7.tar.gz"
    local app_archive_028="$TMP_DIR/app-0.2.8.tar.gz"
    local file_archive_027="$TMP_DIR/file-0.2.7.tar.gz"
    run_fixture make_app_archive 0.2.6 "$app_archive_026"
    run_fixture make_app_archive 0.2.7 "$app_archive_027"
    run_fixture make_app_archive 0.2.8 "$app_archive_028"
    run_fixture make_file_archive 0.2.7 "$file_archive_027"

    local manifest_026="$TMP_DIR/manifest-0.2.6.json"
    local manifest_027="$TMP_DIR/manifest-0.2.7.json"
    local manifest_028="$TMP_DIR/manifest-0.2.8.json"
    local manifest_025="$TMP_DIR/manifest-0.2.5.json"
    run_fixture make_signed_manifest "$app_archive_026" 0.2.6 "$manifest_026"
    run_fixture make_signed_manifest "$app_archive_027" 0.2.7 "$manifest_027"
    run_fixture make_signed_manifest "$app_archive_028" 0.2.8 "$manifest_028"
    run_fixture make_signed_manifest "$app_archive_026" 0.2.5 "$manifest_025"

    say "== local check semantics =="
    run_ok "$UPDATER" check --manifest "$manifest_027" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH"
    assert_contains "$CMD_OUTPUT" "status=update-available"
    assert_contains "$CMD_OUTPUT" "availableVersion=0.2.7"

    run_ok "$UPDATER" check --manifest "$manifest_026" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH"
    assert_contains "$CMD_OUTPUT" "status=up-to-date"

    run_fail "status=downgrade-rejected" "$UPDATER" check \
        --manifest "$manifest_025" --current-version 0.2.6 \
        --keyring "$KEYRING" --platform "$PLATFORM" --arch "$ARCH"
    assert_contains "$CMD_OUTPUT" "status=downgrade-rejected"

    local pre_manifest="$TMP_DIR/manifest-pre.json"
    run_fixture make_signed_manifest "$app_archive_027" "0.2.7-rc.1" "$pre_manifest"
    run_fail "pre-release/build metadata is not supported" "$UPDATER" check \
        --manifest "$pre_manifest" --current-version 0.2.6 \
        --keyring "$KEYRING" --platform "$PLATFORM" --arch "$ARCH"

    local invalid_manifest="$TMP_DIR/manifest-invalid.json"
    run_fixture make_signed_manifest "$app_archive_027" "v0.2.7" "$invalid_manifest"
    run_fail "is not a valid stable MAJOR.MINOR.PATCH version" "$UPDATER" check \
        --manifest "$invalid_manifest" --current-version 0.2.6 \
        --keyring "$KEYRING" --platform "$PLATFORM" --arch "$ARCH"

    local unsigned_manifest="$TMP_DIR/manifest-unsigned.json"
    run_fixture make_unsigned_manifest "$app_archive_027" 0.2.7 "$unsigned_manifest"
    run_fail "manifest signature is required but missing" "$UPDATER" check \
        --manifest "$unsigned_manifest" --current-version 0.2.6 \
        --keyring "$KEYRING" --platform "$PLATFORM" --arch "$ARCH"

    local changed_manifest="$TMP_DIR/manifest-changed.json"
    jq '.version = "0.2.8"' "$manifest_027" > "$changed_manifest"
    run_fail "Ed25519 signature verification failed" "$UPDATER" check \
        --manifest "$changed_manifest" --current-version 0.2.6 \
        --keyring "$KEYRING" --platform "$PLATFORM" --arch "$ARCH"

    local bad_signature_manifest="$TMP_DIR/manifest-bad-signature.json"
    local bad_signature
    bad_signature="$(python3 -c 'import base64; print(base64.b64encode(b"\0" * 64).decode())')"
    jq --arg bad_signature "$bad_signature" '.signature.value = $bad_signature' \
        "$manifest_027" > "$bad_signature_manifest"
    run_fail "Ed25519 signature verification failed" "$UPDATER" check \
        --manifest "$bad_signature_manifest" --current-version 0.2.6 \
        --keyring "$KEYRING" --platform "$PLATFORM" --arch "$ARCH"

    local file_manifest_url="file://$manifest_027"
    run_ok "$UPDATER" check --manifest "$file_manifest_url" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH"
    assert_contains "$CMD_OUTPUT" "status=update-available"

    local manifest_027_b="$TMP_DIR/manifest-0.2.7-release-b.json"
    run_fixture make_signed_manifest "$app_archive_027" 0.2.7 "$manifest_027_b" \
        --key "$PRIVATE_B" --key-id release-b
    run_ok "$UPDATER" check --manifest "$manifest_027_b" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH"
    assert_contains "$CMD_OUTPUT" "status=update-available"
    assert_contains "$CMD_OUTPUT" "keyId=release-b"

    local keyring_a="$TMP_DIR/keyring-a"
    mkdir -p "$keyring_a"
    cp "$KEYRING/release-a.pem" "$keyring_a/release-a.pem"
    run_fail "public key not found for keyId release-b" "$UPDATER" check \
        --manifest "$manifest_027_b" --current-version 0.2.6 \
        --keyring "$keyring_a" --platform "$PLATFORM" --arch "$ARCH"

    local keyring_b="$TMP_DIR/keyring-b"
    mkdir -p "$keyring_b"
    cp "$KEYRING/release-b.pem" "$keyring_b/release-b.pem"
    run_fail "public key not found for keyId release-a" "$UPDATER" check \
        --manifest "$manifest_027" --current-version 0.2.6 \
        --keyring "$keyring_b" --platform "$PLATFORM" --arch "$ARCH"

    local keyring_private="$TMP_DIR/keyring-private"
    mkdir -p "$keyring_private"
    cp "$PRIVATE_A" "$keyring_private/release-a.pem"
    run_fail "not an Ed25519 public key" "$UPDATER" check \
        --manifest "$manifest_027" --current-version 0.2.6 \
        --keyring "$keyring_private" --platform "$PLATFORM" --arch "$ARCH"

    say "== local staging, directory apply, rollback =="
    local dir_root="$TMP_DIR/target with spaces"
    local dir_target="$dir_root/NaxUI App.app"
    local dir_state="$TMP_DIR/state with spaces/directory"
    create_target_app "$dir_target"
    run_ok "$UPDATER" stage --manifest "$manifest_027" --target "$dir_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" --state-dir "$dir_state"
    assert_contains "$CMD_OUTPUT" "status=staged"
    assert_contains "$CMD_OUTPUT" "targetType=directory"
    assert_file_contains "$dir_target/Contents/Info.plist" "version=0.2.6"
    assert_exists "$dir_state/staging/next/artifact.tar.gz"
    assert_exists "$dir_state/staging/next/metadata.json"

    run_ok "$UPDATER" status --state-dir "$dir_state"
    assert_contains "$CMD_OUTPUT" "status=staged"
    assert_contains "$CMD_OUTPUT" "stagedVersion=0.2.7"
    assert_contains "$CMD_OUTPUT" "currentVersion=0.2.6"

    run_ok "$UPDATER" apply --state-dir "$dir_state" --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH"
    assert_contains "$CMD_OUTPUT" "status=applied"
    assert_file_contains "$dir_target/Contents/Info.plist" "version=0.2.7"
    assert_executable "$dir_target/Contents/MacOS/naxui-native"
    assert_absent "$dir_state/staging/next"

    run_ok "$UPDATER" status --state-dir "$dir_state"
    assert_contains "$CMD_OUTPUT" "status=ready"
    assert_contains "$CMD_OUTPUT" "currentVersion=0.2.7"
    assert_contains "$CMD_OUTPUT" "lastBackupVersion=0.2.6"

    run_ok "$UPDATER" rollback --state-dir "$dir_state" \
        --platform "$PLATFORM" --arch "$ARCH"
    assert_contains "$CMD_OUTPUT" "status=rolled-back"
    assert_file_contains "$dir_target/Contents/Info.plist" "version=0.2.6"
    assert_executable "$dir_target/Contents/MacOS/naxui-native"

    run_ok "$UPDATER" status --state-dir "$dir_state"
    assert_contains "$CMD_OUTPUT" "currentVersion=0.2.6"
    assert_contains "$CMD_OUTPUT" "lastRollbackVersion=0.2.6"

    run_fail "no backup is available for rollback" "$UPDATER" rollback \
        --state-dir "$dir_state" --platform "$PLATFORM" --arch "$ARCH"

    say "== single-file apply and rollback =="
    local file_root="$TMP_DIR/file target"
    local file_target="$file_root/naxui native"
    local file_state="$TMP_DIR/state with spaces/file"
    create_target_file "$file_target"
    local file_manifest="$TMP_DIR/manifest-file-0.2.7.json"
    run_fixture make_signed_manifest "$file_archive_027" 0.2.7 "$file_manifest"
    run_ok "$UPDATER" stage --manifest "$file_manifest" --target "$file_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" --state-dir "$file_state"
    assert_contains "$CMD_OUTPUT" "targetType=file"
    run_ok "$UPDATER" apply --state-dir "$file_state" --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH"
    assert_file_contains "$file_target" "runtime 0.2.7"
    assert_executable "$file_target"
    run_ok "$UPDATER" rollback --state-dir "$file_state" \
        --platform "$PLATFORM" --arch "$ARCH"
    assert_file_contains "$file_target" "runtime 0.2.6"
    assert_executable "$file_target"

    say "== tampered backup is rejected =="
    local backup_target="$TMP_DIR/backup-target/NaxUI.app"
    local backup_state="$TMP_DIR/backup-state"
    create_target_app "$backup_target"
    run_ok "$UPDATER" stage --manifest "$manifest_027" --target "$backup_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" --state-dir "$backup_state"
    run_ok "$UPDATER" apply --state-dir "$backup_state" --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH"
    local backup_id
    backup_id="$(jq -r '.backupQueue[-1].id' "$backup_state/state.json")"
    printf 'tampered\n' >> "$backup_state/backups/$backup_id/payload/Contents/Info.plist"
    run_fail "backup payload failed integrity verification" "$UPDATER" rollback \
        --state-dir "$backup_state" --platform "$PLATFORM" --arch "$ARCH"
    assert_file_contains "$backup_target/Contents/Info.plist" "version=0.2.7"

    say "== loopback HTTP check and stage =="
    local http_dir="$TMP_DIR/http server"
    mkdir -p "$http_dir"
    cp "$app_archive_027" "$http_dir/$(basename "$app_archive_027")"
    local http_port
    start_http_server "$http_dir"
    http_port="$HTTP_PORT"
    local http_manifest="$http_dir/update.json"
    run_fixture "$MAKE_MANIFEST" \
        --file "$http_dir/$(basename "$app_archive_027")" \
        --platform "$PLATFORM" --arch "$ARCH" --kind tar.gz \
        --version 0.2.7 \
        --path "$(basename "$app_archive_027")" \
        --url "http://127.0.0.1:$http_port/$(basename "$app_archive_027")" \
        --key "$PRIVATE_A" --key-id release-a \
        --out "$http_manifest"

    run_fail "HTTP is disabled for production paths" "$UPDATER" check \
        --manifest "http://127.0.0.1:$http_port/update.json" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH"
    run_ok "$UPDATER" check \
        --manifest "http://127.0.0.1:$http_port/update.json" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" --allow-insecure-http
    assert_contains "$CMD_OUTPUT" "status=update-available"

    local http_state="$TMP_DIR/http-state"
    local http_target="$TMP_DIR/http-target/NaxUI.app"
    create_target_app "$http_target"
    run_ok "$UPDATER" stage \
        --manifest "http://127.0.0.1:$http_port/update.json" \
        --target "$http_target" --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" --state-dir "$http_state" \
        --allow-insecure-http
    assert_contains "$CMD_OUTPUT" "status=staged"
    stop_http_server

    say "== archive and artifact fail-closed checks =="
    local security_target="$TMP_DIR/security-target/NaxUI.app"
    create_target_app "$security_target"

    local tamper_size_dir="$TMP_DIR/tamper-size"
    mkdir -p "$tamper_size_dir"
    cp "$app_archive_027" "$tamper_size_dir/$(basename "$app_archive_027")"
    printf 'x' >> "$tamper_size_dir/$(basename "$app_archive_027")"
    run_fail "artifact size mismatch" "$UPDATER" stage \
        --manifest "$manifest_027" --target "$security_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" \
        --state-dir "$TMP_DIR/security-size-state" \
        --artifact "$tamper_size_dir/$(basename "$app_archive_027")"
    assert_file_contains "$security_target/Contents/Info.plist" "version=0.2.6"
    assert_absent "$TMP_DIR/security-size-state/staging/next"

    local tamper_sha_dir="$TMP_DIR/tamper-sha"
    mkdir -p "$tamper_sha_dir"
    cp "$app_archive_027" "$tamper_sha_dir/$(basename "$app_archive_027")"
    printf 'X' | dd of="$tamper_sha_dir/$(basename "$app_archive_027")" \
        bs=1 seek=0 conv=notrunc 2>/dev/null
    run_fail "artifact SHA-256 mismatch" "$UPDATER" stage \
        --manifest "$manifest_027" --target "$security_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" \
        --state-dir "$TMP_DIR/security-sha-state" \
        --artifact "$tamper_sha_dir/$(basename "$app_archive_027")"
    assert_file_contains "$security_target/Contents/Info.plist" "version=0.2.6"
    assert_absent "$TMP_DIR/security-sha-state/staging/next"

    local traversal_archive="$TMP_DIR/traversal.tar.gz"
    make_raw_tar "$traversal_archive" traversal
    local traversal_manifest="$TMP_DIR/traversal.json"
    run_fixture make_signed_manifest "$traversal_archive" 0.2.7 "$traversal_manifest"
    run_fail "escapes the staging root" "$UPDATER" stage \
        --manifest "$traversal_manifest" --target "$security_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" \
        --state-dir "$TMP_DIR/traversal-state"
    assert_absent "$TMP_DIR/escape"
    assert_absent "$TMP_DIR/traversal-state/staging/next"

    local absolute_archive="$TMP_DIR/absolute.tar.gz"
    local absolute_escape="$TMP_DIR/absolute-escape-$RANDOM"
    make_raw_tar "$absolute_archive" absolute "$absolute_escape"
    local absolute_manifest="$TMP_DIR/absolute.json"
    run_fixture make_signed_manifest "$absolute_archive" 0.2.7 "$absolute_manifest"
    run_fail "absolute path" "$UPDATER" stage \
        --manifest "$absolute_manifest" --target "$security_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" \
        --state-dir "$TMP_DIR/absolute-state"
    assert_absent "$absolute_escape"
    assert_absent "$TMP_DIR/absolute-state/staging/next"

    local symlink_archive="$TMP_DIR/symlink-escape.tar.gz"
    make_raw_tar "$symlink_archive" symlink-escape
    local symlink_manifest="$TMP_DIR/symlink-escape.json"
    run_fixture make_signed_manifest "$symlink_archive" 0.2.7 "$symlink_manifest"
    run_fail "symlink escapes the payload root" "$UPDATER" stage \
        --manifest "$symlink_manifest" --target "$security_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" \
        --state-dir "$TMP_DIR/symlink-state"
    assert_absent "$TMP_DIR/symlink-state/staging/next"

    local hardlink_archive="$TMP_DIR/hardlink.tar.gz"
    make_raw_tar "$hardlink_archive" hardlink
    local hardlink_manifest="$TMP_DIR/hardlink.json"
    run_fixture make_signed_manifest "$hardlink_archive" 0.2.7 "$hardlink_manifest"
    run_fail "hardlink" "$UPDATER" stage \
        --manifest "$hardlink_manifest" --target "$security_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" \
        --state-dir "$TMP_DIR/hardlink-state"

    run_fail "manifest artifact size" "$UPDATER" check \
        --manifest "$manifest_027" --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" --max-archive-bytes 1
    run_fail "manifest artifact size" "$UPDATER" stage \
        --manifest "$manifest_027" --target "$security_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" \
        --state-dir "$TMP_DIR/oversize-state" --max-archive-bytes 1

    local large_archive="$TMP_DIR/large.tar.gz"
    make_raw_tar "$large_archive" large
    local large_manifest="$TMP_DIR/large.json"
    run_fixture make_signed_manifest "$large_archive" 0.2.7 "$large_manifest"
    run_fail "exceeding the limit" "$UPDATER" stage \
        --manifest "$large_manifest" --target "$security_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" \
        --state-dir "$TMP_DIR/large-state" --max-extracted-bytes 512

    run_fail "archive exceeds the entry limit" "$UPDATER" stage \
        --manifest "$manifest_027" --target "$security_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" \
        --state-dir "$TMP_DIR/entries-state" --max-entries 1

    local file_for_dir_manifest="$TMP_DIR/file-for-dir.json"
    run_fixture make_signed_manifest "$file_archive_027" 0.2.7 "$file_for_dir_manifest"
    run_fail "archive top-level payload is file" "$UPDATER" stage \
        --manifest "$file_for_dir_manifest" --target "$security_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" \
        --state-dir "$TMP_DIR/mismatch-state"

    say "== apply integrity failure keeps old target =="
    local integrity_target="$TMP_DIR/integrity-target/NaxUI.app"
    local integrity_state="$TMP_DIR/integrity-state"
    create_target_app "$integrity_target"
    run_ok "$UPDATER" stage --manifest "$manifest_028" --target "$integrity_target" \
        --current-version 0.2.6 --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH" --state-dir "$integrity_state"
    printf 'tampered\n' >> "$integrity_state/staging/next/payload/Contents/Info.plist"
    run_fail "staged payload failed integrity verification" "$UPDATER" apply \
        --state-dir "$integrity_state" --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH"
    assert_file_contains "$integrity_target/Contents/Info.plist" "version=0.2.6"

    say "== internal symlinks are preserved =="
    local symlink_fixture="$TMP_DIR/fixtures/safe-symlink"
    mkdir -p "$symlink_fixture/NaxUI.app/Contents/MacOS"
    mkdir -p "$symlink_fixture/NaxUI.app/Contents/Frameworks/Foo.framework/Versions/A"
    printf 'version=0.2.7\n' > "$symlink_fixture/NaxUI.app/Contents/Info.plist"
    printf '#!/bin/sh\nprintf "runtime 0.2.7\\n"\n' \
        > "$symlink_fixture/NaxUI.app/Contents/MacOS/naxui-native"
    chmod 755 "$symlink_fixture/NaxUI.app/Contents/MacOS/naxui-native"
    printf 'framework\n' \
        > "$symlink_fixture/NaxUI.app/Contents/Frameworks/Foo.framework/Versions/A/Foo"
    ln -s A "$symlink_fixture/NaxUI.app/Contents/Frameworks/Foo.framework/Versions/Current"
    local safe_symlink_archive="$TMP_DIR/safe-symlink.tar.gz"
    (
        cd "$symlink_fixture"
        COPYFILE_DISABLE=1 tar -czf "$safe_symlink_archive" NaxUI.app
    )
    local safe_symlink_manifest="$TMP_DIR/safe-symlink.json"
    run_fixture make_signed_manifest "$safe_symlink_archive" 0.2.7 "$safe_symlink_manifest"
    local symlink_target="$TMP_DIR/safe-symlink-target/NaxUI.app"
    local symlink_state="$TMP_DIR/safe-symlink-state"
    create_target_app "$symlink_target"
    run_ok "$UPDATER" stage --manifest "$safe_symlink_manifest" \
        --target "$symlink_target" --current-version 0.2.6 \
        --keyring "$KEYRING" --platform "$PLATFORM" --arch "$ARCH" \
        --state-dir "$symlink_state"
    run_ok "$UPDATER" apply --state-dir "$symlink_state" --keyring "$KEYRING" \
        --platform "$PLATFORM" --arch "$ARCH"
    assert_symlink \
        "$symlink_target/Contents/Frameworks/Foo.framework/Versions/Current"

    say "== status without state =="
    run_ok "$UPDATER" status --state-dir "$TMP_DIR/empty-state"
    assert_contains "$CMD_OUTPUT" "status=not-initialized"

    local total
    total=$((POSITIVE_COMMANDS + ASSERTIONS + NEGATIVE_CHECKS))
    say "updater-tests: PASS"
    say "positive_commands=$POSITIVE_COMMANDS assertions=$ASSERTIONS negative_checks=$NEGATIVE_CHECKS total=$total"
    say "evidence=$LOG"
}

main "$@"
