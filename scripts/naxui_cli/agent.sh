#!/usr/bin/env bash

# Agent-facing commands. Every verb prints a single JSON envelope on stdout so a
# client can parse one shape for success and failure:
#   {"schemaVersion":1,"ok":true,"tool":"agent inspect","report":{...},
#    "diagnostics":[],"error":{...}}
# Human output is only used when --json is absent.

NAXUI_CLI_AGENT_SCHEMA_VERSION=1

naxui_cli_agent_help() {
    cat <<'EOF'
Usage:
  naxui-cli agent <command> [options]

Commands:
  capabilities   List agent commands, options, and the report schema
  inspect        Project and toolchain facts, without building
  describe       Build, then print the laid-out box tree
  validate       Build, then run the app's responsive layout check
  screenshot     Build, then render an offscreen PNG
  test           Run the project test suite

Options:
  --project <dir>     Project root (default: current directory)
  --json              Emit the JSON envelope (always on for agent commands)
  --width <px>        Render/describe width override
  --height <px>       Render/describe height override
  --out <path>        Screenshot destination
  --baseline <png>    Compare against a baseline image
  --max-diff-pixels N Tolerance for --baseline
  --entry <file>      Entry source (default: main.n)
  --no-build          Reuse the existing binary
  --help              Show this help

Every command exits 0 on success and 1 or 2 on failure. A failure envelope
carries error.code, error.message, and error.hint.
EOF
}

naxui_cli_agent_json_string() {
    local value="$1"
    printf '"%s"' "$(naxui_cli_json_escape "$value")"
}

# naxui_cli_agent_envelope <tool> <ok> <report-json-or-empty> [diagnostic...]
naxui_cli_agent_envelope() {
    local tool="$1"
    local ok="$2"
    local report="$3"
    shift 3
    local diagnostics="" item="" sep=""
    for item in "$@"; do
        diagnostics="$diagnostics$sep$item"
        sep=","
    done
    local body="{\"schemaVersion\":$NAXUI_CLI_AGENT_SCHEMA_VERSION"
    body="$body,\"ok\":$ok"
    body="$body,\"tool\":$(naxui_cli_agent_json_string "$tool")"
    if [[ -n "$report" ]]; then
        body="$body,\"report\":$report"
    fi
    body="$body,\"diagnostics\":[$diagnostics]"
    printf '%s}\n' "$body"
}

naxui_cli_agent_error_envelope() {
    local tool="$1"
    local code="$2"
    local message="$3"
    local hint="$4"
    printf '{"schemaVersion":%s,"ok":false,"tool":%s,"diagnostics":[],"error":{"code":%s,"message":%s,"hint":%s}}\n' \
        "$NAXUI_CLI_AGENT_SCHEMA_VERSION" \
        "$(naxui_cli_agent_json_string "$tool")" \
        "$(naxui_cli_agent_json_string "$code")" \
        "$(naxui_cli_agent_json_string "$message")" \
        "$(naxui_cli_agent_json_string "$hint")"
}

naxui_cli_agent_diagnostic() {
    local level="$1"
    local message="$2"
    printf '{"level":%s,"message":%s}' \
        "$(naxui_cli_agent_json_string "$level")" \
        "$(naxui_cli_agent_json_string "$message")"
}

naxui_cli_agent_fail() {
    local tool="$1"
    local code="$2"
    local message="$3"
    local hint="$4"
    naxui_cli_agent_error_envelope "$tool" "$code" "$message" "$hint"
    exit 2
}

# The project path helpers (naxui_cli_project_binary/entry/stale) and the
# reuse-or-build step live in common.sh, so screenshot and agent share them.

# True when a document starts with `{` and ends with `}`, so a report can be
# embedded in the envelope without turning it into invalid JSON.
naxui_cli_agent_is_json_object() {
    local document="$1"
    case "$document" in
        '{'*'}') return 0 ;;
        *) return 1 ;;
    esac
}

naxui_cli_agent_capabilities() {
    local report
    report="$(cat <<'EOF'
{"schemaVersion":1,"commands":[{"name":"inspect","summary":"Project and toolchain facts, no build","options":["--project","--json"]},{"name":"describe","summary":"Build and print the laid-out box tree","options":["--project","--width","--height","--no-build","--json"]},{"name":"validate","summary":"Build and run the responsive layout check","options":["--project","--no-build","--json"]},{"name":"screenshot","summary":"Build and render an offscreen PNG","options":["--project","--out","--width","--height","--baseline","--max-diff-pixels","--no-build","--json"]},{"name":"test","summary":"Run the project test suite","options":["--project","--json"]}],"appContract":{"flags":["--snapshot <path>","--describe","--layout-check","--width <px>","--height <px>"],"note":"Provided by native.snapshot_main, native.describe_main, and native.layout_check_main."},"reportSchema":["ok","tool","report","diagnostics","error{code,message,hint}"]}
EOF
)"
    naxui_cli_agent_envelope "agent capabilities" true "$report"
}

naxui_cli_agent_inspect() {
    local project="$1"
    local root="" dep_path="" dep_version="" nax_bin="" host_target=""
    local entry=""
    root="$(naxui_cli_resolve_dep_source "$project" 2>/dev/null || true)"
    dep_path="$(naxui_cli_naxui_dep_path "$project" 2>/dev/null || true)"
    dep_version="$(naxui_cli_naxui_dep_version "$project" 2>/dev/null || true)"
    host_target="$(naxui_cli_host_target 2>/dev/null || true)"
    if naxui_cli_resolve_nax; then
        nax_bin="$NAXUI_CLI_NAX_BIN"
    fi
    entry="$(naxui_cli_project_entry "$project" "main.n")"
    local report
    report="{\"project\":{\"root\":$(naxui_cli_agent_json_string "$project"),\"name\":$(naxui_cli_agent_json_string "$(naxui_cli_project_name "$project")"),\"entry\":$(naxui_cli_agent_json_string "$entry"),\"entryExists\":$([[ -f "$entry" ]] && echo true || echo false)},\"naxui\":{\"root\":$(naxui_cli_agent_json_string "$root"),\"dependencyPath\":$(naxui_cli_agent_json_string "$dep_path"),\"dependencyVersion\":$(naxui_cli_agent_json_string "$dep_version")},\"host\":{\"os\":$(naxui_cli_agent_json_string "$(naxui_cli_host_os)"),\"arch\":$(naxui_cli_agent_json_string "$(naxui_cli_host_arch)"),\"target\":$(naxui_cli_agent_json_string "$host_target")},\"toolchain\":{\"nax\":$(naxui_cli_agent_json_string "$nax_bin")},\"build\":{\"binary\":$(naxui_cli_agent_json_string "$(naxui_cli_project_binary "$project" 2>/dev/null || true)")}}"
    naxui_cli_agent_envelope "agent inspect" true "$report"
}

naxui_cli_agent_describe() {
    local project="$1"
    local width="$2"
    local height="$3"
    local no_build="$4"
    local entry="$5"
    local binary output status=0
    local timeout_s
    timeout_s="$(naxui_cli_app_timeout)"
    if ! binary="$(naxui_cli_project_build "$project" "$entry" "$no_build")"; then
        naxui_cli_agent_fail "agent describe" "build-failed" \
            "could not build $project" \
            "run 'naxui-cli doctor --project $project' and retry"
    fi
    local -a args=("--describe")
    [[ -n "$width" ]] && args+=("--width" "$width")
    [[ -n "$height" ]] && args+=("--height" "$height")
    local log
    log="$(mktemp "${TMPDIR:-/tmp}/naxui-describe.XXXXXX")" || \
        naxui_cli_agent_fail "agent describe" "output-failed" \
            "cannot create a temporary log" ""
    naxui_cli_run_timed "$timeout_s" "$log" "$binary" "${args[@]}" || status=$?
    output="$(cat "$log" 2>/dev/null || true)"
    rm -f -- "$log"
    if [[ "$status" -eq 124 ]]; then
        naxui_cli_agent_fail "agent describe" "describe-timeout" \
            "the app did not print a layout within ${timeout_s}s: $binary" \
            "call native.describe_main(view, width, height) in main so --describe never opens a window"
    fi
    if [[ "$status" -ne 0 ]]; then
        naxui_cli_agent_fail "agent describe" "describe-failed" \
            "$output" \
            "call native.describe_main(view, width, height) in main so --describe never opens a window"
    fi
    # Native backends log startup diagnostics (font probes, toolkit notices)
    # while the timed runner merges stderr into the capture, so the payload is
    # the last line that opens an object rather than the whole capture.
    local payload
    payload="$(printf '%s\n' "$output" | grep -n '^{' | tail -n 1 | cut -d: -f2- || true)"
    if [[ -z "$payload" ]]; then
        payload="$output"
    fi
    if ! naxui_cli_agent_is_json_object "$payload"; then
        naxui_cli_agent_fail "agent describe" "describe-invalid" \
            "the app printed something that is not a JSON object: $payload" \
            "call native.describe_main(view, width, height) in main so --describe never opens a window"
    fi
    naxui_cli_agent_envelope "agent describe" true "$payload"
}

naxui_cli_agent_validate() {
    local project="$1"
    local no_build="$2"
    local entry="$3"
    local binary output status=0 log timeout_s
    timeout_s="$(naxui_cli_app_timeout)"
    if ! binary="$(naxui_cli_project_build "$project" "$entry" "$no_build")"; then
        naxui_cli_agent_error_envelope "agent validate" "build-failed" \
            "could not build $project" \
            "run 'naxui-cli doctor --project $project' and retry"
        exit 2
    fi
    log="$(mktemp "${TMPDIR:-/tmp}/naxui-validate.XXXXXX")" || \
        naxui_cli_agent_fail "agent validate" "output-failed" "cannot create a temporary log" ""
    naxui_cli_run_timed "$timeout_s" "$log" "$binary" --layout-check || status=$?
    output="$(cat "$log" 2>/dev/null || true)"
    rm -f -- "$log"
    if [[ "$status" -eq 124 ]]; then
        naxui_cli_agent_envelope "agent validate" false \
            "{\"binary\":$(naxui_cli_agent_json_string "$binary"),\"layoutCheck\":false}" \
            "$(naxui_cli_agent_diagnostic error "the app did not finish --layout-check within ${timeout_s}s")"
        exit 1
    fi
    if [[ "$status" -ne 0 ]]; then
        naxui_cli_agent_envelope "agent validate" false \
            "{\"binary\":$(naxui_cli_agent_json_string "$binary"),\"layoutCheck\":false}" \
            "$(naxui_cli_agent_diagnostic error "$output")"
        exit 1
    fi
    naxui_cli_agent_envelope "agent validate" true \
        "{\"binary\":$(naxui_cli_agent_json_string "$binary"),\"layoutCheck\":true}"
}

naxui_cli_agent_test() {
    local project="$1"
    local output status=0 passed="" skipped="" failed=""
    output="$("$NAXUI_CLI_ROOT/bin/naxui-cli" test --project "$project" --json 2>&1)" || status=$?
    passed="$(printf '%s\n' "$output" | grep -o '"tests_passed":[0-9][0-9]*' | tail -n 1 | cut -d: -f2 || true)"
    skipped="$(printf '%s\n' "$output" | grep -o '"tests_skipped":[0-9][0-9]*' | tail -n 1 | cut -d: -f2 || true)"
    failed="$(printf '%s\n' "$output" | grep -o '"tests_failed":[0-9][0-9]*' | tail -n 1 | cut -d: -f2 || true)"
    [[ -n "$passed" ]] || passed=0
    [[ -n "$skipped" ]] || skipped=0
    [[ -n "$failed" ]] || failed=0
    if [[ "$status" -ne 0 && "$failed" -eq 0 ]]; then
        failed=1
    fi
    if [[ "$status" -ne 0 ]]; then
        naxui_cli_agent_envelope "agent test" false \
            "{\"passed\":$passed,\"skipped\":$skipped,\"failed\":$failed}" \
            "$(naxui_cli_agent_diagnostic error "$output")"
        exit 1
    fi
    naxui_cli_agent_envelope "agent test" true \
        "{\"passed\":$passed,\"skipped\":$skipped,\"failed\":$failed}"
}

naxui_cli_cmd_agent() {
    local command="${1:-}"
    if [[ $# -gt 0 ]]; then
        shift
    fi
    case "$command" in
        ""|--help|-h) naxui_cli_agent_help; return 0 ;;
    esac

    local project_arg="$PWD"
    local width=""
    local height=""
    local out=""
    local baseline=""
    local max_diff="0"
    local entry="main.n"
    local no_build=0
    local json=1

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --json) json=1; shift ;;
            --no-build) no_build=1; shift ;;
            --project)
                [[ $# -ge 2 ]] || naxui_cli_die "--project requires a directory"
                project_arg="$2"; shift 2 ;;
            --project=*) project_arg="${1#*=}"; shift ;;
            --width)
                [[ $# -ge 2 ]] || naxui_cli_die "--width requires a number"
                width="$2"; shift 2 ;;
            --width=*) width="${1#*=}"; shift ;;
            --height)
                [[ $# -ge 2 ]] || naxui_cli_die "--height requires a number"
                height="$2"; shift 2 ;;
            --height=*) height="${1#*=}"; shift ;;
            --out)
                [[ $# -ge 2 ]] || naxui_cli_die "--out requires a path"
                out="$2"; shift 2 ;;
            --out=*) out="${1#*=}"; shift ;;
            --baseline)
                [[ $# -ge 2 ]] || naxui_cli_die "--baseline requires a path"
                baseline="$2"; shift 2 ;;
            --baseline=*) baseline="${1#*=}"; shift ;;
            --max-diff-pixels)
                [[ $# -ge 2 ]] || naxui_cli_die "--max-diff-pixels requires a number"
                max_diff="$2"; shift 2 ;;
            --max-diff-pixels=*) max_diff="${1#*=}"; shift ;;
            --entry)
                [[ $# -ge 2 ]] || naxui_cli_die "--entry requires a file"
                entry="$2"; shift 2 ;;
            --entry=*) entry="${1#*=}"; shift ;;
            --help|-h) naxui_cli_agent_help; return 0 ;;
            *) naxui_cli_die "unknown option for agent: $1" ;;
        esac
    done

    case "$command" in
        capabilities)
            naxui_cli_agent_capabilities
            return 0
            ;;
    esac

    local project
    project="$(naxui_cli_resolve_project "$project_arg")"

    case "$command" in
        inspect) naxui_cli_agent_inspect "$project" ;;
        describe) naxui_cli_agent_describe "$project" "$width" "$height" "$no_build" "$entry" ;;
        validate) naxui_cli_agent_validate "$project" "$no_build" "$entry" ;;
        test) naxui_cli_agent_test "$project" ;;
        screenshot)
            local -a shot_args=()
            if [[ -n "$width" ]]; then shot_args+=(--width "$width"); fi
            if [[ -n "$height" ]]; then shot_args+=(--height "$height"); fi
            if [[ -n "$out" ]]; then shot_args+=(--out "$out"); fi
            if [[ -n "$baseline" ]]; then
                shot_args+=(--baseline "$baseline" --max-diff-pixels "$max_diff")
            fi
            if [[ "$no_build" == "1" ]]; then shot_args+=(--no-build); fi
            shot_args+=(--entry "$entry")
            NAXUI_CLI_SCREENSHOT_TOOL="agent screenshot"
            NAXUI_CLI_SCREENSHOT_JSON=1
            export NAXUI_CLI_SCREENSHOT_TOOL NAXUI_CLI_SCREENSHOT_JSON
            naxui_cli_cmd_screenshot "$project" "${shot_args[@]}"
            ;;
        *)
            naxui_cli_die "unknown agent command: $command"
            ;;
    esac
}
