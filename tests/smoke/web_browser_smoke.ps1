<#
.SYNOPSIS
    Real-browser interaction and a11y smoke for the Windows Web target.

.DESCRIPTION
    Builds web_counter, todo, web_scroll, web_e2e, web_rtl_transform,
    web_layout_primitives, web_svg, web_events,
    web_widgets, controls_wave1, web_auth, web_overlays, tooltip, rich_text,
    rich_editor and web_color_emoji
    for Windows,
    starts each real Nax HTTP server through the shared Playwright fixture, and
    drives the installed Microsoft Edge through Playwright's msedge channel in
    headless mode.  The specs verify page load, counter/todo interaction,
    controlled and multiline form input, focus/caret, scroll POSTs,
    sizing/alignment, ARIA attributes, login/logout, CSRF, session rotation and
    restart persistence.

    It fails closed with the exact missing prerequisite when Node, Playwright or
    Edge is absent; it never substitutes a mock browser.
#>
param(
    [string]$BinDir,
    [string]$OutDir,
    [string]$Project = 'edge-real'
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $Root
if (-not $BinDir) { $BinDir = Join-Path $Root 'build-win\web' }
if (-not $OutDir) { $OutDir = Join-Path $Root 'build-win\smoke\web-browser' }
New-Item -ItemType Directory -Force -Path $BinDir, $OutDir | Out-Null

$node = Get-Command node -ErrorAction SilentlyContinue
if (-not $node) {
    Write-Host 'SKIP Web browser E2E: Node.js is required; install Node 20+ and rerun.'
    exit 2
}
$npm = Get-Command npm -ErrorAction SilentlyContinue
if (-not $npm) {
    Write-Host 'SKIP Web browser E2E: npm is required; install Node 20+ and rerun.'
    exit 2
}
if (-not (Test-Path -LiteralPath (Join-Path $Root 'node_modules\.bin\playwright.cmd'))) {
    Write-Host 'SKIP Web browser E2E: Playwright is not installed; run "npm ci" from the repo root.'
    exit 2
}

$edgeCandidates = @()
if ($env:NAXUI_EDGE_PATH) { $edgeCandidates += $env:NAXUI_EDGE_PATH }
$programFilesX86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
if ($programFilesX86) { $edgeCandidates += (Join-Path $programFilesX86 'Microsoft\Edge\Application\msedge.exe') }
if ($env:ProgramFiles) { $edgeCandidates += (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe') }
$edge = $edgeCandidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if (-not $edge) {
    Write-Host 'SKIP Web browser E2E: Microsoft Edge was not found; install Edge or set NAXUI_EDGE_PATH to msedge.exe.'
    exit 2
}

$builds = @(
    @('examples/web_counter/web_counter.n', 'web_counter.exe'),
    @('examples/todo/todo.n', 'todo.exe'),
    @('tests/web_scroll/web_scroll.n', 'web_scroll.exe'),
    @('tests/web_e2e/web_e2e.n', 'web_e2e.exe'),
    @('tests/web_events/web_events.n', 'web_events.exe'),
    @('tests/web_rtl_transform/web_rtl_transform.n', 'web_rtl_transform.exe'),
    @('tests/web_layout_primitives/web_layout_primitives.n', 'web_layout_primitives.exe'),
    @('tests/web_svg/web_svg.n', 'web_svg.exe'),
    @('tests/web_widgets/web_widgets.n', 'web_widgets.exe'),
    @('tests/web_widgets/controls_wave1_fixture/controls_wave1_fixture.n', 'controls_wave1.exe'),
    @('tests/web_auth/web_auth.n', 'web_auth.exe'),
    @('tests/web_overlays/web_overlays.n', 'web_overlays.exe'),
    @('examples/tooltip/tooltip.n', 'tooltip.exe'),
    @('examples/rich_text/rich_text.n', 'rich_text.exe'),
    @('examples/rich_editor/rich_editor.n', 'rich_editor.exe'),
    @('examples/markdown/markdown.n', 'markdown.exe'),
    @('tests/web_color_emoji/web_color_emoji.n', 'web_color_emoji.exe')
)
foreach ($build in $builds) {
    $out = Join-Path $BinDir $build[1]
    & (Join-Path $Root 'scripts\build-web.ps1') -Source $build[0] -Output $out
    if ($LASTEXITCODE -ne 0) { throw "failed to build $($build[0])" }
}

$env:NAXUI_REAL_CHROMIUM = '1'
$env:NAXUI_WEB_BIN_DIR = (Resolve-Path -LiteralPath $BinDir).Path
$log = Join-Path $OutDir 'playwright.log'
$pwOut = Join-Path $OutDir 'playwright.out.txt'
$pwErr = Join-Path $OutDir 'playwright.err.txt'
$env:FORCE_COLOR = $null
$env:NO_COLOR = $null
$cli = Join-Path $Root 'node_modules\@playwright\test\cli.js'
Write-Host "== Playwright project $Project using Edge at $edge =="
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $node.Source
$psi.Arguments = "`"$cli`" test --project $Project"
$psi.WorkingDirectory = $Root
$psi.UseShellExecute = $false
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$pw = [System.Diagnostics.Process]::Start($psi)
$stdout = $pw.StandardOutput.ReadToEnd()
$stderr = $pw.StandardError.ReadToEnd()
$pw.WaitForExit()
$exitCode = $pw.ExitCode
$text = $stdout + $stderr
Set-Content -LiteralPath $pwOut -Value $stdout -Encoding UTF8
Set-Content -LiteralPath $pwErr -Value $stderr -Encoding UTF8
Set-Content -LiteralPath $log -Value $text -Encoding UTF8
Write-Host $text
Write-Host "Playwright exit code: $exitCode"
if ($exitCode -ne 0) {
    Write-Host "SUMMARY FAIL (see $log)"
    exit 1
}
Write-Host 'SUMMARY PASS: Edge loaded the real Nax HTTP servers and all interaction/a11y assertions passed'
exit 0
