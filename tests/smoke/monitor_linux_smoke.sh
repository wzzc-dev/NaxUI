#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${NAXUI_MONITOR_PROBE:-$ROOT/build-linux/monitor_probe}"
OUTDIR="${NAXUI_MONITOR_SMOKE_OUTDIR:-$ROOT/build-linux/smoke/monitor}"

if [[ ! -x "$BIN" ]]; then
    echo "error: monitor probe not found at $BIN" >&2
    echo "       build examples/monitor_probe/monitor_probe.n first" >&2
    exit 2
fi
if ! command -v xvfb-run >/dev/null 2>&1; then
    echo "error: xvfb-run is required for the Linux monitor smoke" >&2
    exit 2
fi
if ! command -v timeout >/dev/null 2>&1; then
    echo "error: timeout is required for the Linux monitor smoke" >&2
    exit 2
fi
if [[ -z "${DISPLAY:-}" ]]; then
    exec xvfb-run -a -s "-screen 0 1280x1024x24 +extension GLX +render" \
        "$0" "$@"
fi

mkdir -p "$OUTDIR"
FAILED=0

fail() {
    echo "FAIL: $*"
    FAILED=1
}

pass() {
    echo "PASS: $*"
}

value() {
    local line="$1"
    local name="$2"
    printf '%s\n' "$line" | tr ' ' '\n' | sed -n "s/^${name}=//p" | head -1
}

first_line() {
    local pattern="$1"
    local file="$2"
    grep -F "$pattern" "$file" | head -1 || true
}

check_case() {
    local label="$1"
    local backend="$2"
    local scale_env="$3"
    local expect_count="$4"
    local expect_primary_index="$5"
    local expect_monitor_primary="$6"
    local expect_window_monitor="$7"
    local expect_scale="$8"
    local expect_physical_w="$9"
    local expect_physical_h="${10}"
    local case_dir="$OUTDIR/$label"
    mkdir -p "$case_dir"
    : >"$case_dir/app.out"
    : >"$case_dir/app.err"

    set +e
    env DISPLAY="$DISPLAY" NAXUI_NATIVE="$backend" ${scale_env:+"$scale_env"} \
        timeout 12 "$BIN" >"$case_dir/app.out" 2>"$case_dir/app.err"
    local rc=$?
    set -e
    if [[ "$rc" != "0" && "$rc" != "124" ]]; then
        fail "$label probe exit=$rc"
        cat "$case_dir/app.err" || true
        return
    fi

    local monitor_line summary
    summary="$(first_line 'monitor-probe: count=' "$case_dir/app.out")"
    monitor_line="$(first_line 'monitor-probe: monitor=' "$case_dir/app.out")"
    if [[ -z "$summary" || -z "$monitor_line" ]]; then
        fail "$label missing monitor output"
        cat "$case_dir/app.out" || true
        cat "$case_dir/app.err" || true
        return
    fi

    local count primary window_monitor window_scale
    count="$(value "$summary" count)"
    primary="$(value "$summary" primary)"
    window_monitor="$(value "$summary" window_monitor)"
    window_scale="$(value "$summary" window_scale_milli)"
    if [[ "$count" == "$expect_count" && "$primary" == "$expect_primary_index" &&
          "$window_monitor" == "$expect_window_monitor" &&
          "$window_scale" == "$expect_scale" ]]; then
        pass "$label summary count=$count primary=$primary window_monitor=$window_monitor scale=$window_scale"
    else
        fail "$label summary count=$count primary=$primary window_monitor=$window_monitor scale=$window_scale (expected $expect_count/$expect_primary_index/$expect_window_monitor/$expect_scale)"
    fi

    local width height wscale work_x work_y work_w work_h valid mprimary
    width="$(value "$monitor_line" width)"
    height="$(value "$monitor_line" height)"
    wscale="$(value "$monitor_line" scale_milli)"
    work_x="$(value "$monitor_line" work_x)"
    work_y="$(value "$monitor_line" work_y)"
    work_w="$(value "$monitor_line" work_width)"
    work_h="$(value "$monitor_line" work_height)"
    valid="$(value "$monitor_line" valid)"
    mprimary="$(value "$monitor_line" primary)"
    if [[ "$valid" == "1" && "$mprimary" == "$expect_monitor_primary" ]]; then
        pass "$label monitor valid=1 primary=$mprimary"
    else
        fail "$label monitor valid=$valid primary=$mprimary"
    fi
    if [[ "$wscale" == "$expect_scale" ]]; then
        pass "$label scale_milli=$wscale"
    else
        fail "$label scale_milli=$wscale (expected $expect_scale)"
    fi
    local logical_w=$((width * wscale / 1000))
    local logical_h=$((height * wscale / 1000))
    if [[ "$logical_w" == "$expect_physical_w" && "$logical_h" == "$expect_physical_h" ]]; then
        pass "$label physical=$logical_w x $logical_h logical=$width x $height"
    else
        fail "$label physical=$logical_w x $logical_h (expected $expect_physical_w x $expect_physical_h)"
    fi
    if (( work_x >= 0 && work_y >= 0 &&
          work_x + work_w <= width && work_y + work_h <= height )); then
        pass "$label workarea=$work_x,$work_y ${work_w}x${work_h}"
    else
        fail "$label workarea=$work_x,$work_y ${work_w}x${work_h} outside ${width}x${height}"
    fi
}

check_case gtk-1x gtk "" 1 0 1 0 1000 1280 1024
check_case gtk-2x gtk "GDK_SCALE=2" 1 0 1 0 2000 1280 1024
check_case x11-1x x11 "" 1 0 1 0 1000 1280 1024

if [[ "$FAILED" != "0" ]]; then
    echo "monitor-smoke: status=fail"
    exit 1
fi
echo "monitor-smoke: status=pass evidence=$OUTDIR"
