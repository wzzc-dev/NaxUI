#!/usr/bin/env python3
"""Add the NaxUI executable to the pinned MyGo benchmark runner."""

from pathlib import Path
import sys


upstream = Path(sys.argv[1]) / "benchmarks/run"
destination = upstream.with_name("naxui-run")
source = (upstream / "main.go").read_text()

replacements = [
    (
        'var frameworks = []string{"mygo", "gpui", "nsh", "zgui", "rune"}',
        'var frameworks = []string{"mygo", "gpui", "naxui"}',
    ),
    (
        '''\t} else {
\t\tcmd = exec.Command("cargo", "build", "--release", "--locked")
\t\tcmd.Dir = filepath.Join(root, "benchmarks", f)
\t}''',
        '''\t} else if f == "naxui" {
\t\tbuildScript := os.Getenv("NAXUI_BENCH_BUILD")
\t\tif buildScript == "" {
\t\t\treturn "", errors.New("NAXUI_BENCH_BUILD is required for the naxui benchmark")
\t\t}
\t\tcmd = exec.Command(buildScript, path, os.Getenv("NAXUI_BENCH_NATIVE_SOURCE"))
\t\tcmd.Dir = os.Getenv("NAXUI_ROOT")
\t} else {
\t\targs := []string{"build", "--release", "--locked"}
\t\tif f == "gpui" && os.Getenv("NAXUI_BENCH_GPUI_SHADERS") == "runtime" {
\t\t\targs = append(args, "--features", "gpui/runtime_shaders")
\t\t}
\t\tcmd = exec.Command("cargo", args...)
\t\tcmd.Dir = filepath.Join(root, "benchmarks", f)
\t}''',
    ),
    (
        '''\tif err := cmd.Run(); err != nil {
\t\treturn "", err
\t}
\tif f != "mygo" {''',
        '''\tif err := cmd.Run(); err != nil {
\t\treturn "", err
\t}
\tif f == "naxui" {
\t\treturn path, nil
\t}
\tif f != "mygo" {''',
    ),
    (
        '''\tif rv := strings.Fields(output(root, "rustc", "--version")); len(rv) >= 2 {
\t\tv["rustc"] = rv[1]
\t}''',
        '''\tif rv := strings.Fields(output(root, "rustc", "--version")); len(rv) >= 2 {
\t\tv["rustc"] = rv[1]
\t}
\tif value := os.Getenv("NAXUI_BENCH_VERSION"); value != "" {
\t\tv["naxui"] = value
\t}''',
    ),
    (
        '''\tres := &Results{
\t\tDate:       time.Now().UTC().Format(time.RFC3339),
\t\tCommit:     output(root, "git", "rev-parse", "HEAD"),''',
        '''\tbenchmarkCommit := output(root, "git", "rev-parse", "HEAD")
\tif benchmarkCommit == "" {
\t\tbenchmarkCommit = os.Getenv("NAXUI_BENCH_MYGO_COMMIT")
\t}
\tres := &Results{
\t\tDate:       time.Now().UTC().Format(time.RFC3339),
\t\tCommit:     benchmarkCommit,''',
    ),
    (
        '''\tFrames     int               `json:"frames"`
\tFrameworks''',
        '''\tFrames     int               `json:"frames"`
\tWarmup     int               `json:"warmup"`
\tIdle       string            `json:"idle"`
\tFrameworks''',
    ),
    (
        '''\t\tFrames:     *frames,
\t\tFrameworks:''',
        '''\t\tFrames:     *frames,
\t\tWarmup:     *warmup,
\t\tIdle:       idle.String(),
\t\tFrameworks:''',
    ),
    (
        '''\tlog.SetPrefix("run: ")

\tselected''',
        '''\tlog.SetPrefix("run: ")
\tif *runs < 1 || *frames < 1 || *warmup < 1 || *idle <= 0 {
\t\tlog.Fatal("runs, frames, warmup and idle must be positive")
\t}
\tif *sceneFilter != "" && *sceneFilter != "counter" && !slices.Contains(animated, *sceneFilter) {
\t\tlog.Fatalf("unknown scene %q", *sceneFilter)
\t}

\tselected''',
    ),
    (
        '''\tflag.Parse()
\tlog.SetFlags''',
        '''\tsceneFilter := flag.String("scene", "", "run only counter, list, grid, or document")
\tbuildDir := flag.String("build-dir", "", "build apps into this directory and exit")
\tflag.Parse()
\tlog.SetFlags''',
    ),
    (
        '''\tbin, err := os.MkdirTemp("", "mygo-comparison-*")
\tif err != nil {
\t\tlog.Fatal(err)
\t}
\tdefer os.RemoveAll(bin)''',
        '''\tvar bin string
\tif *buildDir == "" {
\t\tbin, err = os.MkdirTemp("", "mygo-comparison-*")
\t\tif err != nil {
\t\t\tlog.Fatal(err)
\t\t}
\t\tdefer os.RemoveAll(bin)
\t} else {
\t\tbin = *buildDir
\t\tif !filepath.IsAbs(bin) {
\t\t\tbin = filepath.Join(os.Getenv("NAXUI_BENCH_START_DIR"), bin)
\t\t}
\t\tif err := os.MkdirAll(bin, 0o755); err != nil {
\t\t\tlog.Fatal(err)
\t\t}
\t}''',
    ),
    (
        '''\t// The system checks a program the first time it starts''',
        '''\tif *buildDir != "" {
\t\tlog.Printf("built UI benchmark apps in %s", bin)
\t\treturn
\t}

\t// The system checks a program the first time it starts''',
    ),
    (
        '''\t\t\tm, err := runCounter(paths[f], *idle)''',
        '''\t\t\tif *sceneFilter != "" && *sceneFilter != "counter" {
\t\t\t\tbreak
\t\t\t}
\t\t\tm, err := runCounter(paths[f], *idle)''',
    ),
    (
        '''\t\tfor _, scene := range animated {
\t\t\tfor _, f''',
        '''\t\tfor _, scene := range animated {
\t\t\tif *sceneFilter != "" && *sceneFilter != scene {
\t\t\t\tcontinue
\t\t\t}
\t\t\tfor _, f''',
    ),
    (
        'guard := time.After(3 * time.Minute)',
        'guard := time.After(12 * time.Minute)',
    ),
    (
        '''\t} else if err := os.WriteFile(*out, append(b, '\\n'), 0o644); err != nil {
\t\tlog.Fatal(err)
\t}''',
        '''\t} else if err := os.WriteFile(*out, append(b, '\\n'), 0o644); err != nil {
\t\tlog.Fatal(err)
\t} else {
\t\tlog.Printf("saved UI benchmark results to %s", *out)
\t}''',
    ),
    (
        '''\tcrates := map[string]string{"gpui": "gpui",''',
        '''\tv["gpuiShaders"] = os.Getenv("NAXUI_BENCH_GPUI_SHADERS")
\tcrates := map[string]string{"gpui": "gpui",''',
    ),
]

for old, new in replacements:
    if source.count(old) != 1:
        raise SystemExit(f"pinned MyGo runner no longer matches the NaxUI extension near {old[:60]!r}")
    source = source.replace(old, new, 1)

destination.mkdir(exist_ok=True)
(destination / "main.go").write_text(source)
for platform in upstream.glob("usage_*.go"):
    (destination / platform.name).write_bytes(platform.read_bytes())
