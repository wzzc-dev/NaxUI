#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_OS="$(uname -s)"
HOST_ARCH="$(uname -m)"

NAX_TAG="weekly.2026.50"
NAX_COMMIT="f19737caacc3a7aa270a74ae79ff0cd67fe79bce"
NAX_TARBALL_SHA256="ace4a973c21c4da4aa7fb7936f172cc9c17a7dd61217d46ba24436683aa01568"
NAX_TARBALL_URL="https://codeload.github.com/naxlang/nax/tar.gz/refs/tags/${NAX_TAG}"
FLOAT_CONSTANT_KEY_PATCH="scripts/patches/nax-float-constant-key.patch"
WINDOWS_RENAME_REPLACE_PATCH="scripts/patches/nax-windows-rename-replace.patch"

case "${HOST_OS}:${HOST_ARCH}" in
    Linux:x86_64)
        NAX_PLATFORM="linux-amd64"
        ;;
    Darwin:arm64)
        NAX_PLATFORM="darwin-arm64"
        ;;
    *)
        echo "error: the pinned Nax toolchain is validated only on Linux x86_64 and macOS arm64." >&2
        echo "       This host reports ${HOST_OS} ${HOST_ARCH}." >&2
        exit 2
        ;;
esac
PATCHES=("${FLOAT_CONSTANT_KEY_PATCH}" "${WINDOWS_RENAME_REPLACE_PATCH}")
PATCH_SIGNATURE="${FLOAT_CONSTANT_KEY_PATCH}+${WINDOWS_RENAME_REPLACE_PATCH}"

TOOLCHAIN_DIR="${NAX_TOOLCHAIN_DIR:-${ROOT}/.toolchain}"
NAX_SRC="${TOOLCHAIN_DIR}/nax-src"
NAX_BIN="${NAX_SRC}/build/nax"
PIN_FILE="${NAX_SRC}/.nax-pin"
NAX_TARBALL="${TOOLCHAIN_DIR}/nax-${NAX_TAG}.tar.gz"
FORCE="${1:-}"

if [[ -z "${NAX_BUILD_JOBS:-}" ]]; then
    if command -v nproc >/dev/null 2>&1; then
        NAX_BUILD_JOBS="$(nproc)"
    elif command -v sysctl >/dev/null 2>&1; then
        NAX_BUILD_JOBS="$(sysctl -n hw.ncpu)"
    else
        NAX_BUILD_JOBS=2
    fi
fi
JOBS="${NAX_BUILD_JOBS}"

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

if [[ "${FORCE}" != "--force" && -x "${NAX_BIN}" && -f "${PIN_FILE}" ]] &&
        grep -qx "commit=${NAX_COMMIT}" "${PIN_FILE}" &&
        grep -qx "platform=${NAX_PLATFORM}" "${PIN_FILE}" &&
        grep -qxF "patches=${PATCH_SIGNATURE}" "${PIN_FILE}"; then
    echo "Nax is already bootstrapped at ${NAX_BIN}"
    NAX_ROOT="${NAX_SRC}" "${NAX_BIN}" --version
    exit 0
fi

mkdir -p "${TOOLCHAIN_DIR}"
if [[ -f "${NAX_TARBALL}" ]] &&
        [[ "$(sha256_file "${NAX_TARBALL}")" == "${NAX_TARBALL_SHA256}" ]]; then
    echo "Reusing checksum-verified Nax ${NAX_TAG} tarball at ${NAX_TARBALL}"
else
    echo "Downloading Nax ${NAX_TAG} (${NAX_COMMIT})"
    curl -fL --retry 5 --retry-delay 3 --connect-timeout 20 \
        --output "${NAX_TARBALL}.part" "${NAX_TARBALL_URL}"
    actual_sha256="$(sha256_file "${NAX_TARBALL}.part")"
    if [[ "${actual_sha256}" != "${NAX_TARBALL_SHA256}" ]]; then
        echo "error: SHA-256 mismatch for ${NAX_TARBALL}.part" >&2
        echo "       expected ${NAX_TARBALL_SHA256}" >&2
        echo "       actual   ${actual_sha256}" >&2
        exit 1
    fi
    mv "${NAX_TARBALL}.part" "${NAX_TARBALL}"
fi

rm -rf "${NAX_SRC}"
mkdir -p "${NAX_SRC}"
tar -xzf "${NAX_TARBALL}" --strip-components=1 -C "${NAX_SRC}"

for patch_file in "${PATCHES[@]}"; do
    echo "Applying ${patch_file}"
    patch -p1 -d "${NAX_SRC}" < "${ROOT}/${patch_file}"
done

cat > "${PIN_FILE}" <<EOF
tag=${NAX_TAG}
commit=${NAX_COMMIT}
platform=${NAX_PLATFORM}
tarball=${NAX_TARBALL_URL}
sha256=${NAX_TARBALL_SHA256}
patches=${PATCH_SIGNATURE}
EOF

if [[ "${HOST_OS}" == "Darwin" ]]; then
    CMAKE_BIN="${CMAKE_BIN:-$(command -v cmake || true)}"
    if [[ -z "${CMAKE_BIN}" || ! -x "${CMAKE_BIN}" ]]; then
        echo "error: cmake is required; install it with 'brew install cmake'." >&2
        exit 2
    fi
    if ! xcrun --find clang >/dev/null 2>&1; then
        echo "error: Xcode command-line tools are required; run 'xcode-select --install'." >&2
        exit 2
    fi
    BREW_PREFIX="${NAX_BREW_PREFIX:-$(brew --prefix 2>/dev/null || printf '/opt/homebrew')}"
    CMAKE_PREFIX="${NAX_CMAKE_PREFIX_PATH:-${BREW_PREFIX}}"
    if ! find "${CMAKE_PREFIX}/lib" -maxdepth 1 -name 'libuv*' -print -quit 2>/dev/null |
            grep -q .; then
        echo "error: libuv was not found under ${CMAKE_PREFIX}; install it with 'brew install libuv'." >&2
        exit 2
    fi
    RUNTIME_TOOLCHAIN="${NAX_SRC}/cmake/darwin-arm64-toolchain.cmake"

    echo "Building the Nax Darwin arm64 runtime"
    "${CMAKE_BIN}" -B "${NAX_SRC}/build-runtime" -S "${NAX_SRC}/runtime" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_TOOLCHAIN_FILE="${RUNTIME_TOOLCHAIN}" \
        -DCMAKE_C_COMPILER=/usr/bin/clang \
        -DCMAKE_PREFIX_PATH="${CMAKE_PREFIX}"
    "${CMAKE_BIN}" --build "${NAX_SRC}/build-runtime" --target runtime -j "${JOBS}"

    echo "Building the Nax compiler"
    "${CMAKE_BIN}" -B "${NAX_SRC}/build" -S "${NAX_SRC}" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER=/usr/bin/clang \
        -DBUILD_TESTING=OFF \
        -DNAX_BUILD_NLS=OFF \
        -DNAX_BUILD_NPKG=OFF \
        -DCMAKE_PREFIX_PATH="${CMAKE_PREFIX}"
    "${CMAKE_BIN}" --build "${NAX_SRC}/build" --target nax -j "${JOBS}"
else
    echo "Building the Nax runtime"
    cmake -B "${NAX_SRC}/build-runtime" -S "${NAX_SRC}/runtime" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_FLAGS="-U_FORTIFY_SOURCE"
    cmake --build "${NAX_SRC}/build-runtime" --target runtime -j "${JOBS}"

    echo "Building the Nax compiler"
    cmake -B "${NAX_SRC}/build" -S "${NAX_SRC}" \
        -DCMAKE_BUILD_TYPE=Release \
        -DNAX_BUILD_NLS=OFF \
        -DNAX_BUILD_NPKG=OFF \
        -DCMAKE_C_FLAGS="-U_FORTIFY_SOURCE"
    cmake --build "${NAX_SRC}/build" --target nax -j "${JOBS}"
fi

NAX_ROOT="${NAX_SRC}" "${NAX_BIN}" --version
echo "Pinned Nax ${NAX_TAG} (${NAX_PLATFORM}) is ready at ${NAX_BIN}"
