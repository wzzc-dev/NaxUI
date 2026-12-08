#!/usr/bin/env bash

naxui_cli_doctor_help() {
    cat <<'EOF'
Usage:
  naxui-cli doctor [options]

Options:
  --project <dir>      Project root (default: current directory)
  --naxui-root <path>  NaxUI checkout to check instead of package.toml
  --json               Emit stable JSON (ok, checks[], blockers[])
  --help               Show this help

Checks report PASS, FAIL, or WARN. FAIL entries make the command exit 1;
optional Web and WebView dependencies only produce WARN.
EOF
}

naxui_cli_doctor_reset() {
    DOCTOR_CHECK_NAMES=()
    DOCTOR_CHECK_STATUSES=()
    DOCTOR_CHECK_MESSAGES=()
    DOCTOR_CHECK_DETAILS=()
}

naxui_cli_doctor_add() {
    local name="$1"
    local status="$2"
    local message="$3"
    local details="${4:-}"
    DOCTOR_CHECK_NAMES+=("$name")
    DOCTOR_CHECK_STATUSES+=("$status")
    DOCTOR_CHECK_MESSAGES+=("$message")
    DOCTOR_CHECK_DETAILS+=("$details")
}

naxui_cli_doctor_count() {
    local wanted="$1"
    local count=0
    local status
    for status in "${DOCTOR_CHECK_STATUSES[@]}"; do
        [[ "$status" == "$wanted" ]] && count=$((count + 1))
    done
    printf '%s\n' "$count"
}

naxui_cli_doctor_json() {
    local ok="$1"
    local target="$2"
    local project="$3"
    local nax_bin="$4"
    local naxui_root="$5"
    local i
    local first=1

    printf '{"ok":%s' "$ok"
    printf ',"target":"%s"' "$(naxui_cli_json_escape "$target")"
    printf ',"project":"%s"' "$(naxui_cli_json_escape "$project")"
    printf ',"nax_bin":"%s"' "$(naxui_cli_json_escape "$nax_bin")"
    printf ',"naxui_root":"%s"' "$(naxui_cli_json_escape "$naxui_root")"
    printf ',"checks":['
    for ((i = 0; i < ${#DOCTOR_CHECK_NAMES[@]}; i++)); do
        if [[ "$first" -eq 0 ]]; then
            printf ','
        fi
        first=0
        printf '{"name":"%s","status":"%s","message":"%s","details":"%s"}' \
            "$(naxui_cli_json_escape "${DOCTOR_CHECK_NAMES[$i]}")" \
            "$(naxui_cli_json_escape "${DOCTOR_CHECK_STATUSES[$i]}")" \
            "$(naxui_cli_json_escape "${DOCTOR_CHECK_MESSAGES[$i]}")" \
            "$(naxui_cli_json_escape "${DOCTOR_CHECK_DETAILS[$i]}")"
    done
    printf '],"blockers":['
    first=1
    for ((i = 0; i < ${#DOCTOR_CHECK_NAMES[@]}; i++)); do
        [[ "${DOCTOR_CHECK_STATUSES[$i]}" == "FAIL" ]] || continue
        if [[ "$first" -eq 0 ]]; then
            printf ','
        fi
        first=0
        printf '"%s"' "$(naxui_cli_json_escape "${DOCTOR_CHECK_NAMES[$i]}: ${DOCTOR_CHECK_MESSAGES[$i]}")"
    done
    printf ']}\n'
}

naxui_cli_doctor_check_host() {
    local os arch target
    os="$(naxui_cli_host_os)"
    arch="$(naxui_cli_host_arch)"
    if target="$(naxui_cli_host_target)"; then
        naxui_cli_doctor_add "host" "PASS" "$os $arch maps to $target" \
            "The pinned Nax toolchain is validated for this host."
    else
        naxui_cli_doctor_add "host" "FAIL" "unsupported host $os $arch" \
            "Supported hosts: Darwin arm64, Linux x86_64, Windows x86_64. Use one of those hosts or a matching CI runner."
    fi
}

naxui_cli_doctor_check_nax() {
    local candidate=""
    local version=""
    local status=0

    if ! naxui_cli_resolve_nax; then
        naxui_cli_doctor_add "nax" "FAIL" "nax was not found" \
            "Run scripts/bootstrap-nax.sh (Linux/macOS) or scripts/bootstrap-nax.ps1 (Windows), or set NAX_ROOT/NAX_BIN."
        return
    fi
    candidate="$NAXUI_CLI_NAX_BIN"
    if [[ ! -e "$candidate" ]]; then
        naxui_cli_doctor_add "nax" "FAIL" "NAX_BIN does not exist: $candidate" \
            "Set NAX_BIN to the pinned compiler or run the platform bootstrap script."
        return
    fi
    if [[ ! -x "$candidate" ]]; then
        naxui_cli_doctor_add "nax" "FAIL" "nax is not executable: $candidate" \
            "Fix the executable bit or point NAX_BIN at a valid compiler."
        return
    fi
    version="$("$candidate" --version 2>&1)" || status=$?
    if [[ "$status" -ne 0 ]]; then
        naxui_cli_doctor_add "nax" "FAIL" "nax --version failed: $candidate" \
            "${version:-no version output}"
        return
    fi
    version="${version%%$'\n'*}"
    naxui_cli_doctor_add "nax" "PASS" "$version" "$candidate"
}

naxui_cli_doctor_check_naxui() {
    local project="$1"
    local override="$2"
    local root=""
    local path=""
    local version=""

    if [[ -n "$override" ]]; then
        root="$override"
    elif naxui_cli_is_naxui_checkout "$project"; then
        root="$project"
    else
        path="$(naxui_cli_naxui_dep_path "$project")"
        if [[ -z "$path" ]]; then
            naxui_cli_doctor_add "naxui-root" "FAIL" \
                "$project/package.toml has no [dependencies.naxui] path" \
                "Run naxui-cli init or add a local naxui dependency."
            return
        fi
        if [[ "$path" != /* ]]; then
            path="$project/$path"
        fi
        root="$path"
    fi

    if [[ ! -d "$root" ]]; then
        naxui_cli_doctor_add "naxui-root" "FAIL" "NaxUI checkout does not exist: $root" \
            "Fix [dependencies.naxui].path or pass --naxui-root."
        return
    fi
    root="$(cd "$root" && pwd -P)"
    if ! naxui_cli_is_naxui_checkout "$root"; then
        naxui_cli_doctor_add "naxui-root" "FAIL" "$root is not a NaxUI checkout" \
            "Expected package.toml with name = \"naxui\", naxui.n, and core/core.n."
        return
    fi
    version="$(naxui_cli_naxui_version "$root")" || {
        naxui_cli_doctor_add "naxui-root" "FAIL" "cannot read NaxUI version from $root/package.toml" \
            "The local dependency must point at a complete NaxUI checkout."
        return
    }
    naxui_cli_doctor_add "naxui-root" "PASS" "NaxUI $version at $root" "$root"
    NAXUI_CLI_DOCTOR_ROOT="$root"
}

naxui_cli_doctor_check_dependency() {
    local project="$1"
    local root="$2"
    local version=""

    [[ -n "$project" && -f "$project/package.toml" ]] || return
    if naxui_cli_is_naxui_checkout "$project"; then
        naxui_cli_doctor_add "dependency" "PASS" "running inside the NaxUI checkout" "$project"
        return
    fi
    version="$(naxui_cli_naxui_dep_version "$project")"
    if [[ -z "$version" ]]; then
        naxui_cli_doctor_add "dependency" "FAIL" \
            "$project/package.toml has no [dependencies.naxui] version" \
            "The pinned compiler resolves local packages through \$HOME/.nax/package/sources/naxui@<version>, so version is required."
        return
    fi
    if [[ -z "$root" || ! -d "$root" ]]; then
        naxui_cli_doctor_add "dependency" "FAIL" "the local NaxUI dependency is unreachable" \
            "Fix [dependencies.naxui].path in $project/package.toml."
        return
    fi
    naxui_cli_doctor_add "dependency" "PASS" "naxui@$version resolves to $root" "$root"
}

naxui_cli_doctor_check_project() {
    local project="$1"
    local requested="$2"
    if [[ ! -d "$requested" ]]; then
        naxui_cli_doctor_add "project" "FAIL" "project directory does not exist: $requested" \
            "Pass an existing project root with --project, or run from a project root."
        return 1
    fi
    if [[ ! -f "$project/package.toml" ]]; then
        naxui_cli_doctor_add "project" "FAIL" "no package.toml in $project" \
            "Run naxui-cli init <dir> first, or run this command from a NaxUI project root."
        return 1
    fi
    local name
    name="$(naxui_cli_project_name "$project")"
    if [[ -z "$name" ]]; then
        naxui_cli_doctor_add "project" "FAIL" "$project/package.toml has no name" \
            "Add name = \"<package>\" to package.toml."
        return 1
    fi
    naxui_cli_doctor_add "project" "PASS" "$name at $project" "$project"
    return 0
}

naxui_cli_doctor_check_build_dir() {
    local project="$1"
    local dir="$project/.naxui/build"
    if mkdir -p "$dir" 2>/dev/null && [[ -w "$dir" ]]; then
        naxui_cli_doctor_add "build-dir" "PASS" "$dir is writable" "$dir"
    else
        naxui_cli_doctor_add "build-dir" "FAIL" "build directory is not writable: $dir" \
            "Fix permissions or set a project path under a writable directory."
    fi
}

naxui_cli_doctor_check_platform() {
    local target="$1"
    local missing=()
    local tool
    case "$target" in
        macos-arm64)
            for tool in xcrun clang cmake; do
                command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
            done
            if command -v xcrun >/dev/null 2>&1 &&
                ! xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1; then
                missing+=("macOS SDK")
            fi
            if [[ "${#missing[@]}" -eq 0 ]]; then
                naxui_cli_doctor_add "native-deps" "PASS" "Xcode clang, cmake, and the macOS SDK are available" ""
            else
                naxui_cli_doctor_add "native-deps" "FAIL" \
                    "missing macOS native dependencies: ${missing[*]}" \
                    "Install Xcode command-line tools (xcode-select --install) and cmake (brew install cmake)."
            fi
            ;;
        linux-x86_64)
            for tool in gcc pkg-config; do
                command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
            done
            if command -v pkg-config >/dev/null 2>&1; then
                for package in gtk+-3.0 atk pango cairo x11 xcb; do
                    pkg-config --exists "$package" >/dev/null 2>&1 || missing+=("$package")
                done
            fi
            if [[ "${#missing[@]}" -eq 0 ]]; then
                naxui_cli_doctor_add "native-deps" "PASS" "GTK3, Pango, Cairo, X11/XCB, and gcc are available" ""
            else
                naxui_cli_doctor_add "native-deps" "FAIL" \
                    "missing Linux native dependencies: ${missing[*]}" \
                    "Install the Linux prerequisites listed in README.md (gtk3, pango, cairo, x11, xcb, gcc, pkg-config)."
            fi
            if command -v Xvfb >/dev/null 2>&1 || command -v xvfb-run >/dev/null 2>&1; then
                naxui_cli_doctor_add "xvfb" "PASS" "Xvfb is available for headless window smoke" ""
            else
                naxui_cli_doctor_add "xvfb" "WARN" "Xvfb is not installed" \
                    "Install xvfb to run native window smoke without a display; native snapshots do not require it."
            fi
            ;;
        windows-x86_64)
            naxui_cli_doctor_add "native-deps" "WARN" \
                "POSIX doctor cannot validate Windows native dependencies" \
                "Run scripts/naxui-cli.ps1 doctor on Windows."
            ;;
        *)
            naxui_cli_doctor_add "native-deps" "FAIL" "cannot validate dependencies for an unsupported host" \
                "Use a supported host and rerun doctor."
            ;;
    esac
}

naxui_cli_doctor_check_optional_web() {
    local target="$1"
    local missing=()
    case "$target" in
        macos-arm64)
            command -v node >/dev/null 2>&1 || missing+=("node")
            [[ -d /System/Library/Frameworks/WebKit.framework ]] || missing+=("WebKit.framework")
            ;;
        linux-x86_64)
            command -v node >/dev/null 2>&1 || missing+=("node")
            if command -v pkg-config >/dev/null 2>&1; then
                pkg-config --exists webkit2gtk-4.1 >/dev/null 2>&1 || \
                    missing+=("webkit2gtk-4.1")
            fi
            ;;
    esac
    if [[ "${#missing[@]}" -eq 0 ]]; then
        naxui_cli_doctor_add "optional-web" "PASS" "optional Web/WebView dependencies are available" ""
    else
        naxui_cli_doctor_add "optional-web" "WARN" \
            "optional Web/WebView dependencies are missing: ${missing[*]}" \
            "Native dev still works; install the listed packages only for browser E2E or WebView."
    fi
}

naxui_cli_cmd_doctor() {
    local project_arg="$PWD"
    local naxui_root_override=""
    local json=0
    local target=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help|-h)
                naxui_cli_doctor_help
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
            --naxui-root)
                [[ $# -ge 2 ]] || naxui_cli_die "--naxui-root requires a path"
                naxui_root_override="$2"
                shift 2
                ;;
            --naxui-root=*)
                naxui_root_override="${1#*=}"
                shift
                ;;
            --json)
                json=1
                shift
                ;;
            *)
                naxui_cli_die "unexpected argument for doctor: $1"
                ;;
        esac
    done

    naxui_cli_doctor_reset
    NAXUI_CLI_DOCTOR_ROOT=""
    local project=""
    local project_ok=0
    if project="$(naxui_cli_project_dir "$project_arg")"; then
        naxui_cli_doctor_check_project "$project" "$project_arg" && project_ok=1
    else
        naxui_cli_doctor_add "project" "FAIL" "project directory does not exist: $project_arg" \
            "Pass an existing project root with --project, or run from a project root."
    fi

    naxui_cli_doctor_check_host
    naxui_cli_doctor_check_nax

    if [[ "$project_ok" -eq 1 ]]; then
        naxui_cli_doctor_check_naxui "$project" "$naxui_root_override"
        naxui_cli_doctor_check_dependency "$project" "$NAXUI_CLI_DOCTOR_ROOT"
        naxui_cli_doctor_check_build_dir "$project"
    fi

    if target="$(naxui_cli_host_target)"; then
        naxui_cli_doctor_check_platform "$target"
        naxui_cli_doctor_check_optional_web "$target"
    else
        naxui_cli_doctor_add "native-deps" "FAIL" "no native dependency check for this host" \
            "Supported hosts are macOS arm64, Linux x86_64, and Windows x86_64."
    fi

    local failures
    failures="$(naxui_cli_doctor_count FAIL)"
    local ok_json=false
    [[ "$failures" -eq 0 ]] && ok_json=true

    if [[ "$json" -eq 1 ]]; then
        naxui_cli_doctor_json "$ok_json" "${target:-unsupported}" "$project" \
            "$NAXUI_CLI_NAX_BIN" "$NAXUI_CLI_DOCTOR_ROOT"
    else
        local i
        for ((i = 0; i < ${#DOCTOR_CHECK_NAMES[@]}; i++)); do
            printf '[%s] %s: %s\n' \
                "${DOCTOR_CHECK_STATUSES[$i]}" "${DOCTOR_CHECK_NAMES[$i]}" \
                "${DOCTOR_CHECK_MESSAGES[$i]}"
            if [[ -n "${DOCTOR_CHECK_DETAILS[$i]}" ]]; then
                printf '       %s\n' "${DOCTOR_CHECK_DETAILS[$i]}"
            fi
        done
        printf 'naxui-cli doctor: %s PASS, %s WARN, %s FAIL\n' \
            "$(naxui_cli_doctor_count PASS)" "$(naxui_cli_doctor_count WARN)" "$failures"
    fi

    if [[ "$failures" -gt 0 ]]; then
        naxui_cli_error "doctor found $failures blocker(s)"
        return 1
    fi
    return 0
}
