#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-web-e2e.XXXXXX")"

cleanup() {
    rm -rf "${BIN_DIR}"
}
trap cleanup EXIT

cd "$ROOT"
bash scripts/build-web.sh examples/web_counter/web_counter.n "${BIN_DIR}/web_counter"
bash scripts/build-web.sh examples/todo/todo.n "${BIN_DIR}/todo"
bash scripts/build-web.sh tests/web_scroll/web_scroll.n "${BIN_DIR}/web_scroll"
bash scripts/build-web.sh tests/web_e2e/web_e2e.n "${BIN_DIR}/web_e2e"
bash scripts/build-web.sh tests/web_rtl_transform/web_rtl_transform.n "${BIN_DIR}/web_rtl_transform"
bash scripts/build-web.sh tests/web_layout_primitives/web_layout_primitives.n "${BIN_DIR}/web_layout_primitives"
bash scripts/build-web.sh tests/web_svg/web_svg.n "${BIN_DIR}/web_svg"
bash scripts/build-web.sh tests/web_auth/web_auth.n "${BIN_DIR}/web_auth"
bash scripts/build-web.sh tests/web_widgets/web_widgets.n "${BIN_DIR}/web_widgets"
bash scripts/build-web.sh tests/web_widgets/controls_wave1_fixture/controls_wave1_fixture.n "${BIN_DIR}/controls_wave1"
bash scripts/build-web.sh tests/web_overlays/web_overlays.n "${BIN_DIR}/web_overlays"
bash scripts/build-web.sh tests/web_color_emoji/web_color_emoji.n "${BIN_DIR}/web_color_emoji"
bash scripts/build-web.sh examples/tooltip/tooltip.n "${BIN_DIR}/tooltip"
bash scripts/build-web.sh examples/rich_text/rich_text.n "${BIN_DIR}/rich_text"
bash scripts/build-web.sh examples/rich_editor/rich_editor.n "${BIN_DIR}/rich_editor"
bash scripts/build-web.sh examples/markdown/markdown.n "${BIN_DIR}/markdown"

echo "== native iOS/Android target blocker =="
bash tests/smoke/mobile_native_blocker.sh

if [[ ! -x "${ROOT}/node_modules/.bin/playwright" ]]; then
    echo "error: Playwright is not installed; run 'npm ci' first." >&2
    exit 2
fi

NAXUI_WEB_BIN_DIR="${BIN_DIR}" "${ROOT}/node_modules/.bin/playwright" test "$@"
