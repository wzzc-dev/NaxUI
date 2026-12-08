#!/usr/bin/env bash

naxui_cli_dev_help() {
    cat <<'EOF'
Usage:
  naxui-cli dev [options] [-- app args...]

Options:
  --once               Build and run once (default)
  --watch              Rebuild and restart when project or NaxUI sources change
  --snapshot <path>    Pass --snapshot <path> to the generated app
  --web                Build and run the Web target instead of native
  --build-only         Build without running the app
  --project <dir>      Project root (default: current directory)
  --interval-ms <ms>   Watch polling interval in milliseconds (default: 1000)
  --help               Show this help

Watch mode polls file timestamps and never busy-waits. It stops the child
process before rebuilding and on SIGINT/SIGTERM.
EOF
}

naxui_cli_abs_path() {
    local path="$1"
    local base="$2"
    if [[ "$path" == /* ]]; then
        printf '%s\n' "$path"
    else
        printf '%s/%s\n' "$base" "$path"
    fi
}

naxui_cli_dev_build() {
    local project="$1"
    local source="$2"
    local output="$3"
    local root="$4"
    local dep_version="$5"
    local nax_bin="$6"
    local nax_root="$7"
    local web="$8"

    if [[ "$web" -eq 1 ]]; then
        naxui_cli_build_web "$project" "$source" "$output" "$root" "$dep_version" "$nax_bin" "$nax_root"
    else
        naxui_cli_build_native "$project" "$source" "$output" "$root" "$dep_version" "$nax_bin" "$nax_root"
    fi
}

naxui_cli_dev_run_app() {
    local project="$1"
    local binary="$2"
    local snapshot="$3"
    shift 3

    if [[ -n "$snapshot" ]]; then
        (
            cd "$project" || exit 2
            "$binary" --snapshot "$snapshot" "$@"
        )
    else
        (
            cd "$project" || exit 2
            "$binary" "$@"
        )
    fi
}

naxui_cli_dev_watch() {
    local project="$1"
    local source="$2"
    local output="$3"
    local root="$4"
    local dep_version="$5"
    local nax_bin="$6"
    local nax_root="$7"
    local web="$8"
    local snapshot="$9"
    local interval_ms="${10}"
    shift 10
    local app_pid=""
    local last_change=""

    cleanup_watch() {
        if [[ -n "$app_pid" ]]; then
            naxui_cli_kill_tree "$app_pid" || true
            wait "$app_pid" 2>/dev/null || true
            app_pid=""
        fi
    }
    trap 'cleanup_watch; exit 130' INT TERM
    trap 'cleanup_watch' EXIT

    while true; do
        naxui_cli_watch_stamp "$project"
        cleanup_watch
        naxui_cli_info "dev: building $project"
        if naxui_cli_dev_build "$project" "$source" "$output" "$root" "$dep_version" "$nax_bin" "$nax_root" "$web"; then
            naxui_cli_info "dev: build ok ($output)"
            if [[ $# -eq 0 ]]; then
                naxui_cli_dev_run_app "$project" "$output" "$snapshot" &
            else
                naxui_cli_dev_run_app "$project" "$output" "$snapshot" "$@" &
            fi
            app_pid=$!
            naxui_cli_info "dev: watching for changes (pid=$app_pid, interval=${interval_ms}ms)"
        else
            naxui_cli_error "build failed; keeping watch mode active and waiting for the next change."
        fi

        while true; do
            sleep "$(awk -v ms="$interval_ms" 'BEGIN { printf "%.3f", ms / 1000 }')"
            if naxui_cli_watch_changed "$project" "$root"; then
                last_change="$(date '+%Y-%m-%d %H:%M:%S')"
                naxui_cli_info "dev: change detected at $last_change; rebuilding"
                break
            fi
            if [[ -n "$app_pid" ]] && ! kill -0 "$app_pid" 2>/dev/null; then
                wait "$app_pid" 2>/dev/null || true
                app_pid=""
            fi
        done
    done
}

naxui_cli_cmd_dev() {
    local project_arg="$PWD"
    local mode="once"
    local snapshot=""
    local web=0
    local build_only=0
    local interval_ms="${NAXUI_CLI_POLL_MS:-1000}"
    local -a app_args=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help|-h)
                naxui_cli_dev_help
                return 0
                ;;
            --once)
                mode="once"
                shift
                ;;
            --watch)
                mode="watch"
                shift
                ;;
            --snapshot)
                [[ $# -ge 2 ]] || naxui_cli_die "--snapshot requires a path"
                snapshot="$2"
                shift 2
                ;;
            --snapshot=*)
                snapshot="${1#*=}"
                shift
                ;;
            --web)
                web=1
                shift
                ;;
            --build-only)
                build_only=1
                shift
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
            --interval-ms)
                [[ $# -ge 2 ]] || naxui_cli_die "--interval-ms requires a number"
                interval_ms="$2"
                shift 2
                ;;
            --interval-ms=*)
                interval_ms="${1#*=}"
                shift
                ;;
            --)
                shift
                app_args=("$@")
                break
                ;;
            -*)
                naxui_cli_die "unknown option for dev: $1"
                ;;
            *)
                naxui_cli_die "unexpected argument for dev: $1"
                ;;
        esac
    done

    [[ "$interval_ms" =~ ^[0-9]+$ ]] || naxui_cli_die "--interval-ms must be a positive integer"
    [[ "$interval_ms" -gt 0 ]] || naxui_cli_die "--interval-ms must be greater than zero"
    if [[ "$web" -eq 1 && -n "$snapshot" ]]; then
        naxui_cli_die "--snapshot is only valid for native dev"
    fi
    if [[ "$build_only" -eq 1 && -n "$snapshot" ]]; then
        naxui_cli_die "--snapshot cannot be combined with --build-only"
    fi

    local project
    project="$(naxui_cli_resolve_project "$project_arg")"
    local package_name
    package_name="$(naxui_cli_project_name "$project")"
    [[ -n "$package_name" ]] || naxui_cli_die "$project/package.toml has no name"
    local source="$project/main.n"
    if [[ "$web" -eq 1 ]]; then
        local web_entry
        web_entry="$(naxui_cli_toml_string "$project/naxui.toml" "" "web")"
        [[ -n "$web_entry" ]] || web_entry="web.n"
        case "$web_entry" in
            /*) source="$web_entry" ;;
            *) source="$project/$web_entry" ;;
        esac
    fi
    [[ -f "$source" ]] || naxui_cli_die "missing $source"

    local root
    root="$(naxui_cli_resolve_dep_source "$project")" || naxui_cli_die \
        "cannot resolve the NaxUI local dependency for $project; check [dependencies.naxui] path"
    naxui_cli_is_naxui_checkout "$root" || naxui_cli_die "$root is not a NaxUI checkout"

    local dep_version
    dep_version="$(naxui_cli_naxui_dep_version "$project")"
    if [[ -z "$dep_version" ]]; then
        dep_version="$(naxui_cli_naxui_version "$root")" || \
            naxui_cli_die "cannot read NaxUI version from $root/package.toml"
    fi

    local nax_bin="" nax_root=""
    if ! naxui_cli_resolve_nax; then
        naxui_cli_error "nax was not found."
        naxui_cli_error "run scripts/bootstrap-nax.sh, or set NAX_ROOT/NAX_BIN."
        exit 1
    fi
    nax_bin="$NAXUI_CLI_NAX_BIN"
    nax_root="$NAXUI_CLI_NAX_ROOT"
    if [[ ! -x "$nax_bin" ]]; then
        naxui_cli_error "nax is not executable: $nax_bin"
        exit 1
    fi

    local output_dir="$project/.naxui/build"
    mkdir -p "$output_dir" || naxui_cli_die "cannot create $output_dir"
    local output="$output_dir/$package_name"
    if [[ "$web" -eq 1 ]]; then
        output="$output_dir/$package_name-web"
    fi
    if [[ "$(naxui_cli_host_os)" == "Windows" ]]; then
        output="$output.exe"
    fi

    if [[ -n "$snapshot" ]]; then
        snapshot="$(naxui_cli_abs_path "$snapshot" "$PWD")"
    fi

    if [[ "$build_only" -eq 1 ]]; then
        naxui_cli_dev_build "$project" "$source" "$output" "$root" "$dep_version" "$nax_bin" "$nax_root" "$web"
        local status=$?
        if [[ "$status" -ne 0 ]]; then
            exit "$status"
        fi
        naxui_cli_info "dev: built $output"
        if [[ "$web" -eq 1 ]]; then
            naxui_cli_info "dev: start with $output [port] and open http://127.0.0.1:8080/"
        fi
        return 0
    fi

    if [[ "$mode" == "watch" ]]; then
        if [[ ${#app_args[@]} -eq 0 ]]; then
            naxui_cli_dev_watch "$project" "$source" "$output" "$root" "$dep_version" \
                "$nax_bin" "$nax_root" "$web" "$snapshot" "$interval_ms"
        else
            naxui_cli_dev_watch "$project" "$source" "$output" "$root" "$dep_version" \
                "$nax_bin" "$nax_root" "$web" "$snapshot" "$interval_ms" "${app_args[@]}"
        fi
        return $?
    fi

    naxui_cli_dev_build "$project" "$source" "$output" "$root" "$dep_version" "$nax_bin" "$nax_root" "$web"
    local status=$?
    if [[ "$status" -ne 0 ]]; then
        exit "$status"
    fi
    naxui_cli_info "dev: running $output"
    if [[ "$web" -eq 1 ]]; then
        naxui_cli_info "dev: web URL http://127.0.0.1:8080/ (pass a port after -- to change it)"
    fi
    local run_pid=""
    cleanup_once() {
        if [[ -n "$run_pid" ]]; then
            naxui_cli_kill_tree "$run_pid" || true
            wait "$run_pid" 2>/dev/null || true
            run_pid=""
        fi
    }
    trap 'cleanup_once; exit 130' INT TERM
    trap 'cleanup_once' EXIT

    if [[ ${#app_args[@]} -eq 0 ]]; then
        naxui_cli_dev_run_app "$project" "$output" "$snapshot" &
    else
        naxui_cli_dev_run_app "$project" "$output" "$snapshot" "${app_args[@]}" &
    fi
    run_pid=$!
    wait "$run_pid" || status=$?
    run_pid=""
    trap - INT TERM EXIT
    if [[ -n "$snapshot" && ! -s "$snapshot" ]]; then
        naxui_cli_error "snapshot was not written: $snapshot"
        exit 1
    fi
    return "$status"
}
