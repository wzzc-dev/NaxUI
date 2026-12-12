#!/usr/bin/env bash
#
# Smoke tests for the developer CLI. Quick mode is suitable for CI and does
# not require a native display. Full mode adds real native builds, snapshots,
# and a watch-mode restart/cleanup check.

set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLI="$ROOT/bin/naxui-cli"
MODE="quick"
OS="$(uname -s)"
ARCH="$(uname -m)"
WORK=""
WATCH_PID=""
XVFB_PID=""
CHECKS=0
FAILURES=0
RUN_ID="$(date '+%Y%m%d-%H%M%S')-$$"
EVIDENCE="$ROOT/test-results/cli/$RUN_ID"

usage() {
    cat <<'EOF'
Usage: tests/cli/naxui_cli_smoke.sh [--quick|--full]

  --quick  Exercise init/doctor/test discovery and negative paths.
  --full   Also build/run templates, take native snapshots, and verify watch
           rebuild plus child cleanup. On Linux, full mode uses Xvfb when
           available.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --quick) MODE="quick"; shift ;;
        --full) MODE="full"; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'error: unknown smoke option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

mkdir -p "$EVIDENCE"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/naxui-cli-smoke.XXXXXX")"

log() {
    printf '%s\n' "$*" | tee -a "$EVIDENCE/run.log"
}

record_fail() {
    FAILURES=$((FAILURES + 1))
    printf 'FAIL: %s\n' "$*" | tee -a "$EVIDENCE/assertions.log"
}

record_check() {
    printf 'PASS: %s\n' "$*" | tee -a "$EVIDENCE/assertions.log"
}

run() {
    local name="$1"
    shift
    local logfile="$EVIDENCE/$name.log"
    printf '\n$ %s\n' "$*" >>"$EVIDENCE/commands.log"
    "$@" >"$logfile" 2>&1
    local rc=$?
    printf '%-34s exit=%s\n' "$name" "$rc" >>"$EVIDENCE/summary.txt"
    printf '%-34s exit=%s\n' "$name" "$rc"
    return "$rc"
}

assert_zero() {
    local label="$1"
    local rc="$2"
    CHECKS=$((CHECKS + 1))
    if [[ "$rc" -eq 0 ]]; then
        record_check "$label exit 0"
    else
        record_fail "$label expected exit 0, got $rc"
    fi
}

assert_nonzero() {
    local label="$1"
    local rc="$2"
    CHECKS=$((CHECKS + 1))
    if [[ "$rc" -ne 0 ]]; then
        record_check "$label failed closed (exit $rc)"
    else
        record_fail "$label unexpectedly exited 0"
    fi
}

assert_file() {
    local label="$1"
    local path="$2"
    CHECKS=$((CHECKS + 1))
    if [[ -f "$path" ]]; then
        record_check "$label exists: $path"
    else
        record_fail "$label missing: $path"
    fi
}

assert_executable() {
    local label="$1"
    local path="$2"
    CHECKS=$((CHECKS + 1))
    if [[ -x "$path" ]]; then
        record_check "$label is executable: $path"
    else
        record_fail "$label is not executable: $path"
    fi
}

assert_contains() {
    local label="$1"
    local path="$2"
    local needle="$3"
    CHECKS=$((CHECKS + 1))
    if [[ -f "$path" ]] && grep -Fq -- "$needle" "$path"; then
        record_check "$label contains: $needle"
    else
        record_fail "$label does not contain: $needle"
    fi
}

assert_matches() {
    local label="$1"
    local path="$2"
    local pattern="$3"
    CHECKS=$((CHECKS + 1))
    if [[ -f "$path" ]] && grep -Eq -- "$pattern" "$path"; then
        record_check "$label matches: $pattern"
    else
        record_fail "$label does not match: $pattern"
    fi
}

assert_not_contains() {
    local label="$1"
    local path="$2"
    local needle="$3"
    CHECKS=$((CHECKS + 1))
    if [[ -f "$path" ]] && ! grep -Fq -- "$needle" "$path"; then
        record_check "$label does not contain: $needle"
    else
        record_fail "$label unexpectedly contains: $needle"
    fi
}

assert_png() {
    local label="$1"
    local path="$2"
    CHECKS=$((CHECKS + 1))
    if [[ ! -s "$path" ]]; then
        record_fail "$label is missing or empty: $path"
        return
    fi
    local signature
    signature="$(od -An -tx1 -N8 "$path" 2>/dev/null | tr -d '[:space:]')"
    if [[ "$signature" == "89504e470d0a1a0a" ]]; then
        record_check "$label is a non-empty PNG: $path"
    else
        record_fail "$label does not start with a PNG signature: $path"
    fi
}

run_ok() {
    local name="$1"
    shift
    run "$name" "$@"
    local rc=$?
    assert_zero "$name" "$rc"
    return "$rc"
}

run_fail() {
    local name="$1"
    shift
    run "$name" "$@"
    local rc=$?
    assert_nonzero "$name" "$rc"
    return "$rc"
}

cleanup() {
    if [[ -n "$WATCH_PID" ]]; then
        kill -TERM "$WATCH_PID" 2>/dev/null || true
        kill -KILL "$WATCH_PID" 2>/dev/null || true
        wait "$WATCH_PID" 2>/dev/null || true
        WATCH_PID=""
    fi
    if [[ -n "$XVFB_PID" ]]; then
        kill -TERM "$XVFB_PID" 2>/dev/null || true
        wait "$XVFB_PID" 2>/dev/null || true
        XVFB_PID=""
    fi
    if [[ -n "$WORK" ]]; then
        rm -rf -- "$WORK"
    fi
}
trap cleanup EXIT INT TERM

resolve_nax() {
    local candidate=""
    if [[ -n "${NAX_BIN:-}" ]]; then
        candidate="$NAX_BIN"
    elif [[ -n "${NAX_ROOT:-}" ]]; then
        if [[ -x "$NAX_ROOT/build/nax" ]]; then
            candidate="$NAX_ROOT/build/nax"
        elif [[ -x "$NAX_ROOT/build-release/nax.exe" ]]; then
            candidate="$NAX_ROOT/build-release/nax.exe"
        fi
    fi
    if [[ -z "$candidate" ]]; then
        for candidate in "$ROOT/.toolchain/nax-src/build/nax" \
            "$ROOT/.toolchain/nax-src/build-release/nax.exe" \
            "$ROOT/../nax-src/build/nax" \
            "$ROOT/../nax-src/build-release/nax.exe"; do
            [[ -x "$candidate" ]] || continue
            NAX_ROOT="${candidate%/*/*}"
            NAX_BIN="$candidate"
            export NAX_ROOT NAX_BIN
            return 0
        done
        candidate=""
    fi
    if [[ -n "$candidate" ]]; then
        NAX_BIN="$candidate"
        if [[ -z "${NAX_ROOT:-}" ]]; then
            case "$NAX_BIN" in
                */build/nax) NAX_ROOT="${NAX_BIN%/build/nax}" ;;
                */build-release/nax.exe) NAX_ROOT="${NAX_BIN%/build-release/nax.exe}" ;;
            esac
        fi
        export NAX_ROOT NAX_BIN
        return 0
    fi
    return 1
}

if ! resolve_nax || [[ -z "${NAX_BIN:-}" || ! -x "$NAX_BIN" ]]; then
    printf 'error: nax was not found for the CLI smoke test.\n' >&2
    printf 'run scripts/bootstrap-nax.sh, or set NAX_ROOT/NAX_BIN.\n' >&2
    exit 2
fi

if [[ "$MODE" == "full" && "$OS" == "Linux" && -z "${DISPLAY:-}" ]]; then
    if command -v Xvfb >/dev/null 2>&1; then
        Xvfb :99 -screen 0 1280x800x24 >/dev/null 2>&1 &
        XVFB_PID=$!
        export DISPLAY=:99
        sleep 0.5
        log "Xvfb started on :99 (pid=$XVFB_PID)"
    else
        log "SKIP: no Xvfb/display available; native snapshot/watch coverage requires Xvfb on Linux."
    fi
fi

log "naxui-cli smoke mode=$MODE host=$OS/$ARCH"
log "workspace=$WORK"
log "evidence=$EVIDENCE"
log "nax=$NAX_BIN"

run_ok version "$CLI" version
assert_contains "version" "$EVIDENCE/version.log" "naxui-cli "
run_ok help "$CLI" help
assert_contains "help" "$EVIDENCE/help.log" "init"
assert_contains "help" "$EVIDENCE/help.log" "doctor"
assert_contains "help" "$EVIDENCE/help.log" "screenshot"
assert_contains "help" "$EVIDENCE/help.log" "agent"
run_ok init-help "$CLI" init --help
assert_contains "init help" "$EVIDENCE/init-help.log" "--dry-run"
run_ok dev-help "$CLI" dev --help
assert_contains "dev help" "$EVIDENCE/dev-help.log" "--watch"
run_ok doctor-help "$CLI" doctor --help
assert_contains "doctor help" "$EVIDENCE/doctor-help.log" "--json"
run_ok test-help "$CLI" test --help
assert_contains "test help" "$EVIDENCE/test-help.log" "--list"
run_ok screenshot-help "$CLI" screenshot --help
assert_contains "screenshot help" "$EVIDENCE/screenshot-help.log" "--baseline"
assert_contains "screenshot help" "$EVIDENCE/screenshot-help.log" "--max-diff-pixels"
assert_contains "screenshot help" "$EVIDENCE/screenshot-help.log" "native.snapshot_main"
run_ok agent-help "$CLI" agent --help
assert_contains "agent help" "$EVIDENCE/agent-help.log" "capabilities"
assert_contains "agent help" "$EVIDENCE/agent-help.log" "screenshot"
run_ok agent-capabilities "$CLI" agent capabilities
assert_contains "agent capabilities schema" "$EVIDENCE/agent-capabilities.log" \
    '"schemaVersion":1'
assert_contains "agent capabilities ok" "$EVIDENCE/agent-capabilities.log" '"ok":true'
assert_contains "agent capabilities app contract" \
    "$EVIDENCE/agent-capabilities.log" '"--layout-check"'
run_fail unknown-command "$CLI" no-such-command
assert_contains "unknown command stderr" "$EVIDENCE/unknown-command.log" "unknown command"

for template in counter todo desktop; do
    project="$WORK/projects/$template"
    run_ok "init-$template" "$CLI" init "$project" --template "$template" \
        --naxui-root "$ROOT"
    assert_file "init-$template package.toml" "$project/package.toml"
    assert_file "init-$template main.n" "$project/main.n"
    assert_file "init-$template tests/main_test.n" "$project/tests/main_test.n"
    assert_file "init-$template naxui.toml" "$project/naxui.toml"
    assert_file "init-$template .gitignore" "$project/.gitignore"
    assert_file "init-$template README.md" "$project/README.md"
    assert_file "init-$template web.n" "$project/web.n"
    assert_contains "init-$template package name" "$project/package.toml" \
        "name = \"$template\""
    assert_contains "init-$template local dependency" "$project/package.toml" \
        "[dependencies.naxui]"
    assert_contains "init-$template dependency path" "$project/package.toml" \
        "type = \"local\""
    assert_contains "init-$template dependency path value" "$project/package.toml" \
        "path = \"$ROOT\""
    assert_contains "init-$template main imports core" "$project/main.n" \
        "import naxui.core as ui"
    assert_contains "init-$template main imports native" "$project/main.n" \
        "import naxui.native as native"
    assert_contains "init-$template test block" "$project/tests/main_test.n" \
        "test "
    assert_contains "init-$template gitignore build output" "$project/.gitignore" \
        ".naxui/"
    assert_contains "init-$template gitignore logs" "$project/.gitignore" "*.log"
    assert_contains "init-$template README dev command" "$project/README.md" \
        "naxui-cli dev"
    assert_contains "init-$template README test command" "$project/README.md" \
        "naxui-cli test"
    assert_not_contains "init-$template package placeholders" "$project/package.toml" \
        "__PACKAGE_NAME__"
    assert_not_contains "init-$template root placeholders" "$project/main.n" \
        "__NAXUI_ROOT__"

    run_ok "doctor-$template" "$CLI" doctor --project "$project"
    assert_contains "doctor-$template summary" "$EVIDENCE/doctor-$template.log" \
        "0 FAIL"

    run_ok "test-list-$template" "$CLI" test --project "$project" --list
    assert_contains "test-list-$template file" "$EVIDENCE/test-list-$template.log" \
        "tests/main_test.n"
    assert_contains "test-list-$template did not execute" "$EVIDENCE/test-list-$template.log" \
        "not executed"

    if [[ "$MODE" == "full" ]]; then
        run_ok "test-$template" "$CLI" test --project "$project"
        assert_contains "test-$template all passed" "$EVIDENCE/test-$template.log" \
            "All 2 tests passed."

        run_ok "build-$template" "$CLI" dev --project "$project" --build-only
        assert_executable "build-$template binary" "$project/.naxui/build/$template"

        mkdir -p "$project/snaps"
        run_ok "snapshot-$template" "$CLI" dev --project "$project" \
            --snapshot "$project/snaps/$template.png"
        assert_png "snapshot-$template" "$project/snaps/$template.png"
        mkdir -p "$EVIDENCE/snapshots"
        cp "$project/snaps/$template.png" "$EVIDENCE/snapshots/$template.png"
    fi
done

if [[ "$MODE" == "full" ]]; then
    counter_project="$WORK/projects/counter"
    run_ok agent-inspect "$CLI" agent inspect --project "$counter_project"
    assert_contains "agent inspect ok" "$EVIDENCE/agent-inspect.log" '"ok":true'
    assert_contains "agent inspect package name" "$EVIDENCE/agent-inspect.log" \
        '"name":"counter"'
    assert_contains "agent inspect dependency version" \
        "$EVIDENCE/agent-inspect.log" '"dependencyVersion":"'
    run_ok agent-validate "$CLI" agent validate --project "$counter_project"
    assert_contains "agent validate layout check" "$EVIDENCE/agent-validate.log" \
        '"layoutCheck":true'
    run_ok agent-describe "$CLI" agent describe --project "$counter_project" \
        --width 480 --height 620
    assert_contains "agent describe root box" "$EVIDENCE/agent-describe.log" \
        '"root":{"kind":"column"'
    assert_contains "agent describe width" "$EVIDENCE/agent-describe.log" \
        '{"width":480,"height":620'
    printf "import testing\ntest 'extra smoke test' {\n    testing.assert(1 == 1)\n}\n" \
        >"$counter_project/tests/extra_test.n"
    run_ok agent-test "$CLI" agent test --project "$counter_project"
    assert_contains "agent test aggregates all files" \
        "$EVIDENCE/agent-test.log" '"passed":3'
    assert_contains "agent test reports no failures" \
        "$EVIDENCE/agent-test.log" '"failed":0'

    mkdir -p "$EVIDENCE/snapshots"
    run_ok screenshot-counter "$CLI" screenshot "$counter_project" \
        --out "$EVIDENCE/snapshots/counter-cli.png" --width 480 --height 620
    assert_png "screenshot counter" "$EVIDENCE/snapshots/counter-cli.png"
    assert_contains "screenshot counter size" "$EVIDENCE/screenshot-counter.log" \
        "480x620"
    run_ok agent-screenshot "$CLI" agent screenshot --project "$counter_project" \
        --out "$EVIDENCE/snapshots/counter-cli.json.png" \
        --width 480 --height 620 \
        --baseline "$EVIDENCE/snapshots/counter-cli.png"
    assert_contains "agent screenshot baseline matches" \
        "$EVIDENCE/agent-screenshot.log" '"match":true'
    assert_contains "agent screenshot envelope ok" \
        "$EVIDENCE/agent-screenshot.log" '"ok":true'
    run_fail agent-screenshot-mismatch "$CLI" agent screenshot \
        --project "$counter_project" \
        --out "$EVIDENCE/snapshots/counter-cli-small.png" \
        --width 360 --height 620 \
        --baseline "$EVIDENCE/snapshots/counter-cli.png"
    assert_contains "agent screenshot size mismatch" \
        "$EVIDENCE/agent-screenshot-mismatch.log" '"code":"baseline-size-mismatch"'
    assert_contains "agent screenshot failure envelope" \
        "$EVIDENCE/agent-screenshot-mismatch.log" '"ok":false'

    run_ok web-build-counter "$CLI" dev --project "$WORK/projects/counter" \
        --web --build-only
    assert_executable "web-build-counter binary" \
        "$WORK/projects/counter/.naxui/build/counter-web"
    assert_contains "web-build-counter URL" "$EVIDENCE/web-build-counter.log" \
        "http://127.0.0.1:8080/"
fi

run_ok doctor-json "$CLI" doctor --project "$WORK/projects/counter" --json
assert_contains "doctor JSON ok field" "$EVIDENCE/doctor-json.log" '"ok":true'
assert_contains "doctor JSON checks field" "$EVIDENCE/doctor-json.log" '"checks":'
assert_contains "doctor JSON blockers field" "$EVIDENCE/doctor-json.log" '"blockers":'
run_ok test-json "$CLI" test --project "$WORK/projects/counter" --list --json
assert_contains "test JSON ok field" "$EVIDENCE/test-json.log" '"ok":true'
assert_contains "test JSON schema field" "$EVIDENCE/test-json.log" '"schemaVersion":1'
assert_contains "test JSON files field" "$EVIDENCE/test-json.log" '"files":'
assert_contains "test JSON list summary field" "$EVIDENCE/test-json.log" \
    '"summary":{"files":'
assert_contains "test JSON blockers field" "$EVIDENCE/test-json.log" '"blockers":'
if [[ "$MODE" == "full" ]]; then
    run_ok test-json-execute "$CLI" test --project "$WORK/projects/counter" --json
    assert_contains "test execute JSON ok field" \
        "$EVIDENCE/test-json-execute.log" '"ok":true'
    CHECKS=$((CHECKS + 1))
    if [[ "$(head -c 1 "$EVIDENCE/test-json-execute.log")" == "{" ]] &&
        [[ "$(tail -n 1 "$EVIDENCE/test-json-execute.log")" == *"}" ]]; then
        record_check "test execute JSON output is pure JSON"
    else
        record_fail "test execute JSON output contains non-JSON output"
    fi
fi

mkdir -p "$WORK/nonempty"
printf 'preserve me\n' >"$WORK/nonempty/user.txt"
run_fail init-nonempty "$CLI" init "$WORK/nonempty" --template counter \
    --naxui-root "$ROOT"
assert_contains "init nonempty diagnostics" "$EVIDENCE/init-nonempty.log" \
    "is not empty"
assert_contains "init nonempty preserves user file" "$WORK/nonempty/user.txt" \
    "preserve me"

force_project="$WORK/force-project"
mkdir -p "$force_project"
printf 'keep force file\n' >"$force_project/user.txt"
run_ok init-force "$CLI" init "$force_project" --template counter \
    --naxui-root "$ROOT" --force
assert_contains "init force preserves unknown file" "$force_project/user.txt" \
    "keep force file"

dry_project="$WORK/dry-project"
run_ok init-dry-run "$CLI" init "$dry_project" --template todo \
    --naxui-root "$ROOT" --dry-run
assert_not_contains "dry run does not write package.toml" \
    "$EVIDENCE/init-dry-run.log" "created $dry_project/package.toml"
CHECKS=$((CHECKS + 1))
if [[ ! -e "$dry_project" ]]; then
    record_check "dry run did not create target"
else
    record_fail "dry run created target: $dry_project"
fi

mkdir -p "$WORK/not-naxui"
printf 'name = "not-naxui"\n' >"$WORK/not-naxui/package.toml"
run_fail init-bad-root "$CLI" init "$WORK/bad-root-project" --template counter \
    --naxui-root "$WORK/not-naxui"
assert_contains "bad NaxUI root diagnostics" "$EVIDENCE/init-bad-root.log" \
    "is not a NaxUI checkout"
run_fail doctor-bad-root "$CLI" doctor --project "$WORK/projects/counter" \
    --naxui-root "$WORK/not-naxui"
assert_contains "doctor bad root diagnostics" "$EVIDENCE/doctor-bad-root.log" \
    "is not a NaxUI checkout"

run_fail doctor-missing-nax env NAX_BIN="$WORK/missing-nax" "$CLI" doctor \
    --project "$WORK/projects/counter"
assert_contains "missing nax diagnostics" "$EVIDENCE/doctor-missing-nax.log" \
    "does not exist"
run_fail test-missing-nax env NAX_BIN="$WORK/missing-nax" "$CLI" test \
    --project "$WORK/projects/counter"
assert_contains "missing nax test diagnostics" "$EVIDENCE/test-missing-nax.log" \
    "nax is not executable"

mkdir -p "$WORK/no-package"
run_fail doctor-no-package "$CLI" doctor --project "$WORK/no-package"
assert_contains "missing package doctor diagnostics" "$EVIDENCE/doctor-no-package.log" \
    "no package.toml"
run_fail test-no-package "$CLI" test --project "$WORK/no-package"
assert_contains "missing package test diagnostics" "$EVIDENCE/test-no-package.log" \
    "no package.toml"

mkdir -p "$WORK/bad-package"
printf 'name =\nversion = "0.1.0"\ntype = "bin"\n' >"$WORK/bad-package/package.toml"
run_fail doctor-bad-package "$CLI" doctor --project "$WORK/bad-package" --json
assert_contains "bad package diagnostics" "$EVIDENCE/doctor-bad-package.log" \
    "has no name"
assert_contains "bad package JSON ok field" "$EVIDENCE/doctor-bad-package.log" \
    '"ok":false'
assert_contains "bad package JSON blockers field" "$EVIDENCE/doctor-bad-package.log" \
    '"blockers":['

mkdir -p "$WORK/no-tests"
printf 'name = "no_tests"\nversion = "0.1.0"\ntype = "bin"\n' \
    >"$WORK/no-tests/package.toml"
run_fail test-no-tests "$CLI" test --project "$WORK/no-tests"
assert_contains "no tests diagnostics" "$EVIDENCE/test-no-tests.log" \
    "no test files found"

run_fail agent-unknown "$CLI" agent no-such-command
assert_contains "agent unknown command" "$EVIDENCE/agent-unknown.log" \
    "unknown agent command"
run_fail agent-unknown-option "$CLI" agent inspect --nope
assert_contains "agent unknown option" "$EVIDENCE/agent-unknown-option.log" \
    "unknown option for agent"
run_fail screenshot-no-package "$CLI" screenshot "$WORK/no-package"
assert_contains "screenshot missing package" "$EVIDENCE/screenshot-no-package.log" \
    "no package.toml"
run_fail screenshot-bad-width "$CLI" screenshot "$WORK/projects/counter" --width 12px
assert_contains "screenshot bad width" "$EVIDENCE/screenshot-bad-width.log" \
    "--width must be a positive integer"
run_fail agent-bad-project "$CLI" agent inspect --project "$WORK/no-package"
assert_contains "agent bad project" "$EVIDENCE/agent-bad-project.log" \
    "no package.toml"

run_fail doctor-unsupported-host env NAXUI_CLI_TEST_HOST_OS=Plan9 \
    NAXUI_CLI_TEST_HOST_ARCH=sparc "$CLI" doctor --project "$WORK/projects/counter"
assert_contains "unsupported host diagnostics" "$EVIDENCE/doctor-unsupported-host.log" \
    "unsupported host"

if [[ "$MODE" == "full" ]]; then
    run_ok test-filter-counter "$CLI" test --project "$WORK/projects/counter" \
        --filter "tests/main_test.n"
    assert_contains "test filter runs matching file" \
        "$EVIDENCE/test-filter-counter.log" "All 2 tests passed."

    bad_test_project="$WORK/projects/bad-test"
    run_ok init-bad-test "$CLI" init "$bad_test_project" --template counter \
        --naxui-root "$ROOT"
    printf "\ntest 'intentional smoke failure' {\n    testing.assert(1 == 2)\n}\n" \
        >>"$bad_test_project/tests/main_test.n"
    run_fail test-bad-test "$CLI" test --project "$bad_test_project"
    assert_contains "bad test reports file" "$EVIDENCE/test-bad-test.log" \
        "tests/main_test.n"
    assert_contains "bad test reports failure" "$EVIDENCE/test-bad-test.log" \
        "1 failed"

    bad_build_project="$WORK/projects/bad-build"
    run_ok init-bad-build "$CLI" init "$bad_build_project" --template counter \
        --naxui-root "$ROOT"
    printf '\nfn broken_type():int {\n    return "not an int"\n}\n' \
        >>"$bad_build_project/main.n"
    run_fail build-bad-source "$CLI" dev --project "$bad_build_project" --build-only
    assert_contains "build failure keeps Nax diagnostics" \
        "$EVIDENCE/build-bad-source.log" "type inconsistency"
    assert_contains "build failure names source file" \
        "$EVIDENCE/build-bad-source.log" "main.n"

    run_ok checkout-one-suite "$CLI" test --project "$ROOT" \
        --filter "tests/tests.n"
    assert_matches "checkout suite passes" "$EVIDENCE/checkout-one-suite.log" \
        'All [0-9]+ tests passed\.'

    if [[ -n "$XVFB_PID" || "$OS" == "Darwin" || -n "${DISPLAY:-}" ]]; then
        watch_project="$WORK/projects/counter"
        watch_log="$EVIDENCE/watch.log"
        "$CLI" dev --project "$watch_project" --watch --interval-ms 400 \
            >"$watch_log" 2>&1 &
        WATCH_PID=$!
        watch_started=0
        tries=0
        while [[ "$tries" -lt 360 ]]; do
            if grep -Fq "dev: watching for changes" "$watch_log" 2>/dev/null; then
                watch_started=1
                break
            fi
            if ! kill -0 "$WATCH_PID" 2>/dev/null; then
                break
            fi
            sleep 0.25
            tries=$((tries + 1))
        done
        CHECKS=$((CHECKS + 1))
        if [[ "$watch_started" -eq 1 ]]; then
            record_check "watch mode started"
        else
            record_fail "watch mode did not report a running child"
        fi

        first_app_pid="$(sed -n 's/.*pid=\([0-9][0-9]*\).*/\1/p' "$watch_log" | tail -n 1)"
        printf '\n// naxui-cli smoke rebuild\n' >>"$watch_project/main.n"
        rebuilt=0
        tries=0
        while [[ "$tries" -lt 480 ]]; do
            launches="$(grep -c 'dev: watching for changes' "$watch_log" 2>/dev/null || true)"
            if [[ "$launches" -ge 2 ]]; then
                rebuilt=1
                break
            fi
            if ! kill -0 "$WATCH_PID" 2>/dev/null; then
                break
            fi
            sleep 0.25
            tries=$((tries + 1))
        done
        CHECKS=$((CHECKS + 1))
        if [[ "$rebuilt" -eq 1 ]]; then
            record_check "watch rebuilt after source change"
        else
            record_fail "watch did not rebuild after source change"
        fi

        second_app_pid="$(sed -n 's/.*pid=\([0-9][0-9]*\).*/\1/p' "$watch_log" | tail -n 1)"
        CHECKS=$((CHECKS + 1))
        if [[ -n "$first_app_pid" && -n "$second_app_pid" && "$first_app_pid" != "$second_app_pid" ]]; then
            record_check "watch restarted with a new child pid"
        else
            record_fail "watch did not restart with a new child pid"
        fi

        kill -TERM "$WATCH_PID" 2>/dev/null || true
        wait "$WATCH_PID" 2>/dev/null || true
        WATCH_PID=""
        sleep 1
        orphan=0
        if [[ -n "$second_app_pid" ]] && kill -0 "$second_app_pid" 2>/dev/null; then
            orphan=1
        fi
        CHECKS=$((CHECKS + 1))
        if [[ "$orphan" -eq 0 ]]; then
            record_check "watch cleanup left no orphan child"
        else
            record_fail "watch cleanup left an orphan child pid=$second_app_pid"
        fi
    else
        log "SKIP: no native display/Xvfb available for watch smoke"
    fi
fi

log "naxui-cli smoke complete: mode=$MODE checks=$CHECKS failures=$FAILURES"
log "evidence=$EVIDENCE"
if [[ "$FAILURES" -ne 0 ]]; then
    exit 1
fi
exit 0
