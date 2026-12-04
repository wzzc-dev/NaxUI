#!/usr/bin/env bash
set -euo pipefail

BIN="${NAXUI_SMOKE_BIN:?}"
TITLE="${NAXUI_SMOKE_TITLE:?}"
INITIAL_GEOMETRY="${NAXUI_SMOKE_INITIAL_GEOMETRY:?}"
RESIZED_GEOMETRY="${NAXUI_SMOKE_RESIZED_GEOMETRY:?}"
CTL="${NAXUI_SMOKE_CTL:?}"
TMPDIR_SMOKE="${NAXUI_SMOKE_TMP:?}"
LOG="${TMPDIR_SMOKE}/native.log"

NAXUI_GL_DEBUG=1 "${BIN}" >"${LOG}" 2>&1 &
APP_PID=$!
cleanup() {
    kill "${APP_PID}" 2>/dev/null || true
    wait "${APP_PID}" 2>/dev/null || true
}
trap cleanup EXIT

WINDOW=""
for _ in $(seq 1 80); do
    if WINDOW="$("${CTL}" find "${TITLE}" 2>/dev/null)"; then
        break
    fi
    sleep 0.1
done
if [[ -z "${WINDOW}" ]]; then
    echo "error: native window '${TITLE}' did not appear" >&2
    cat "${LOG}" >&2
    exit 1
fi

wait_for_frame() {
    local output
    for _ in $(seq 1 100); do
        if output="$("${CTL}" colors "${WINDOW}" 2>/dev/null)"; then
            printf '%s\n' "${output}"
            return 0
        fi
        sleep 0.1
    done
    echo "error: framebuffer did not become non-empty" >&2
    cat "${LOG}" >&2
    return 1
}

before_geometry="$("${CTL}" geometry "${WINDOW}")"
before_colors="$(wait_for_frame)"
if [[ "${before_geometry}" != "${INITIAL_GEOMETRY}" ]]; then
    echo "error: initial geometry ${before_geometry}, expected ${INITIAL_GEOMETRY}" >&2
    exit 1
fi

"${CTL}" resize "${WINDOW}" 560 360
for _ in $(seq 1 50); do
    if [[ "$("${CTL}" geometry "${WINDOW}")" == "${RESIZED_GEOMETRY}" ]]; then
        break
    fi
    sleep 0.1
done
after_geometry="$("${CTL}" geometry "${WINDOW}")"
after_colors="$(wait_for_frame)"
if [[ "${after_geometry}" != "${RESIZED_GEOMETRY}" ]]; then
    echo "error: resized geometry ${after_geometry}, expected ${RESIZED_GEOMETRY}" >&2
    exit 1
fi

"${CTL}" cycle "${WINDOW}"
sleep 0.2
expose_colors="$(wait_for_frame)"

if ! grep -q "GTK3 + GtkGLArea window backend" "${LOG}"; then
    echo "error: GTK3 backend did not initialize" >&2
    cat "${LOG}" >&2
    exit 1
fi
if ! grep -q "GL_VERSION=" "${LOG}"; then
    echo "error: GL debug information was not emitted" >&2
    cat "${LOG}" >&2
    exit 1
fi
if grep -qE "shader (compilation|program link) failed" "${LOG}"; then
    echo "error: GL shader compilation failed" >&2
    cat "${LOG}" >&2
    exit 1
fi

before_count="$(sed -n 's/^colors=\([0-9][0-9]*\).*/\1/p' <<<"${before_colors}")"
after_count="$(sed -n 's/^colors=\([0-9][0-9]*\).*/\1/p' <<<"${after_colors}")"
expose_count="$(sed -n 's/^colors=\([0-9][0-9]*\).*/\1/p' <<<"${expose_colors}")"
for count in "${before_count}" "${after_count}" "${expose_count}"; do
    if [[ -z "${count}" || "${count}" -lt 10 ]]; then
        echo "error: framebuffer was empty or flat: ${before_colors} / ${after_colors} / ${expose_colors}" >&2
        exit 1
    fi
done

grep -E "GTK3 \\+ GtkGLArea|GL_VERSION=" "${LOG}"
echo "native-smoke initial=${before_geometry} ${before_colors}"
echo "native-smoke resized=${after_geometry} ${after_colors}"
echo "native-smoke expose=${expose_colors} (non-empty framebuffer)"
