#!/usr/bin/env bash
set -euo pipefail

PROBE="${NAXUI_IME_PROBE:?}"
A11Y_BIN="${NAXUI_A11Y_BIN:?}"
CTL="${NAXUI_SMOKE_CTL:?}"
TMPDIR_SMOKE="${NAXUI_SMOKE_TMP:?}"
PROBE_LOG="${TMPDIR_SMOKE}/ime-probe.log"
A11Y_LOG="${TMPDIR_SMOKE}/a11y-guest.log"
EXIT_FILE="${TMPDIR_SMOKE}/probe-exit"

cleanup() {
    if [[ -n "${PROBE_PID:-}" ]]; then
        kill "${PROBE_PID}" 2>/dev/null || true
        wait "${PROBE_PID}" 2>/dev/null || true
    fi
    if [[ -n "${A11Y_PID:-}" ]]; then
        kill "${A11Y_PID}" 2>/dev/null || true
        wait "${A11Y_PID}" 2>/dev/null || true
    fi
}
trap cleanup EXIT

NAXUI_IME_EXIT_FILE="${EXIT_FILE}" "${PROBE}" >"${PROBE_LOG}" 2>&1 &
PROBE_PID=$!
for _ in $(seq 1 300); do
    grep -Fq 'ime-probe: ready' "${PROBE_LOG}" && break
    if ! kill -0 "${PROBE_PID}" 2>/dev/null; then
        cat "${PROBE_LOG}" >&2
        echo "error: GTK IME/a11y probe exited before reporting ready" >&2
        exit 1
    fi
    sleep 0.1
done
if ! grep -Fq 'ime-probe: ready' "${PROBE_LOG}"; then
    cat "${PROBE_LOG}" >&2
    echo "error: GTK IME/a11y probe did not become ready" >&2
    exit 1
fi

a11y_json=""
for _ in $(seq 1 100); do
    if a11y_json="$("${CTL}" a11y 'NaxUI GTK IME A11y Probe' 2>/dev/null)"; then
        break
    fi
    sleep 0.1
done
if [[ -z "${a11y_json}" ]]; then
    cat "${PROBE_LOG}" >&2
    echo "error: GTK probe did not publish _NAXUI_A11Y" >&2
    exit 1
fi
for snippet in \
    '"role":"group"' \
    '"label":"NaxUI Linux runtime"' \
    '"hint":"IME and a11y smoke"' \
    '"role":"status"' \
    '"label":"你好 42"'; do
    if [[ "${a11y_json}" != *"${snippet}"* ]]; then
        echo "${a11y_json}" >&2
        echo "error: published a11y JSON is missing ${snippet}" >&2
        exit 1
    fi
done
printf 'ime-a11y: property _NAXUI_A11Y=%s\n' "${a11y_json}"
touch "${EXIT_FILE}"
for _ in $(seq 1 100); do
    if ! kill -0 "${PROBE_PID}" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if ! wait "${PROBE_PID}"; then
    cat "${PROBE_LOG}" >&2
    echo "error: GTK IME/a11y probe exited with a failure status" >&2
    exit 1
fi
PROBE_PID=""
for marker in \
    'ime-probe: preedit active=1 text=你 caret=3 bytes=3' \
    'ime-probe: preedit cleared active=0' \
    'ime-probe: commit event=4 text=你好 bytes=6'; do
    if ! grep -Fq "${marker}" "${PROBE_LOG}"; then
        cat "${PROBE_LOG}" >&2
        echo "error: missing IME marker: ${marker}" >&2
        exit 1
    fi
done

"${A11Y_BIN}" >"${A11Y_LOG}" 2>&1 &
A11Y_PID=$!
guest_json=""
for _ in $(seq 1 150); do
    if guest_json="$("${CTL}" a11y 'NaxUI A11y Runtime Probe' 2>/dev/null)"; then
        break
    fi
    sleep 0.1
done
if [[ -z "${guest_json}" ]]; then
    cat "${A11Y_LOG}" >&2
    echo "error: Nax a11y guest did not publish _NAXUI_A11Y under GTK3" >&2
    exit 1
fi
for snippet in \
    '"role":"group"' \
    '"label":"NaxUI Linux a11y"' \
    '"hint":"runtime smoke"' \
    '"role":"status"' \
    '"label":"你好 41"' \
    '"role":"textbox"' \
    '"hint":"支持中文输入"'; do
    if [[ "${guest_json}" != *"${snippet}"* ]]; then
        echo "${guest_json}" >&2
        echo "error: Nax semantic a11y property is missing ${snippet}" >&2
        exit 1
    fi
done
kill "${A11Y_PID}" 2>/dev/null || true
wait "${A11Y_PID}" 2>/dev/null || true
A11Y_PID=""

grep -E 'ime-probe: (preedit|commit|a11y)' "${PROBE_LOG}"
printf 'ime-a11y: guest _NAXUI_A11Y=%s\n' "${guest_json}"
echo "ime-a11y: gtk-signal commit/preedit=verified caret=3 commit-bytes=6"
echo "ime-a11y: x11-property _NAXUI_A11Y=verified real-input-method=not-exercised"
