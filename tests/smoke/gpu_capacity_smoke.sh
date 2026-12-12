#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_require_linux_x86_64

CC="${CC:-gcc}"
LIBCAIRO="$(naxui_resolve_library libcairo.so.2 NAXUI_LIBCAIRO)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/naxui-gpu-capacity.XXXXXX")"
BIN="$TMP/gpu_capacity_smoke"
OUT="$TMP/stdout.log"
ERR="$TMP/stderr.log"

cleanup() {
    if [[ "${NAXUI_KEEP_GPU_CAPACITY_TMP:-0}" != "1" ]]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

echo "== build capacity smoke =="
"$CC" -O2 -Wall -Wextra -Wno-unused-parameter -Wno-unused-function \
    -Wno-unused-variable -DNAXUI_TEST_HOOKS -DNAXUI_TEST_NO_DSO_HANDLE \
    -I"$ROOT/native" -I"$ROOT/third_party" \
    -o "$BIN" "$ROOT/tests/smoke/gpu_capacity_smoke.c" \
    "$ROOT/native/gl.c" "$ROOT/gpu/shim.c" "$ROOT/native/image.c" \
    "$LIBCAIRO" -ldl -lm

echo "== run capacity smoke =="
set +e
"$BIN" >"$OUT" 2>"$ERR"
status=$?
set -e
cat "$OUT"
cat "$ERR" >&2
[[ "$status" -eq 0 ]] || fail "capacity smoke exited $status"

grep -Fq 'gl capacities shapes=8192 texts=4096 images=128 clips=64' "$OUT" \
    || fail "missing GL capacity readout"
grep -Fq 'gl drops shapes=3 texts=2 images=2 clips=2' "$OUT" \
    || fail "missing GL drop count readout"
grep -Fq 'gpu capacities shapes=4096 texts=2048 images=128 clips=32' "$OUT" \
    || fail "missing GPU capacity readout"
grep -Fq 'gpu drops shapes=3 texts=2 images=2 clips=2' "$OUT" \
    || fail "missing GPU drop count readout"

assert_once() {
    local pattern="$1"
    local count
    count="$(grep -cF "$pattern" "$ERR" || true)"
    [[ "$count" -eq 1 ]] || fail "expected one stderr line for '$pattern', got $count"
}

assert_once 'native: GL capacity exceeded: resource=shapes capacity=8192 dropped=1'
assert_once 'native: GL capacity exceeded: resource=texts capacity=4096 dropped=1'
assert_once 'native: GL capacity exceeded: resource=images capacity=128 dropped=1'
assert_once 'native: GL capacity exceeded: resource=clips capacity=64 dropped=1'
assert_once 'native: GPU capacity exceeded: resource=shapes capacity=4096 dropped=1'
assert_once 'native: GPU capacity exceeded: resource=texts capacity=2048 dropped=1'
assert_once 'native: GPU capacity exceeded: resource=images capacity=128 dropped=1'
assert_once 'native: GPU capacity exceeded: resource=clips capacity=32 dropped=1'
assert_once 'native: GL dropped primitives: shapes=3 texts=2 images=2 clips=2'
assert_once 'native: GPU dropped primitives: shapes=3 texts=2 images=2 clips=2'

echo "PASS: GL/GPU capacity overflow is counted, diagnosed once, and summarized"
echo "artifacts=$TMP"
