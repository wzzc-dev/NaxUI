#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CC="${CC:-gcc}"
BUILD_DIR="${NAXUI_SANITIZER_BUILD_DIR:-$ROOT/build-fuzz}"
ITERATIONS="${1:-${NAXUI_FUZZ_ITERS:-20000}}"

mkdir -p "$BUILD_DIR"

CFLAGS=(
    -std=c11
    -O1
    -g
    -fno-omit-frame-pointer
    -fsanitize=address,undefined
    -fno-sanitize-recover=all
    -Wall
    -Wextra
)
LINK_FLAGS=(-fsanitize=address,undefined -lm)

echo "== build image decode fuzz harness =="
"$CC" "${CFLAGS[@]}" -Werror -I"$ROOT/native" \
    -c "$ROOT/tests/fuzz/image_decode_fuzz.c" \
    -o "$BUILD_DIR/image_decode_fuzz.o"
"$CC" "${CFLAGS[@]}" -w -I"$ROOT/native" \
    -c "$ROOT/native/image.c" \
    -o "$BUILD_DIR/image.o"
"$CC" -fsanitize=address,undefined -g \
    "$BUILD_DIR/image_decode_fuzz.o" "$BUILD_DIR/image.o" \
    "${LINK_FLAGS[@]}" -o "$BUILD_DIR/image_decode_fuzz"

echo "== build diagnostics smoke =="
"$CC" "${CFLAGS[@]}" -Werror -I"$ROOT/native" \
    "$ROOT/tests/fuzz/diagnostics_smoke.c" "$ROOT/native/diagnostics.c" \
    -fsanitize=address,undefined -g \
    -o "$BUILD_DIR/diagnostics_smoke"
"$CC" -std=c11 -O2 -g -Wall -Wextra -Werror -I"$ROOT/native" \
    "$ROOT/tests/fuzz/diagnostics_smoke.c" "$ROOT/native/diagnostics.c" \
    -o "$BUILD_DIR/diagnostics_crash"

echo "== build transform arithmetic smoke =="
"$CC" "${CFLAGS[@]}" -Werror \
    "$ROOT/tests/smoke/win_transform_smoke.c" \
    -fsanitize=address,undefined -g \
    -o "$BUILD_DIR/win_transform_smoke"

export ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=1:abort_on_error=1:strict_string_checks=1}"
export UBSAN_OPTIONS="${UBSAN_OPTIONS:-halt_on_error=1:print_stacktrace=1}"

echo "== run image decode fuzz (${ITERATIONS} iterations) =="
"$BUILD_DIR/image_decode_fuzz" "$ITERATIONS"
echo "== run diagnostics smoke =="
"$BUILD_DIR/diagnostics_smoke"
echo "== run crash-report smoke =="
CRASH_LOG="$BUILD_DIR/naxui-crash.log"
: > "$CRASH_LOG"
set +e
NAXUI_CRASH_LOG="$CRASH_LOG" NAXUI_BACKTRACE=0 \
    "$BUILD_DIR/diagnostics_crash" --crash >/dev/null 2>&1
CRASH_STATUS=$?
set -e
if [[ "$CRASH_STATUS" -eq 0 ]]; then
    echo "error: crash smoke exited successfully" >&2
    exit 1
fi
if ! grep -q '\[naxui\]\[fatal\] signal' "$CRASH_LOG"; then
    echo "error: crash report was not written to $CRASH_LOG" >&2
    exit 1
fi
if ! grep -q 'crash report complete' "$CRASH_LOG"; then
    echo "error: crash report was incomplete: $CRASH_LOG" >&2
    exit 1
fi
echo "crash-report-smoke: signal status=$CRASH_STATUS"
echo "== run transform arithmetic smoke =="
"$BUILD_DIR/win_transform_smoke"

echo "sanitizer checks passed"
