#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Every target the Playwright specs load, as "<source>:<binary name>". The specs
# (tests/web/e2e/server.js) start each binary on an ephemeral port, so builds
# never share runtime state and the pool below can overlap them safely.
NAXUI_WEB_TARGETS=(
    "examples/web_counter/web_counter.n:web_counter"
    "examples/todo/todo.n:todo"
    "tests/web_scroll/web_scroll.n:web_scroll"
    "tests/web_e2e/web_e2e.n:web_e2e"
    "tests/web_events/web_events.n:web_events"
    "tests/web_rtl_transform/web_rtl_transform.n:web_rtl_transform"
    "tests/web_layout_primitives/web_layout_primitives.n:web_layout_primitives"
    "tests/web_svg/web_svg.n:web_svg"
    "tests/web_auth/web_auth.n:web_auth"
    "tests/web_widgets/web_widgets.n:web_widgets"
    "tests/web_widgets/controls_wave1_fixture/controls_wave1_fixture.n:controls_wave1"
    "tests/web_overlays/web_overlays.n:web_overlays"
    "tests/web_color_emoji/web_color_emoji.n:web_color_emoji"
    "examples/tooltip/tooltip.n:tooltip"
    "examples/rich_text/rich_text.n:rich_text"
    "examples/rich_editor/rich_editor.n:rich_editor"
    "examples/markdown/markdown.n:markdown"
)

# The pinned nax compiler has no incremental mode, so the only way to shorten the
# build phase is to overlap whole builds. Each build writes exactly one output
# binary inside BIN_DIR, which keeps concurrent builds byte-identical to serial
# ones at the same output path. A single Web target can hold ~10 GB RSS, so the
# default pool is capped by physical memory as well as CPU count; CI sets it to
# one explicitly because hosted runners are memory constrained.
naxui_web_pool_size() {
    local ncpu=4 mem_gb="" max_by_mem=2
    if command -v nproc >/dev/null 2>&1; then
        ncpu="$(nproc 2>/dev/null || printf '4')"
    elif command -v sysctl >/dev/null 2>&1; then
        ncpu="$(sysctl -n hw.ncpu 2>/dev/null || printf '4')"
    fi
    if [[ -r /proc/meminfo ]]; then
        mem_gb="$(awk '/^MemTotal:/ {printf "%d", $2 / 1024 / 1024}' /proc/meminfo)"
    elif command -v sysctl >/dev/null 2>&1; then
        mem_gb="$(sysctl -n hw.memsize 2>/dev/null |
            awk '{printf "%d", $1 / 1024 / 1024 / 1024}')"
    fi
    case "${ncpu}" in
        '' | *[!0-9]*) ncpu=4 ;;
    esac
    case "${mem_gb}" in
        '' | *[!0-9]*) max_by_mem=2 ;;
        *)
            if [[ "${mem_gb}" -lt 24 ]]; then
                max_by_mem=1
            elif [[ "${mem_gb}" -lt 40 ]]; then
                max_by_mem=2
            elif [[ "${mem_gb}" -lt 56 ]]; then
                max_by_mem=3
            else
                max_by_mem=4
            fi
            ;;
    esac
    if [[ "${ncpu}" -gt "${max_by_mem}" ]]; then ncpu="${max_by_mem}"; fi
    if [[ "${ncpu}" -gt 4 ]]; then ncpu=4; fi
    if [[ "${ncpu}" -lt 1 ]]; then ncpu=1; fi
    printf '%s' "${ncpu}"
}

POOL="${NAXUI_WEB_BUILD_POOL:-$(naxui_web_pool_size)}"
case "${POOL}" in
    '' | *[!0-9]*)
        echo "error: NAXUI_WEB_BUILD_POOL must be a positive integer, got '${POOL}'" >&2
        exit 2
        ;;
esac
if [[ "${POOL}" -lt 1 ]]; then
    echo "error: NAXUI_WEB_BUILD_POOL must be a positive integer, got '${POOL}'" >&2
    exit 2
fi

# NAXUI_WEB_BIN_DIR lets a caller (CI job, debugging session) reuse an already
# populated binary directory; the script then leaves it in place instead of
# deleting it on exit.
if [[ -n "${NAXUI_WEB_BIN_DIR:-}" ]]; then
    BIN_DIR="${NAXUI_WEB_BIN_DIR}"
    OWN_BIN_DIR=0
    mkdir -p "${BIN_DIR}"
else
    BIN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-web-e2e.XXXXXX")"
    OWN_BIN_DIR=1
fi
LOG_DIR=""

cleanup() {
    if [[ -n "${LOG_DIR}" ]]; then
        rm -rf "${LOG_DIR}"
    fi
    if [[ "${OWN_BIN_DIR}" == "1" ]]; then
        rm -rf "${BIN_DIR}"
    fi
}
trap cleanup EXIT

cd "${ROOT}"

if [[ "${NAXUI_WEB_E2E_SKIP_BUILD:-0}" == "1" ]]; then
    echo "== reusing Web binaries in ${BIN_DIR} (NAXUI_WEB_E2E_SKIP_BUILD=1) =="
else
    LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-web-e2e-logs.XXXXXX")"
    FAIL_FILE="${LOG_DIR}/failed"
    : >"${FAIL_FILE}"
    total=${#NAXUI_WEB_TARGETS[@]}
    started=0
    active=0
    start_ts=$SECONDS
    echo "== building ${total} Web targets (pool ${POOL}) =="
    for entry in "${NAXUI_WEB_TARGETS[@]}"; do
        src="${entry%%:*}"
        name="${entry##*:}"
        started=$((started + 1))
        echo "[${started}/${total}] ${name} <- ${src}"
        # Builds write only their own output binary, so a failure is recorded in
        # FAIL_FILE instead of aborting the whole pool: the remaining targets
        # keep building and every failing log is reported after the drain.
        (
            if bash "${ROOT}/scripts/build-web.sh" "${src}" "${BIN_DIR}/${name}" \
                >"${LOG_DIR}/${name}.log" 2>&1; then
                :
            else
                printf '%s\n' "${name}" >>"${FAIL_FILE}"
            fi
        ) &
        active=$((active + 1))
        if [[ "${active}" -ge "${POOL}" ]]; then
            wait
            active=0
        fi
    done
    wait
    echo "== Web build phase finished in $((SECONDS - start_ts))s =="
    if [[ -s "${FAIL_FILE}" ]]; then
        while read -r failed; do
            echo "error: build-web.sh failed for ${failed}" >&2
            cat "${LOG_DIR}/${failed}.log" >&2 || true
        done <"${FAIL_FILE}"
        exit 1
    fi
fi

echo "== native iOS/Android target blocker =="
bash tests/smoke/mobile_native_blocker.sh

if [[ ! -x "${ROOT}/node_modules/.bin/playwright" ]]; then
    echo "error: Playwright is not installed; run 'npm ci' first." >&2
    exit 2
fi

# Extra arguments are forwarded to `playwright test`, so a CI job can restrict
# the run to one browser project while still building every binary: all specs
# are shared across projects. Pass the value attached (`--project=chromium`):
# the space-separated form makes Playwright read following positional filters as
# additional project names.
NAXUI_WEB_BIN_DIR="${BIN_DIR}" "${ROOT}/node_modules/.bin/playwright" test "$@"
