#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_macos_build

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
    tests/fuzz/fuzz.n
)

if [[ $# -gt 0 ]]; then
    NAX_TESTS=("$@")
fi

for path in "${NAX_TESTS[@]}"; do
    if [[ ! -f "$path" ]]; then
        echo "error: test file not found: $path" >&2
        exit 2
    fi
    naxui_run_nax_test_suite "$path"
done


if [[ "${NAXUI_MACOS_AQUA_SMOKE:-0}" == "1" ]]; then
    smoke_bin="${NAXUI_SMOKE_BIN:-$ROOT/build-macos/form_widgets_smoke}"
    if [[ -z "${NAXUI_SMOKE_BIN:-}" ]]; then
        echo "== build examples/form_widgets/form_widgets.n for Aqua smoke =="
        NAX_ROOT="$NAX_ROOT" \
            NAXUI_MACOS_SMOKE_OUTPUT="$smoke_bin" \
            "$ROOT/scripts/build-native-macos.sh" \
            "$ROOT/examples/form_widgets/form_widgets.n" \
            "$ROOT/build-macos/form_widgets"
    fi
    echo "== real Aqua form widgets smoke =="
    NAX_ROOT="$NAX_ROOT" NAXUI_SMOKE_BIN="$smoke_bin" \
        "$ROOT/tests/smoke/form_widgets_macos_smoke.sh"

    svg_smoke_bin="${NAXUI_SVG_SMOKE_BIN:-$ROOT/build-macos/svg_smoke}"
    if [[ -z "${NAXUI_SVG_SMOKE_BIN:-}" ]]; then
        echo "== build examples/svg/svg.n for Aqua smoke =="
        NAX_ROOT="$NAX_ROOT" \
            NAXUI_MACOS_SMOKE_OUTPUT="$svg_smoke_bin" \
            "$ROOT/scripts/build-native-macos.sh" \
            "$ROOT/examples/svg/svg.n" \
            "$ROOT/build-macos/svg"
    fi
    echo "== real Aqua SVG smoke =="
    NAX_ROOT="$NAX_ROOT" NAXUI_SMOKE_BIN="$svg_smoke_bin" \
        "$ROOT/tests/smoke/svg_macos_smoke.sh"

    scroll_smoke_bin="${NAXUI_SCROLL_SMOKE_BIN:-$ROOT/build-macos/scroll_interaction_smoke}"
    if [[ -z "${NAXUI_SCROLL_SMOKE_BIN:-}" ]]; then
        echo "== build examples/scroll_interaction/scroll_interaction.n for Aqua smoke =="
        NAX_ROOT="$NAX_ROOT" \
            NAXUI_MACOS_SMOKE_OUTPUT="$scroll_smoke_bin" \
            "$ROOT/scripts/build-native-macos.sh" \
            "$ROOT/examples/scroll_interaction/scroll_interaction.n" \
            "$ROOT/build-macos/scroll_interaction"
    fi
    echo "== real Aqua scroll interaction smoke =="
    NAX_ROOT="$NAX_ROOT" NAXUI_SMOKE_BIN="$scroll_smoke_bin" \
        "$ROOT/tests/smoke/scroll_interaction_macos_smoke.sh"

    overlays_smoke_bin="${NAXUI_OVERLAYS_SMOKE_BIN:-$ROOT/build-macos/overlays_smoke}"
    if [[ -z "${NAXUI_OVERLAYS_SMOKE_BIN:-}" ]]; then
        echo "== build examples/overlays/overlays.n for Aqua smoke =="
        NAX_ROOT="$NAX_ROOT" \
            NAXUI_MACOS_SMOKE_OUTPUT="$overlays_smoke_bin" \
            "$ROOT/scripts/build-native-macos.sh" \
            "$ROOT/examples/overlays/overlays.n" \
            "$ROOT/build-macos/overlays"
    fi
    echo "== real Aqua overlays smoke =="
    NAX_ROOT="$NAX_ROOT" NAXUI_SMOKE_BIN="$overlays_smoke_bin" \
        "$ROOT/tests/smoke/overlays_macos_smoke.sh"

    rich_editor_smoke_bin="${NAXUI_RICH_EDITOR_SMOKE_BIN:-$ROOT/build-macos/rich_editor_smoke}"
    if [[ -z "${NAXUI_RICH_EDITOR_SMOKE_BIN:-}" ]]; then
        echo "== build examples/rich_editor/native.n for Aqua smoke =="
        NAX_ROOT="$NAX_ROOT" \
            NAXUI_MACOS_SMOKE_OUTPUT="$rich_editor_smoke_bin" \
            "$ROOT/scripts/build-native-macos.sh" \
            "$ROOT/examples/rich_editor/native.n" \
            "$ROOT/build-macos/rich_editor"
    fi
    echo "== real Aqua rich editor smoke =="
    NAX_ROOT="$NAX_ROOT" NAXUI_SMOKE_BIN="$rich_editor_smoke_bin" \
        "$ROOT/tests/smoke/rich_editor_macos_smoke.sh"

    markdown_smoke_bin="${NAXUI_MARKDOWN_SMOKE_BIN:-$ROOT/build-macos/markdown_smoke}"
    if [[ -z "${NAXUI_MARKDOWN_SMOKE_BIN:-}" ]]; then
        echo "== build examples/markdown/native.n for Aqua smoke =="
        NAX_ROOT="$NAX_ROOT" \
            NAXUI_MACOS_SMOKE_OUTPUT="$markdown_smoke_bin" \
            "$ROOT/scripts/build-native-macos.sh" \
            "$ROOT/examples/markdown/native.n" \
            "$ROOT/build-macos/markdown"
    fi
    echo "== real Aqua Markdown display smoke =="
    NAX_ROOT="$NAX_ROOT" NAXUI_SMOKE_BIN="$markdown_smoke_bin" \
        "$ROOT/tests/smoke/markdown_macos_smoke.sh"

    controls_smoke_bin="${NAXUI_CONTROLS_SMOKE_BIN:-$ROOT/build-macos/controls_wave1_smoke}"
    if [[ -z "${NAXUI_CONTROLS_SMOKE_BIN:-}" ]]; then
        echo "== build examples/controls_wave1/controls_wave1.n for Aqua smoke =="
        NAX_ROOT="$NAX_ROOT" \
            NAXUI_MACOS_SMOKE_OUTPUT="$controls_smoke_bin" \
            "$ROOT/scripts/build-native-macos.sh" \
            "$ROOT/examples/controls_wave1/controls_wave1.n" \
            "$ROOT/build-macos/controls_wave1"
    fi
    echo "== real Aqua controls wave 1 smoke =="
    NAX_ROOT="$NAX_ROOT" NAXUI_SMOKE_BIN="$controls_smoke_bin" \
        "$ROOT/tests/smoke/controls_wave1_macos_smoke.sh"

    lifecycle_app="${NAXUI_LIFECYCLE_APP:-$ROOT/dist/NaxUIDesktopLifecycleSmoke.app}"
    lifecycle_bin="${NAXUI_LIFECYCLE_RAW_BIN:-$ROOT/build-macos/desktop_lifecycle_smoke}"
    echo "== real Aqua desktop lifecycle smoke =="
    NAX_ROOT="$NAX_ROOT" \
        NAX_BIN="$NAX_BIN" \
        NAXUI_LIFECYCLE_APP="$lifecycle_app" \
        NAXUI_LIFECYCLE_RAW_BIN="$lifecycle_bin" \
        "$ROOT/tests/smoke/desktop_lifecycle_macos_smoke.sh"

    rtl_transform_smoke_bin="${NAXUI_RTL_TRANSFORM_SMOKE_BIN:-$ROOT/build-macos/rtl_transform_smoke}"
    if [[ -z "${NAXUI_RTL_TRANSFORM_SMOKE_BIN:-}" ]]; then
        echo "== build examples/rtl_transform/rtl_transform.n for Aqua smoke =="
        NAX_ROOT="$NAX_ROOT" \
            NAXUI_MACOS_SMOKE_OUTPUT="$rtl_transform_smoke_bin" \
            "$ROOT/scripts/build-native-macos.sh" \
            "$ROOT/examples/rtl_transform/rtl_transform.n" \
            "$ROOT/build-macos/rtl_transform"
    fi
    echo "== real Aqua RTL/transform/transition smoke =="
    NAX_ROOT="$NAX_ROOT" \
        NAXUI_RTL_TRANSFORM_SMOKE_BIN="$rtl_transform_smoke_bin" \
        "$ROOT/tests/smoke/rtl_transform_macos_smoke.sh"
fi
