#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ "$(uname -s)" != "Linux" || "$(uname -m)" != "x86_64" ]]; then
    echo "error: the pinned Nax toolchain and frame patch are validated only on Linux x86_64." >&2
    echo "       This host reports $(uname -s) $(uname -m)." >&2
    exit 2
fi

NAX_TAG="weekly.2026.49"
NAX_COMMIT="ec02d4607d78cb9099b9c92d40aa69c2ace251dc"
NAX_TARBALL_SHA256="14b10b92f134ef87df7f8e6fc03fee5f10a62ea046e17186e4a37350b1a56787"
NAX_TARBALL_URL="https://codeload.github.com/naxlang/nax/tar.gz/refs/tags/${NAX_TAG}"

TOOLCHAIN_DIR="${NAX_TOOLCHAIN_DIR:-${ROOT}/.toolchain}"
NAX_SRC="${TOOLCHAIN_DIR}/nax-src"
NAX_BIN="${NAX_SRC}/build/nax"
PIN_FILE="${NAX_SRC}/.nax-pin"
NAX_TARBALL="${TOOLCHAIN_DIR}/nax-${NAX_TAG}.tar.gz"
FORCE="${1:-}"
JOBS="${NAX_BUILD_JOBS:-$(nproc)}"

if [[ "${FORCE}" != "--force" && -x "${NAX_BIN}" && -f "${PIN_FILE}" ]] &&
        grep -q "commit=${NAX_COMMIT}" "${PIN_FILE}"; then
    echo "Nax is already bootstrapped at ${NAX_BIN}"
    NAX_ROOT="${NAX_SRC}" "${NAX_BIN}" --version
    exit 0
fi

mkdir -p "${TOOLCHAIN_DIR}"
if [[ -f "${NAX_TARBALL}" ]] &&
        echo "${NAX_TARBALL_SHA256}  ${NAX_TARBALL}" | sha256sum -c --quiet 2>/dev/null; then
    echo "Reusing checksum-verified Nax ${NAX_TAG} tarball at ${NAX_TARBALL}"
else
    echo "Downloading Nax ${NAX_TAG} (${NAX_COMMIT})"
    curl -fL --retry 5 --retry-delay 3 --connect-timeout 20 \
        --output "${NAX_TARBALL}.part" "${NAX_TARBALL_URL}"
    echo "${NAX_TARBALL_SHA256}  ${NAX_TARBALL}.part" | sha256sum -c -
    mv "${NAX_TARBALL}.part" "${NAX_TARBALL}"
fi

rm -rf "${NAX_SRC}"
mkdir -p "${NAX_SRC}"
tar -xzf "${NAX_TARBALL}" --strip-components=1 -C "${NAX_SRC}"

echo "Applying the pinned amd64 frame-addressing fix"
patch -p1 -d "${NAX_SRC}" < "${ROOT}/scripts/patches/nax-amd64-frame.patch"

cat > "${PIN_FILE}" <<EOF
tag=${NAX_TAG}
commit=${NAX_COMMIT}
tarball=${NAX_TARBALL_URL}
sha256=${NAX_TARBALL_SHA256}
patch=scripts/patches/nax-amd64-frame.patch
EOF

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

NAX_ROOT="${NAX_SRC}" "${NAX_BIN}" --version
echo "Pinned Nax ${NAX_TAG} is ready at ${NAX_BIN}"
