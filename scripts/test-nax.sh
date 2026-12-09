#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_linux_build

cd "$ROOT"
echo "== tests/tests.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/tests.n
echo "== tests/rich_text/rich_text.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/rich_text/rich_text.n
echo "== tests/markdown/markdown.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/markdown/markdown.n
echo "== tests/rich_editor/rich_editor.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/rich_editor/rich_editor.n
echo "== tests/alignment/alignment.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/alignment/alignment.n
echo "== tests/layout_primitives/layout_primitives.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/layout_primitives/layout_primitives.n
echo "== tests/web_layout_primitives/serializer/serializer.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/web_layout_primitives/serializer/serializer.n
echo "== tests/rtl_transform/rtl_transform.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/rtl_transform/rtl_transform.n
echo "== tests/widgets/widgets.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/widgets/widgets.n
echo "== tests/controls_wave1/controls_wave1.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/controls_wave1/controls_wave1.n
echo "== tests/web_widgets/controls_wave1/controls_wave1.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/web_widgets/controls_wave1/controls_wave1.n
echo "== tests/overlays/overlays.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/overlays/overlays.n
echo "== tests/tooltip/tooltip.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/tooltip/tooltip.n
echo "== tests/visuals/visuals.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/visuals/visuals.n
echo "== tests/accessibility_labels/accessibility_labels.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/accessibility_labels/accessibility_labels.n
echo "== tests/desktop/desktop.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/desktop/desktop.n
echo "== tests/multiwindow/multiwindow.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/multiwindow/multiwindow.n
echo "== tests/desktop_shell/desktop_shell.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/desktop_shell/desktop_shell.n
echo "== tests/desktop_lifecycle/desktop_lifecycle.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/desktop_lifecycle/desktop_lifecycle.n
echo "== tests/svg/svg.n =="
NAX_ROOT="$NAX_ROOT" "$NAX_BIN" test tests/svg/svg.n
