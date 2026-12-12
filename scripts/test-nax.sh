#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_linux_build

cd "$ROOT"

# Every suite links the whole shared core, and the pinned Nax compiler has no
# incremental mode, so CI runs this script once per shard and names the suites
# that shard owns. With no arguments every suite runs, as documented locally.
NAX_TESTS=(
    tests/tests.n
    tests/keyboard/keyboard.n
    tests/events/events.n
    tests/rich_text/rich_text.n
    tests/markdown/markdown.n
    tests/rich_editor/rich_editor.n
    tests/alignment/alignment.n
    tests/layout_primitives/layout_primitives.n
    tests/web_layout_primitives/serializer/serializer.n
    tests/rtl_transform/rtl_transform.n
    tests/float_constants/float_constants.n
    tests/widgets/widgets.n
    tests/controls_wave1/controls_wave1.n
    tests/web_widgets/controls_wave1/controls_wave1.n
    tests/overlays/overlays.n
    tests/tooltip/tooltip.n
    tests/visuals/visuals.n
    tests/accessibility_labels/accessibility_labels.n
    tests/desktop/desktop.n
    tests/multiwindow/multiwindow.n
    tests/desktop_shell/desktop_shell.n
    tests/desktop_lifecycle/desktop_lifecycle.n
    tests/svg/svg.n
)

if [[ $# -gt 0 ]]; then
    NAX_TESTS=("$@")
fi

for path in "${NAX_TESTS[@]}"; do
    if [[ ! -f "$path" ]]; then
        echo "error: test file not found: $path" >&2
        exit 2
    fi
    echo "== $path =="
    NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test "$path"
done
