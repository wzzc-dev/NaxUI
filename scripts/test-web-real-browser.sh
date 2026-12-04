#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BROWSER="${1:-}"

if [[ "${BROWSER}" != "safari" && "${BROWSER}" != "firefox" ]]; then
    echo "usage: $0 <safari|firefox>" >&2
    exit 2
fi
if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: the real Safari/Firefox smoke is macOS-only." >&2
    exit 2
fi

BIN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-web-real.XXXXXX")"
cleanup() {
    rm -rf "${BIN_DIR}"
}
trap cleanup EXIT

cd "$ROOT"
bash scripts/build-web.sh examples/web_counter/web_counter.n "${BIN_DIR}/web_counter"
bash scripts/build-web.sh examples/todo/todo.n "${BIN_DIR}/todo"
bash scripts/build-web.sh tests/web_e2e/web_e2e.n "${BIN_DIR}/web_e2e"

NAXUI_WEB_BIN_DIR="${BIN_DIR}" node tests/web/webdriver/real-browser-smoke.mjs "${BROWSER}"
