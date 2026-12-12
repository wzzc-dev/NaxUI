#!/usr/bin/env bash

# naxui_target_fresh <output> [input...]
#
# True when <output> exists and none of the NaxUI sources nor the extra inputs
# are newer than it. The pinned Nax compiler has no incremental mode, so every
# `nax build` recompiles the shared core; callers use this to avoid rebuilding
# a target they already produced for the current tree.
#
# A find failure (missing input, unsupported predicate) is treated as "stale"
# so the caller rebuilds instead of silently reusing an unverified artifact.
#
# native/lib holds the generated C objects and the libnaxui_native.a archive
# (gitignored). It lives inside the scanned native/ tree, so it is pruned:
# otherwise the objects would look like "newer sources" for each other and every
# call would relink everything.
naxui_target_fresh() {
    if [[ "${NAXUI_FORCE_REBUILD:-0}" == "1" ]]; then
        return 1
    fi
    local output="$1"
    shift
    if [[ ! -f "${output}" ]]; then
        return 1
    fi
    local newer
    if ! newer="$(find "${ROOT}/core" "${ROOT}/native" "${ROOT}/package.toml" \
        "$@" -path "${ROOT}/native/lib" -prune -o \
        -type f -newer "${output}" -print -quit 2>/dev/null)"; then
        return 1
    fi
    [[ -z "${newer}" ]]
}

# naxui_run_nax_test_suite <path>
#
# The pinned compiler exits 0 even when a test assertion fails, so checking the
# process status alone lets a red suite pass CI. Capture the combined output,
# fail on both the process status and Nax's failure markers, and leave the log
# on disk when a suite fails so CI diagnostics still retain the exact lines.
naxui_run_nax_test_suite() {
    if [[ $# -ne 1 ]]; then
        echo "error: naxui_run_nax_test_suite requires one test path" >&2
        return 2
    fi
    local path="$1"
    local output status
    output="$(mktemp "${TMPDIR:-/tmp}/naxui-nax-test.XXXXXX")"

    echo "== $path =="
    set +e
    NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test "$path" 2>&1 | tee "$output"
    status=${PIPESTATUS[0]}
    set -e

    if [[ "$status" -ne 0 ]]; then
        echo "error: nax test exited ${status} for ${path}" >&2
        echo "       captured output: ${output}" >&2
        return 1
    fi

    if grep -Eq \
        'FAILED[[:space:]]*$|testing\.ASSERTION_FAILED|[1-9][0-9]* failed\.[[:space:]]*$' \
        "$output"; then
        echo "error: nax test reported assertion failures for ${path}" >&2
        grep -En \
            'FAILED[[:space:]]*$|testing\.ASSERTION_FAILED|[1-9][0-9]* failed\.[[:space:]]*$' \
            "$output" >&2 || true
        echo "       captured output: ${output}" >&2
        return 1
    fi

    rm -f "$output"
}

naxui_require_linux_x86_64() {
    local host_os host_arch
    host_os="$(uname -s)"
    host_arch="$(uname -m)"
    if [[ "${host_os}" != "Linux" || "${host_arch}" != "x86_64" ]]; then
        echo "error: NaxUI build scripts currently link and validate only Linux x86_64." >&2
        echo "       This host reports ${host_os} ${host_arch}; native, GPU, WebView and" >&2
        echo "       packaging targets have not been validated on other platforms." >&2
        exit 2
    fi
}

naxui_require_macos_arm64() {
    local host_os host_arch
    host_os="$(uname -s)"
    host_arch="$(uname -m)"
    if [[ "${host_os}" != "Darwin" || "${host_arch}" != "arm64" ]]; then
        echo "error: the macOS backend currently targets Apple Silicon (Darwin arm64)." >&2
        echo "       This host reports ${host_os} ${host_arch}; the pinned Nax internal" >&2
        echo "       Darwin linker rejects non-arm64 output." >&2
        exit 2
    fi
}

naxui_resolve_library() {
    local name="$1"
    local override_name="$2"
    local override="${!override_name:-}"
    local resolved

    if [[ -n "${override}" ]]; then
        if [[ ! -e "${override}" ]]; then
            echo "error: ${override_name}=${override} does not exist" >&2
            exit 2
        fi
        printf '%s\n' "${override}"
        return 0
    fi

    resolved="$(gcc -print-file-name="${name}")"
    if [[ "${resolved}" == "${name}" || ! -e "${resolved}" ]]; then
        echo "error: runtime library ${name} was not found." >&2
        echo "       Install the matching runtime package or set ${override_name}." >&2
        exit 2
    fi
    printf '%s\n' "${resolved}"
}

naxui_init_linux_build() {
    naxui_require_linux_x86_64
    if [[ -z "${NAX_ROOT:-}" ]]; then
        if [[ -x "$ROOT/.toolchain/nax-src/build/nax" ]]; then
            NAX_ROOT="$ROOT/.toolchain/nax-src"
        else
            NAX_ROOT="$ROOT/../nax-src"
        fi
    fi
    NAX_BIN="${NAX_BIN:-$NAX_ROOT/build/nax}"
    NAX_LD="${NAX_LD:-$(command -v ld)}"
    NAX_DYNAMIC_LINKER="${NAX_DYNAMIC_LINKER:-$(gcc -print-file-name=ld-linux-x86-64.so.2)}"

    if [[ ! -x "${NAX_BIN}" ]]; then
        echo "error: nax was not found at ${NAX_BIN}." >&2
        echo "       Run scripts/bootstrap-nax.sh, or set NAX_ROOT/NAX_BIN." >&2
        exit 2
    fi
    if [[ ! -e "${NAX_DYNAMIC_LINKER}" ]]; then
        echo "error: ELF interpreter not found at ${NAX_DYNAMIC_LINKER}" >&2
        echo "       Set NAX_DYNAMIC_LINKER to the host's dynamic linker." >&2
        exit 2
    fi
}

naxui_init_macos_build() {
    naxui_require_macos_arm64
    if [[ -z "${NAX_ROOT:-}" ]]; then
        if [[ -x "$ROOT/.toolchain/nax-src/build/nax" ]]; then
            NAX_ROOT="$ROOT/.toolchain/nax-src"
        else
            NAX_ROOT="$ROOT/../nax-src"
        fi
    fi
    NAX_BIN="${NAX_BIN:-$NAX_ROOT/build/nax}"
    NAX_RUNTIME="${NAX_RUNTIME:-$NAX_ROOT/lib/darwin_arm64/libruntime.a}"

    if [[ ! -x "${NAX_BIN}" ]]; then
        echo "error: nax was not found at ${NAX_BIN}." >&2
        echo "       Run scripts/bootstrap-nax.sh, or set NAX_ROOT/NAX_BIN." >&2
        exit 2
    fi
    if [[ ! -e "${NAX_RUNTIME}" ]]; then
        echo "error: the Darwin arm64 Nax runtime was not found at ${NAX_RUNTIME}." >&2
        echo "       Run scripts/bootstrap-nax.sh, or set NAX_ROOT/NAX_RUNTIME." >&2
        exit 2
    fi
    for tool in xcrun clang cmake; do
        if ! command -v "${tool}" >/dev/null 2>&1; then
            echo "error: ${tool} is required for the macOS build." >&2
            exit 2
        fi
    done
}
