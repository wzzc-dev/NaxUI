#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SOURCE="${ROOT}/tests/web_e2e/web_e2e.n"

if [[ -z "${NAX_BIN:-}" ]]; then
    if [[ -n "${NAX_ROOT:-}" && -x "${NAX_ROOT}/build/nax" ]]; then
        NAX_BIN="${NAX_ROOT}/build/nax"
    elif [[ -x "${ROOT}/.toolchain/nax-src/build/nax" ]]; then
        NAX_BIN="${ROOT}/.toolchain/nax-src/build/nax"
    elif [[ -x "${ROOT}/../nax-src/build/nax" ]]; then
        NAX_BIN="${ROOT}/../nax-src/build/nax"
    elif command -v nax >/dev/null 2>&1; then
        NAX_BIN="$(command -v nax)"
    else
        echo "error: pinned nax not found; set NAX_BIN or NAX_ROOT." >&2
        exit 2
    fi
fi

if [[ -z "${NAX_ROOT:-}" ]]; then
    NAX_ROOT="$(cd "$(dirname "${NAX_BIN}")/.." && pwd)"
fi

tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/naxui-mobile-native.XXXXXX")"
cleanup() {
    rm -rf "${tmpdir}"
}
trap cleanup EXIT

help_output="$("${NAX_BIN}" --help 2>&1)"
for target in linux_amd64 linux_arm64 linux_riscv64 darwin_amd64 darwin_arm64 windows_amd64; do
    if ! grep -Fq -- "- ${target}" <<<"${help_output}"; then
        echo "error: pinned nax help is missing expected target ${target}" >&2
        exit 1
    fi
done
if grep -Eqi -- '- (ios|android)' <<<"${help_output}"; then
    echo "error: pinned nax unexpectedly advertises an iOS/Android target" >&2
    exit 1
fi

for target in ios_arm64 android_arm64; do
    set +e
    output="$("${NAX_BIN}" build --target "${target}" "${SOURCE}" -o "${tmpdir}/${target}" 2>&1)"
    status=$?
    set -e
    if [[ "${status}" -eq 0 ]]; then
        echo "error: pinned nax accepted unsupported mobile target ${target}" >&2
        exit 1
    fi
    if ! grep -Fq "Invalid target: ${target}" <<<"${output}"; then
        echo "error: ${target} did not fail with the exact invalid-target diagnostic" >&2
        printf '%s\n' "${output}" >&2
        exit 1
    fi
    if ! grep -Fq "Available targets: linux_amd64, linux_arm64, linux_riscv64, darwin_amd64, darwin_arm64, windows_amd64" <<<"${output}"; then
        echo "error: ${target} did not print the pinned six-target registry" >&2
        printf '%s\n' "${output}" >&2
        exit 1
    fi
    printf 'mobile-native-blocker target=%s exit=%s diagnostic=Invalid-target\n' "${target}" "${status}"
done

set +e
env_output="$(NAX_ROOT="${NAX_ROOT}" BUILD_OS=ios BUILD_ARCH=arm64 \
    "${NAX_BIN}" build "${SOURCE}" -o "${tmpdir}/env-ios" 2>&1)"
env_status=$?
set -e
if [[ "${env_status}" -eq 0 ]]; then
    echo "error: BUILD_OS=ios BUILD_ARCH=arm64 unexpectedly compiled" >&2
    exit 1
fi
if ! grep -Fq "only support compiles to os linux/darwin/windows" <<<"${env_output}"; then
    echo "error: BUILD_OS=ios did not fail with the OS allowlist diagnostic" >&2
    printf '%s\n' "${env_output}" >&2
    exit 1
fi
printf 'mobile-native-blocker env-os=ios exit=%s diagnostic=linux/darwin/windows-only\n' "${env_status}"

for sysroot in "${NAX_ROOT}"/lib/ios_* "${NAX_ROOT}"/lib/android_*; do
    if [[ -e "${sysroot}" ]]; then
        echo "error: unexpected mobile runtime/sysroot directory: ${sysroot}" >&2
        exit 1
    fi
done
printf 'mobile-native-blocker sysroots=none-under-%s/lib/{ios,android}_*\n' "${NAX_ROOT}"

echo "mobile-native-blocker: pinned nax has no native iOS/Android target, runtime, or linker sysroot"
