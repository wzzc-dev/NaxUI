#!/usr/bin/env bash

naxui_cli_test_help() {
    cat <<'EOF'
Usage:
  naxui-cli test [options]

Options:
  --project <dir>      Project root (default: current directory)
  --filter <text>      Only run test files whose path contains <text>
  --list               List discovered test files without running them
  --json               Emit stable JSON
  --help               Show this help

In a project, tests are discovered from tests.n and tests/**/*.n. In the
NaxUI checkout root, the default run invokes scripts/test-nax.sh (Linux),
scripts/test-nax-macos.sh (macOS), or scripts/test-nax.ps1 (Windows) so the
full repository suite is not silently replaced.
EOF
}

naxui_cli_test_discover() {
    local project="$1"
    local filter="$2"
    local -a files=()
    local path

    if [[ -f "$project/tests.n" ]]; then
        files+=("tests.n")
    fi
    if [[ -d "$project/tests" ]]; then
        while IFS= read -r path; do
            [[ -n "$path" ]] || continue
            files+=("$path")
        done < <(cd "$project" && find tests -type f -name '*.n' -print | sort)
    fi

    for path in "${files[@]}"; do
        if [[ -z "$filter" || "$path" == *"$filter"* ]]; then
            printf '%s\n' "$path"
        fi
    done
}

naxui_cli_test_json_entry() {
    local file="$1"
    local status="$2"
    local passed="$3"
    local skipped="$4"
    local failed="$5"
    local exit_code="$6"
    printf '{"file":"%s","status":"%s","passed":%s,"skipped":%s,"failed":%s,"exit_code":%s}' \
        "$(naxui_cli_json_escape "$file")" "$(naxui_cli_json_escape "$status")" \
        "$passed" "$skipped" "$failed" "$exit_code"
}

naxui_cli_test_json() {
    local ok="$1"
    local mode="$2"
    local project="$3"
    local list_only="$4"
    local file_count="$5"
    local passed_files="$6"
    local failed_files="$7"
    local tests_passed="$8"
    local tests_skipped="$9"
    local tests_failed="${10}"
    local entries="${11}"
    local blockers="${12}"
    printf '{"schemaVersion":1,"ok":%s,"mode":"%s","project":"%s","list":%s,"summary":{"files":%s,"passed_files":%s,"failed_files":%s,"tests_passed":%s,"tests_skipped":%s,"tests_failed":%s},"tests":[%s],"blockers":[%s]}\n' \
        "$ok" "$(naxui_cli_json_escape "$mode")" "$(naxui_cli_json_escape "$project")" \
        "$list_only" "$file_count" "$passed_files" "$failed_files" "$tests_passed" \
        "$tests_skipped" "$tests_failed" "$entries" "$blockers"
}

naxui_cli_test_run_file() {
    local project="$1"
    local file="$2"
    local nax_bin="$3"
    local nax_root="$4"
    local checkout="$5"
    local runner_home="$6"
    local emit_output="$7"
    local log_file
    local output
    local status=0
    local summary

    log_file="$(mktemp "${TMPDIR:-/tmp}/naxui-cli-test.XXXXXX")"
    if [[ "$checkout" -eq 1 ]]; then
        (cd "$project" && env NAX_ROOT="$nax_root" "$nax_bin" test "$file") \
            >"$log_file" 2>&1 || status=$?
    else
        (cd "$project" && env HOME="$runner_home" NAX_ROOT="$nax_root" "$nax_bin" test "$file") \
            >"$log_file" 2>&1 || status=$?
    fi
    output="$(cat "$log_file")"
    rm -f "$log_file"
    if [[ "$emit_output" -eq 1 ]]; then
        printf '%s\n' "$output"
    fi

    summary="$(naxui_cli_parse_test_output "$output" "$status")" || true
    NAXUI_CLI_LAST_PASSED="${summary%% *}"
    local rest="${summary#* }"
    NAXUI_CLI_LAST_SKIPPED="${rest%% *}"
    rest="${rest#* }"
    NAXUI_CLI_LAST_FAILED="${rest%% *}"
    NAXUI_CLI_LAST_STATUS="$status"

    if [[ "$NAXUI_CLI_LAST_FAILED" -eq 0 ]] &&
        printf '%s\n' "$output" | grep -qE '(^|[[:space:]])FAILED([[:space:]]|$)'; then
        NAXUI_CLI_LAST_FAILED=$((NAXUI_CLI_LAST_FAILED + 1))
    fi
    if [[ "$status" -ne 0 || "$NAXUI_CLI_LAST_FAILED" -gt 0 ]]; then
        return 1
    fi
    return 0
}

naxui_cli_test_checkout_script() {
    local os
    os="$(naxui_cli_host_os)"
    case "$os" in
        Darwin) printf '%s\n' "$NAXUI_CLI_ROOT/scripts/test-nax-macos.sh" ;;
        Linux) printf '%s\n' "$NAXUI_CLI_ROOT/scripts/test-nax.sh" ;;
        Windows|MINGW64_NT*|MSYS_NT*) printf '%s\n' "$NAXUI_CLI_ROOT/scripts/test-nax.ps1" ;;
        *) return 1 ;;
    esac
}

naxui_cli_test_run_checkout_suite() {
    local root="$1"
    local json="$2"
    local nax_bin="$3"
    local nax_root="$4"
    local script
    local log_file
    local status=0
    local output
    local suite_count
    local passed=0
    local skipped=0
    local failed=0
    local command

    script="$(naxui_cli_test_checkout_script)" || {
        naxui_cli_error "no checkout test runner for $(naxui_cli_host_os)"
        return 1
    }
    [[ -f "$script" ]] || {
        naxui_cli_error "checkout test runner is missing: $script"
        return 1
    }
    command="$(basename "$script")"
    log_file="$(mktemp "${TMPDIR:-/tmp}/naxui-cli-suite.XXXXXX")"
    if [[ "$(naxui_cli_host_os)" == "Windows" || "$(naxui_cli_host_os)" == MINGW64_NT* ||
        "$(naxui_cli_host_os)" == MSYS_NT* ]]; then
        (cd "$root" && env NAX_ROOT="$nax_root" "$script") >"$log_file" 2>&1 || status=$?
    else
        (cd "$root" && env NAX_ROOT="$nax_root" NAX_BIN="$nax_bin" bash "$script") \
            >"$log_file" 2>&1 || status=$?
    fi
    output="$(cat "$log_file")"
    rm -f "$log_file"

    if [[ "$json" -eq 0 ]]; then
        printf '%s\n' "$output"
    fi
    suite_count="$(printf '%s\n' "$output" | grep -c '^== .* ==$' || true)"
    passed="$(printf '%s\n' "$output" |
        sed -n 's/^All \([0-9][0-9]*\) tests passed\.$/\1/p' |
        awk '{sum += $1} END {print sum + 0}')"
    local failed_summary
    failed_summary="$(printf '%s\n' "$output" |
        sed -n 's/^\([0-9][0-9]*\) passed; \([0-9][0-9]*\) skipped; \([0-9][0-9]*\) failed\.$/\1 \2 \3/p')"
    if [[ -n "$failed_summary" ]]; then
        passed=$((passed + $(printf '%s\n' "$failed_summary" | awk '{sum += $1} END {print sum + 0}')))
    fi
    skipped="$(printf '%s\n' "$failed_summary" | awk '{sum += $2} END {print sum + 0}')"
    failed="$(printf '%s\n' "$failed_summary" | awk '{sum += $3} END {print sum + 0}')"
    if [[ "$status" -ne 0 || "$failed" -gt 0 ]] ||
        printf '%s\n' "$output" | grep -qE 'FAILED|Assert .*failed|error:'; then
        if [[ "$status" -ne 0 && "$failed" -eq 0 ]]; then
            failed=1
        fi
    fi
    [[ -n "$passed" ]] || passed=0
    [[ -n "$skipped" ]] || skipped=0
    [[ -n "$failed" ]] || failed=0

    if [[ "$json" -eq 1 ]]; then
        local entry
        local ok=true
        local blockers=""
        if [[ "$status" -ne 0 || "$failed" -gt 0 ]]; then
            ok=false
            blockers="\"$(naxui_cli_json_escape "$command failed")\""
        fi
        entry="$(naxui_cli_test_json_entry "$command" "$([[ "$ok" == true ]] && printf PASS || printf FAIL)" \
            "$passed" "$skipped" "$failed" "$status")"
        naxui_cli_test_json "$ok" "checkout" "$root" false \
            "$suite_count" "$([[ "$ok" == true ]] && printf "$suite_count" || printf 0)" \
            "$([[ "$ok" == false ]] && printf 1 || printf 0)" \
            "$passed" "$skipped" "$failed" "$entry" "$blockers"
    else
        printf 'naxui-cli test: checkout suites=%s, %s tests passed, %s skipped, %s failed\n' \
            "$suite_count" "$passed" "$skipped" "$failed"
    fi
    [[ "$status" -eq 0 && "$failed" -eq 0 ]]
}

naxui_cli_cmd_test() {
    local project_arg="$PWD"
    local filter=""
    local list_only=0
    local json=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help|-h)
                naxui_cli_test_help
                return 0
                ;;
            --project)
                [[ $# -ge 2 ]] || naxui_cli_die "--project requires a directory"
                project_arg="$2"
                shift 2
                ;;
            --project=*)
                project_arg="${1#*=}"
                shift
                ;;
            --filter)
                [[ $# -ge 2 ]] || naxui_cli_die "--filter requires text"
                filter="$2"
                shift 2
                ;;
            --filter=*)
                filter="${1#*=}"
                shift
                ;;
            --list)
                list_only=1
                shift
                ;;
            --json)
                json=1
                shift
                ;;
            *)
                naxui_cli_die "unexpected argument for test: $1"
                ;;
        esac
    done

    local project
    project="$(naxui_cli_project_dir "$project_arg")" || {
        naxui_cli_error "project directory does not exist: $project_arg"
        return 1
    }
    if [[ ! -f "$project/package.toml" ]]; then
        naxui_cli_error "no package.toml in $project"
        if [[ "$json" -eq 1 ]]; then
            naxui_cli_test_json false "project" "$project" "$([[ "$list_only" -eq 1 ]] && printf true || printf false)" \
                0 0 0 0 0 0 "" "\"no package.toml in $project\""
        fi
        return 1
    fi

    local -a files=()
    while IFS= read -r file; do
        [[ -n "$file" ]] && files+=("$file")
    done < <(naxui_cli_test_discover "$project" "$filter")

    local checkout=0
    if naxui_cli_is_naxui_checkout "$project"; then
        checkout=1
    fi

    if [[ "${#files[@]}" -eq 0 ]]; then
        naxui_cli_error "no test files found in $project${filter:+ matching '$filter'}"
        if [[ "$json" -eq 1 ]]; then
            naxui_cli_test_json false "empty" "$project" "$([[ "$list_only" -eq 1 ]] && printf true || printf false)" \
                0 0 0 0 0 0 "" "\"no test files found\""
        fi
        return 1
    fi

    if [[ "$list_only" -eq 1 ]]; then
        local file
        local entries=""
        local first=1
        for file in "${files[@]}"; do
            [[ "$first" -eq 0 ]] && entries+=","
            first=0
            entries+="\"$(naxui_cli_json_escape "$file")\""
        done
        if [[ "$json" -eq 1 ]]; then
            printf '{"schemaVersion":1,"ok":true,"mode":"%s","project":"%s","list":true,"files":[%s],"summary":{"files":%s,"passed_files":0,"failed_files":0,"tests_passed":0,"tests_skipped":0,"tests_failed":0},"tests":[],"blockers":[]}\n' \
                "$([[ "$checkout" -eq 1 ]] && printf checkout || printf project)" \
                "$(naxui_cli_json_escape "$project")" "$entries" "${#files[@]}"
        else
            for file in "${files[@]}"; do
                printf '%s\n' "$file"
            done
            printf 'naxui-cli test: %s test file(s); not executed (--list)\n' "${#files[@]}"
        fi
        return 0
    fi

    local nax_bin=""
    local nax_root=""
    if ! naxui_cli_resolve_nax; then
        naxui_cli_error "nax was not found."
        naxui_cli_error "run scripts/bootstrap-nax.sh, or set NAX_ROOT/NAX_BIN."
        if [[ "$json" -eq 1 ]]; then
            naxui_cli_test_json false "project" "$project" false 0 0 0 0 0 0 "" "\"nax was not found\""
        fi
        return 1
    fi
    nax_bin="$NAXUI_CLI_NAX_BIN"
    nax_root="$NAXUI_CLI_NAX_ROOT"
    [[ -x "$nax_bin" ]] || {
        naxui_cli_error "nax is not executable: $nax_bin"
        return 1
    }

    if [[ "$checkout" -eq 1 && -z "$filter" ]]; then
        naxui_cli_test_run_checkout_suite "$project" "$json" "$nax_bin" "$nax_root"
        return $?
    fi

    local runner_home=""
    if [[ "$checkout" -eq 0 ]]; then
        local root
        root="$(naxui_cli_resolve_dep_source "$project")" || {
            naxui_cli_error "cannot resolve the NaxUI local dependency for $project"
            return 1
        }
        local dep_version
        dep_version="$(naxui_cli_naxui_dep_version "$project")"
        [[ -n "$dep_version" ]] || dep_version="$(naxui_cli_naxui_version "$root")"
        runner_home="$(naxui_cli_prepare_dependency_home "$project" "$root" "$dep_version")" || return 1
    fi

    local passed_files=0
    local failed_files=0
    local tests_passed=0
    local tests_skipped=0
    local tests_failed=0
    local entries=""
    local first=1
    local file
    local file_status
    local entry
    local overall=0

    for file in "${files[@]}"; do
        if naxui_cli_test_run_file "$project" "$file" "$nax_bin" "$nax_root" \
            "$checkout" "$runner_home" "$([[ "$json" -eq 0 ]] && printf 1 || printf 0)"; then
            file_status="PASS"
            passed_files=$((passed_files + 1))
        else
            file_status="FAIL"
            failed_files=$((failed_files + 1))
            overall=1
        fi
        tests_passed=$((tests_passed + NAXUI_CLI_LAST_PASSED))
        tests_skipped=$((tests_skipped + NAXUI_CLI_LAST_SKIPPED))
        tests_failed=$((tests_failed + NAXUI_CLI_LAST_FAILED))
        if [[ "$first" -eq 0 ]]; then
            entries+=","
        fi
        first=0
        entry="$(naxui_cli_test_json_entry "$file" "$file_status" \
            "$NAXUI_CLI_LAST_PASSED" "$NAXUI_CLI_LAST_SKIPPED" "$NAXUI_CLI_LAST_FAILED" \
            "$NAXUI_CLI_LAST_STATUS")"
        entries+="$entry"
        if [[ "$json" -eq 0 ]]; then
            naxui_cli_info "test: $file_status $file ($NAXUI_CLI_LAST_PASSED passed, $NAXUI_CLI_LAST_SKIPPED skipped, $NAXUI_CLI_LAST_FAILED failed)"
        fi
    done

    if [[ "$json" -eq 1 ]]; then
        local ok=true
        local blockers=""
        if [[ "$overall" -ne 0 ]]; then
            ok=false
            blockers="\"1 or more test files failed\""
        fi
        naxui_cli_test_json "$ok" "$([[ "$checkout" -eq 1 ]] && printf checkout || printf project)" \
            "$project" false "${#files[@]}" "$passed_files" "$failed_files" \
            "$tests_passed" "$tests_skipped" "$tests_failed" "$entries" "$blockers"
    else
        printf 'naxui-cli test: files=%s, passed=%s, failed=%s, tests_passed=%s, tests_skipped=%s, tests_failed=%s\n' \
            "${#files[@]}" "$passed_files" "$failed_files" "$tests_passed" "$tests_skipped" "$tests_failed"
    fi
    return "$overall"
}
