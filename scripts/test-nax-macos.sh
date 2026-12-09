#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_init_macos_build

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
