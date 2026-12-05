#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_require_linux_x86_64

REQUIRE_HARDWARE=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --require-hardware)
            REQUIRE_HARDWARE=1
            shift
            ;;
        *)
            echo "error: unknown argument: $1" >&2
            echo "usage: $0 [--require-hardware]" >&2
            exit 2
            ;;
    esac
done

ARTIFACT_DIR="${NAXUI_GPU_WAYLAND_ARTIFACT_DIR:-$ROOT/test-results/linux-runtime}"
BIN="${NAXUI_NATIVE_BIN:-$ROOT/native_counter}"
TMPDIR_SMOKE="$(mktemp -d "${TMPDIR:-/tmp}/naxui-gpu-wayland.XXXXXX")"
EGL_PROBE="$TMPDIR_SMOKE/egl_probe"
PROBE_LOG="$ARTIFACT_DIR/gpu-host-probe.txt"
INNER_LOG="$ARTIFACT_DIR/gpu-wayland-inner.log"

cleanup() {
    rm -rf "$TMPDIR_SMOKE"
}
trap cleanup EXIT

for tool in xvfb-run gcc; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: ${tool} is required for the GPU/Wayland harness" >&2
        exit 2
    fi
done
if [[ ! -x "$BIN" ]]; then
    bash "$ROOT/scripts/build-native.sh" \
        "$ROOT/examples/native_counter/native_counter.n" "$BIN"
fi
if ! gcc -O2 -Wall -Wextra -o "$EGL_PROBE" \
        "$ROOT/tests/smoke/egl_probe.c" -ldl >"$TMPDIR_SMOKE/egl-build.log" 2>&1; then
    cat "$TMPDIR_SMOKE/egl-build.log" >&2
    echo "error: could not build the EGL probe" >&2
    exit 2
fi

mkdir -p "$ARTIFACT_DIR"
{
    echo "gpu-host: host=$(hostname 2>/dev/null || echo unknown)"
    echo "gpu-host: kernel=$(uname -r)"
    echo "gpu-host: date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} >"$PROBE_LOG"

shopt -s nullglob
cards=(/dev/dri/card*)
render_nodes=(/dev/dri/renderD*)
shopt -u nullglob
echo "gpu-host: drm-cards=${#cards[@]} render-nodes=${#render_nodes[@]}" | tee -a "$PROBE_LOG"

if [[ -d /dev/dri ]]; then
    ls -l /dev/dri | tee -a "$PROBE_LOG"
else
    echo "gpu-host: /dev/dri is absent" | tee -a "$PROBE_LOG"
fi

for node in "${cards[@]}"; do
    name="$(basename "$node")"
    device="/sys/class/drm/${name}/device"
    driver="unknown"
    if [[ -e "$device/driver" ]]; then
        driver="$(basename "$(readlink -f "$device/driver")")"
    fi
    pci_id="$(sed -n 's/^PCI_ID=//p' "$device/uevent" 2>/dev/null || true)"
    pci_slot="$(sed -n 's/^PCI_SLOT_NAME=//p' "$device/uevent" 2>/dev/null || true)"
    printf 'gpu-host: card=%s driver=%s pci_id=%s pci_slot=%s\n' \
        "$name" "$driver" "${pci_id:-unknown}" "${pci_slot:-unknown}" \
        | tee -a "$PROBE_LOG"
done
for node in "${render_nodes[@]}"; do
    name="$(basename "$node")"
    device="/sys/class/drm/${name}/device"
    driver="unknown"
    if [[ -e "$device/driver" ]]; then
        driver="$(basename "$(readlink -f "$device/driver")")"
    fi
    printf 'gpu-host: render-node=%s driver=%s\n' "$name" "$driver" \
        | tee -a "$PROBE_LOG"
done

if compgen -G '/sys/class/seat/*' >/dev/null; then
    echo "gpu-host: seat=present" | tee -a "$PROBE_LOG"
else
    echo "gpu-host: seat=absent" | tee -a "$PROBE_LOG"
fi

egl_output="$("$EGL_PROBE" 2>&1 || true)"
printf '%s\n' "$egl_output" | tee -a "$PROBE_LOG"
egl_renderer="$(sed -n 's/^egl-probe: GL_RENDERER=//p' <<<"$egl_output" | tail -n 1)"
egl_vendor="$(sed -n 's/^egl-probe: EGL_VENDOR=//p' <<<"$egl_output" | tail -n 1)"
if [[ -z "$egl_renderer" ]]; then
    egl_renderer="unavailable"
fi
if [[ -z "$egl_vendor" ]]; then
    egl_vendor="unavailable"
fi

blockers=()
if [[ "${#render_nodes[@]}" -eq 0 ]]; then
    blockers+=("no /dev/dri/renderD* render node")
fi
for node in "${cards[@]}"; do
    name="$(basename "$node")"
    device="/sys/class/drm/${name}/device"
    driver="unknown"
    if [[ -e "$device/driver" ]]; then
        driver="$(basename "$(readlink -f "$device/driver")")"
    fi
    case "$driver" in
        bochs-drm|vgem|simpledrm)
            blockers+=("${name} uses virtual DRM driver ${driver}")
            ;;
    esac
done
if grep -Eqi 'llvmpipe|softpipe|swrast|lavapipe|software' <<<"$egl_renderer"; then
    blockers+=("EGL/glGetString renderer is software (${egl_renderer})")
fi

if [[ "${#render_nodes[@]}" -eq 0 ]]; then
    mode="blocked"
else
    mode="hardware"
fi

if [[ "$mode" == "hardware" && "$REQUIRE_HARDWARE" == 1 ]]; then
    if ! command -v weston >/dev/null 2>&1; then
        echo "error: weston is required to prove a hardware Wayland/GPU path" >&2
        exit 2
    fi
fi

gcc -O2 -Wall -Wextra -o "$TMPDIR_SMOKE/x11_capture" \
    "$ROOT/tests/smoke/x11_capture.c" -lX11 -lpng

set +e
NAXUI_GPU_HARNESS_MODE="$mode" \
NAXUI_GPU_HARNESS_REQUIRE="$REQUIRE_HARDWARE" \
NAXUI_GPU_HARNESS_BIN="$BIN" \
NAXUI_GPU_HARNESS_CAPTURE="$TMPDIR_SMOKE/x11_capture" \
NAXUI_GPU_HARNESS_TMP="$TMPDIR_SMOKE" \
NAXUI_GPU_HARNESS_ARTIFACT_DIR="$ARTIFACT_DIR" \
    xvfb-run -a -s "-screen 0 1000x800x24" \
    bash "$ROOT/tests/smoke/gpu_wayland_harness_inner.sh" \
    >"$INNER_LOG" 2>&1
inner_status=$?
set -e
cat "$INNER_LOG"

inner_renderer="$(sed -n 's/^gpu-wayland-inner: renderer=//p' "$INNER_LOG" | tail -n 1)"
inner_status_word="$(sed -n 's/^gpu-wayland-inner: status=//p' "$INNER_LOG" | tail -n 1)"
if [[ -z "$inner_renderer" ]]; then
    inner_renderer="$egl_renderer"
fi
if [[ -z "$inner_status_word" ]]; then
    if [[ "$inner_status" -ne 0 ]]; then
        inner_status_word="failed"
    else
        inner_status_word="$mode"
    fi
fi

printf 'gpu-wayland: mode=%s\n' "$mode" | tee -a "$PROBE_LOG"
printf 'gpu-wayland: egl-vendor=%s\n' "$egl_vendor" | tee -a "$PROBE_LOG"
printf 'gpu-wayland: egl-renderer=%s\n' "$egl_renderer" | tee -a "$PROBE_LOG"
printf 'gpu-wayland: native-renderer=%s\n' "$inner_renderer" | tee -a "$PROBE_LOG"
printf 'gpu-wayland: status=%s\n' "$inner_status_word" | tee -a "$PROBE_LOG"
for blocker in "${blockers[@]}"; do
    printf 'gpu-wayland: blocker=%s\n' "$blocker" | tee -a "$PROBE_LOG"
done
printf 'gpu-wayland: evidence=%s,%s\n' "$PROBE_LOG" "$INNER_LOG" \
    | tee -a "$PROBE_LOG"

if [[ "$inner_status" -ne 0 ]]; then
    exit "$inner_status"
fi
if [[ "$REQUIRE_HARDWARE" == 1 ]]; then
    if [[ "$inner_status_word" != "hardware" ]]; then
        echo "error: hardware GPU/Wayland evidence was required, got ${inner_status_word}" >&2
        exit 3
    fi
fi
exit 0
