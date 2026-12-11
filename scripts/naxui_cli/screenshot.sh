#!/usr/bin/env bash

# `naxui-cli screenshot` renders a project to a PNG through the app's offscreen
# renderer (`native.snapshot_main`), so it works over SSH and in CI where no
# window can be opened. `naxui-cli agent screenshot` reuses this implementation
# and only changes the envelope shape.

naxui_cli_screenshot_help() {
    cat <<'EOF'
Usage:
  naxui-cli screenshot [project] [options]

Render a project to a PNG without opening a window, so it works over SSH and in
CI. The app's main must call native.snapshot_main(view, default_width,
default_height) so that --snapshot/--width/--height are honoured.

Options:
  --out <path>          PNG destination (default: naxui-screenshot.png)
  --width <px>          Offscreen width (default: the app's window width)
  --height <px>         Offscreen height (default: the app's window height)
  --baseline <png>      Compare the render against a baseline image
  --max-diff-pixels N   Differing pixels tolerated by --baseline (default: 0)
  --project <dir>       Project root (default: current directory)
  --entry <file>        Entry source (default: main.n)
  --no-build            Reuse the binary in .naxui/build/ instead of building
  --timeout <seconds>   Render timeout (default: $NAXUI_APP_TIMEOUT, else 30)
  --json                Print a JSON envelope instead of a human summary
  --help                Show this help

Exit status is 0 on success, 1 when the render or the baseline check fails, and
2 when the build fails. A relative --out is resolved against the current
directory, not the project.
EOF
}

naxui_cli_screenshot_abs() {
    local path="$1"
    local base="$2"
    if [[ "$path" == /* ]]; then
        printf '%s\n' "$path"
    else
        printf '%s/%s\n' "$base" "$path"
    fi
}

naxui_cli_screenshot_tool() {
    printf '%s\n' "${NAXUI_CLI_SCREENSHOT_TOOL:-screenshot}"
}

naxui_cli_screenshot_fail() {
    local code="$1"
    local message="$2"
    local hint="$3"
    local status="$4"
    if [[ "${NAXUI_CLI_SCREENSHOT_JSON:-0}" == "1" ]]; then
        naxui_cli_agent_error_envelope "$(naxui_cli_screenshot_tool)" "$code" "$message" "$hint"
    else
        naxui_cli_error "$message"
        [[ -n "$hint" ]] && naxui_cli_error "hint: $hint"
    fi
    exit "$status"
}

naxui_cli_screenshot_ok() {
    local report="$1"
    if [[ "${NAXUI_CLI_SCREENSHOT_JSON:-0}" == "1" ]]; then
        naxui_cli_agent_envelope "$(naxui_cli_screenshot_tool)" true "$report"
    fi
}

naxui_cli_screenshot_pixel_diff() {
    local left="$1"
    local right="$2"
    local output status=0

    command -v python3 >/dev/null 2>&1 || return 1
    output="$(python3 "$NAXUI_CLI_ROOT/scripts/naxui_cli/png_diff.py" "$left" "$right" 2>/dev/null)" || status=$?
    if [[ "$status" -ne 0 ]]; then
        return 1
    fi
    case "$output" in
        '{"status": "ok"'*) printf '%s\n' "$output" ;;
        '{"status": "size-mismatch"'*) printf '%s\n' "$output" ;;
        *) return 1 ;;
    esac
}

naxui_cli_screenshot_json_field() {
    local json="$1"
    local field="$2"
    printf '%s\n' "$json" | sed -n "s/.*\"$field\": \([0-9][0-9]*\).*/\1/p"
}

naxui_cli_screenshot_json_string() {
    local json="$1"
    local field="$2"
    printf '%s\n' "$json" | sed -n "s/.*\"$field\": \"\([^\"]*\)\".*/\1/p"
}

naxui_cli_screenshot_png_ok() {
    local path="$1"
    local signature
    [[ -s "$path" ]] || return 1
    signature="$(od -An -tx1 -N8 "$path" 2>/dev/null | tr -d '[:space:]')"
    [[ "$signature" == "89504e470d0a1a0a" ]]
}

# Print "<width> <height>" from the PNG IHDR, which is the only authoritative
# pixel size: --width/--height are requests and the backend may clamp them.
naxui_cli_screenshot_png_size() {
    local path="$1"
    local hex
    hex="$(od -An -tx1 -j16 -N8 "$path" 2>/dev/null | tr -d '[:space:]')"
    [[ ${#hex} -eq 16 ]] || return 1
    printf '%s %s\n' "$((16#${hex:0:8}))" "$((16#${hex:8:8}))"
}

naxui_cli_cmd_screenshot() {
    local project_arg="$PWD"
    local out="naxui-screenshot.png"
    local width=""
    local height=""
    local baseline=""
    local max_diff="0"
    local entry="main.n"
    local no_build=0
    local timeout_s
    timeout_s="$(naxui_cli_app_timeout)"
    local json="${NAXUI_CLI_SCREENSHOT_JSON:-0}"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help|-h)
                naxui_cli_screenshot_help
                return 0
                ;;
            --json) json=1; shift ;;
            --no-build) no_build=1; shift ;;
            --out)
                [[ $# -ge 2 ]] || naxui_cli_die "--out requires a path"
                out="$2"; shift 2 ;;
            --out=*) out="${1#*=}"; shift ;;
            --width)
                [[ $# -ge 2 ]] || naxui_cli_die "--width requires a number"
                width="$2"; shift 2 ;;
            --width=*) width="${1#*=}"; shift ;;
            --height)
                [[ $# -ge 2 ]] || naxui_cli_die "--height requires a number"
                height="$2"; shift 2 ;;
            --height=*) height="${1#*=}"; shift ;;
            --baseline)
                [[ $# -ge 2 ]] || naxui_cli_die "--baseline requires a path"
                baseline="$2"; shift 2 ;;
            --baseline=*) baseline="${1#*=}"; shift ;;
            --max-diff-pixels)
                [[ $# -ge 2 ]] || naxui_cli_die "--max-diff-pixels requires a number"
                max_diff="$2"; shift 2 ;;
            --max-diff-pixels=*) max_diff="${1#*=}"; shift ;;
            --project)
                [[ $# -ge 2 ]] || naxui_cli_die "--project requires a directory"
                project_arg="$2"; shift 2 ;;
            --project=*) project_arg="${1#*=}"; shift ;;
            --entry)
                [[ $# -ge 2 ]] || naxui_cli_die "--entry requires a file"
                entry="$2"; shift 2 ;;
            --entry=*) entry="${1#*=}"; shift ;;
            --timeout)
                [[ $# -ge 2 ]] || naxui_cli_die "--timeout requires a number"
                timeout_s="$2"; shift 2 ;;
            --timeout=*) timeout_s="${1#*=}"; shift ;;
            -*)
                naxui_cli_die "unknown option for screenshot: $1"
                ;;
            *)
                project_arg="$1"
                shift
                ;;
        esac
    done

    [[ "$timeout_s" =~ ^[0-9]+$ ]] || naxui_cli_die "--timeout must be a positive integer"
    [[ "$timeout_s" -gt 0 ]] || naxui_cli_die "--timeout must be greater than zero"
    [[ "$max_diff" =~ ^[0-9]+$ ]] || naxui_cli_die "--max-diff-pixels must be a positive integer or 0"
    if [[ -n "$width" && ! "$width" =~ ^[0-9]+$ ]]; then
        naxui_cli_die "--width must be a positive integer"
    fi
    if [[ -n "$height" && ! "$height" =~ ^[0-9]+$ ]]; then
        naxui_cli_die "--height must be a positive integer"
    fi

    if [[ "$json" == "1" ]]; then
        NAXUI_CLI_SCREENSHOT_JSON=1
        export NAXUI_CLI_SCREENSHOT_JSON
    fi

    local project
    project="$(naxui_cli_resolve_project "$project_arg")"

    local binary
    if ! binary="$(naxui_cli_project_build "$project" "$entry" "$no_build")"; then
        naxui_cli_screenshot_fail "build-failed" \
            "could not build $project" \
            "run 'naxui-cli doctor --project $project' and retry" 2
    fi

    out="$(naxui_cli_screenshot_abs "$out" "$PWD")"
    mkdir -p "$(dirname "$out")" || \
        naxui_cli_screenshot_fail "output-failed" "cannot create $(dirname "$out")" "" 2

    # Render in a scratch directory and move the PNG into place, so a stale file
    # from an earlier run can never be mistaken for a fresh render.
    local scratch render log
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/naxui-screenshot.XXXXXX")" || \
        naxui_cli_screenshot_fail "output-failed" "cannot create a scratch directory" "" 2
    render="$scratch/frame.png"
    log="$scratch/app.log"

    local -a args=("--snapshot" "$render")
    [[ -n "$width" ]] && args+=("--width" "$width")
    [[ -n "$height" ]] && args+=("--height" "$height")

    local started_at status=0
    started_at="$(naxui_cli_now_ms)"
    (
        cd "$project" || exit 2
        naxui_cli_run_timed "$timeout_s" "$log" "$binary" "${args[@]}"
    ) || status=$?
    local duration_ms=$(($(naxui_cli_now_ms) - started_at))
    local output
    output="$(cat "$log" 2>/dev/null || true)"

    if [[ "$status" -eq 124 ]]; then
        rm -rf -- "$scratch"
        naxui_cli_screenshot_fail "snapshot-timeout" \
            "the app did not finish rendering within ${timeout_s}s: $binary" \
            "call native.snapshot_main(view, width, height) in main so --snapshot renders offscreen" 1
    fi
    if [[ "$status" -ne 0 ]]; then
        rm -rf -- "$scratch"
        naxui_cli_screenshot_fail "snapshot-failed" \
            "the app exited $status while rendering: $output" \
            "call native.snapshot_main(view, width, height) in main so --snapshot renders offscreen" 1
    fi
    if ! naxui_cli_screenshot_png_ok "$render"; then
        rm -rf -- "$scratch"
        naxui_cli_screenshot_fail "snapshot-missing" \
            "the render did not write a PNG for $out" \
            "call native.snapshot_main(view, width, height) in main so --snapshot renders offscreen" 1
    fi
    mv -f "$render" "$out" || {
        rm -rf -- "$scratch"
        naxui_cli_screenshot_fail "output-failed" "cannot write $out" "" 2
    }
    rm -rf -- "$scratch"

    local bytes render_width="" render_height="" png_size
    bytes="$(wc -c <"$out" | tr -d '[:space:]')"
    if png_size="$(naxui_cli_screenshot_png_size "$out")"; then
        render_width="${png_size% *}"
        render_height="${png_size#* }"
    fi
    [[ -n "$render_width" ]] || render_width="$(printf '%s\n' "$output" | sed -n 's/.*(\([0-9][0-9]*\)x\([0-9][0-9]*\)).*/\1/p' | tail -n 1)"
    [[ -n "$render_height" ]] || render_height="$(printf '%s\n' "$output" | sed -n 's/.*(\([0-9][0-9]*\)x\([0-9][0-9]*\)).*/\2/p' | tail -n 1)"
    [[ -n "$render_width" ]] || render_width="${width:-0}"
    [[ -n "$render_height" ]] || render_height="${height:-0}"

    local baseline_json="" baseline_method="" baseline_diff=""
    if [[ -n "$baseline" ]]; then
        baseline="$(naxui_cli_screenshot_abs "$baseline" "$PWD")"
        [[ -s "$baseline" ]] || naxui_cli_screenshot_fail "baseline-missing" \
            "baseline image does not exist: $baseline" \
            "record one with 'naxui-cli screenshot --out $baseline' and commit it" 1

        local diff_json method="pixels" diff_pixels=-1 match=false
        if diff_json="$(naxui_cli_screenshot_pixel_diff "$baseline" "$out")"; then
            local diff_status diff_total
            diff_status="$(naxui_cli_screenshot_json_string "$diff_json" status)"
            if [[ "$diff_status" == "size-mismatch" ]]; then
                naxui_cli_screenshot_fail "baseline-size-mismatch" \
                    "the render is $(naxui_cli_screenshot_json_field "$diff_json" rightWidth)x$(naxui_cli_screenshot_json_field "$diff_json" rightHeight) but the baseline is $(naxui_cli_screenshot_json_field "$diff_json" leftWidth)x$(naxui_cli_screenshot_json_field "$diff_json" leftHeight)" \
                    "render at the baseline size, or re-record the baseline" 1
            fi
            diff_pixels="$(naxui_cli_screenshot_json_field "$diff_json" diffPixels)"
            diff_total="$(printf '%s\n' "$diff_json" | sed -n 's/.*"totalPixels": \([0-9][0-9]*\).*/\1/p')"
            if [[ "$diff_pixels" -le "$max_diff" ]]; then
                match=true
            fi
            baseline_json="{\"path\":$(naxui_cli_agent_json_string "$baseline"),\"match\":$match,\"diffPixels\":$diff_pixels,\"totalPixels\":$diff_total,\"maxDiffPixels\":$max_diff,\"method\":\"$method\"}"
        else
            method="bytes"
            # Without Pillow the diff helper cannot report a size mismatch, but
            # the PNG header still can: a render at another size is a distinct
            # failure from an inexact pixel match.
            local base_size base_width="" base_height=""
            if base_size="$(naxui_cli_screenshot_png_size "$baseline")"; then
                base_width="${base_size% *}"
                base_height="${base_size#* }"
            fi
            if [[ -n "$base_width" && -n "$render_width" && -n "$render_height" ]] &&
               [[ "$base_width" != "$render_width" || "$base_height" != "$render_height" ]]; then
                naxui_cli_screenshot_fail "baseline-size-mismatch" \
                    "the render is ${render_width}x${render_height} but the baseline is ${base_width}x${base_height}" \
                    "render at the baseline size, or re-record the baseline" 1
            fi
            if cmp -s "$baseline" "$out"; then
                diff_pixels=0
                match=true
            fi
            baseline_json="{\"path\":$(naxui_cli_agent_json_string "$baseline"),\"match\":$match,\"diffPixels\":$diff_pixels,\"maxDiffPixels\":$max_diff,\"method\":\"$method\"}"
        fi
        baseline_method="$method"
        baseline_diff="$diff_pixels"
        if [[ "$match" != true ]]; then
            local detail
            if [[ "$method" == "pixels" ]]; then
                detail="$diff_pixels differing pixels exceed --max-diff-pixels $max_diff"
            else
                detail="the render differs from the baseline (pixel counting needs python3 with Pillow)"
            fi
            naxui_cli_screenshot_fail "baseline-mismatch" "$detail" \
                "inspect $out against $baseline, or update the baseline once the change is intended" 1
        fi
    fi

    local report
    report="{\"project\":$(naxui_cli_agent_json_string "$project"),\"binary\":$(naxui_cli_agent_json_string "$binary"),\"artifact\":{\"path\":$(naxui_cli_agent_json_string "$out"),\"bytes\":$bytes,\"width\":${render_width:-0},\"height\":${render_height:-0}},\"durationMs\":$duration_ms"
    if [[ -n "$baseline_json" ]]; then
        report="$report,\"baseline\":$baseline_json"
    fi
    report="$report}"

    naxui_cli_screenshot_ok "$report"
    if [[ "$json" != "1" ]]; then
        naxui_cli_info "screenshot: wrote $out (${render_width}x${render_height}, ${bytes} bytes) in ${duration_ms}ms"
        if [[ -n "$baseline_json" ]]; then
            naxui_cli_info "screenshot: baseline match ($baseline_method, $baseline_diff differing pixels)"
        fi
    fi
    return 0
}
