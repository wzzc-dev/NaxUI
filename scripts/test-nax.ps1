<#
.SYNOPSIS
    Run the pinned Nax test suites on Windows.

.DESCRIPTION
    `nax test` compiles and runs each suite natively on the Windows host. The
    two files stay separate because the pinned compiler's per-closure SSA
    ceiling is 255 variables, the same reason scripts/test-nax.sh splits them.
#>
param(
    [string]$NaxSrc,
    # CI runs one job per shard and names the suites that shard owns; without
    # -Suite every suite runs, as documented for local use.
    [string[]]$Suite = @()
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $Root
if (-not $NaxSrc) {
    $NaxSrc = if ($env:NAX_SRC) { $env:NAX_SRC } else { Join-Path $Root '.toolchain\nax-src' }
}

$gcc = Get-Command gcc -ErrorAction SilentlyContinue
$msys = if ($gcc) { Split-Path $gcc.Source } elseif (Test-Path 'C:\msys64\ucrt64\bin') { 'C:\msys64\ucrt64\bin' } else { $null }
if (-not $msys) { throw 'MSYS2 UCRT64 is required for nax.exe; install it with: winget install MSYS2.MSYS2' }
$env:PATH = "$msys;$env:PATH"
$env:NAX_ROOT = (Resolve-Path $NaxSrc).Path
$nax = Join-Path $env:NAX_ROOT 'build-release\nax.exe'
if (-not (Test-Path $nax)) { throw "missing $nax; run scripts/bootstrap-nax.ps1 first" }

$suites = @('tests/tests.n', 'tests/keyboard/keyboard.n', 'tests/events/events.n', 'tests/rich_text/rich_text.n', 'tests/markdown/markdown.n', 'tests/rich_editor/rich_editor.n', 'tests/alignment/alignment.n', 'tests/layout_primitives/layout_primitives.n', 'tests/web_layout_primitives/serializer/serializer.n', 'tests/rtl_transform/rtl_transform.n', 'tests/float_constants/float_constants.n', 'tests/widgets/widgets.n', 'tests/controls_wave1/controls_wave1.n', 'tests/web_widgets/controls_wave1/controls_wave1.n', 'tests/overlays/overlays.n', 'tests/tooltip/tooltip.n', 'tests/visuals/visuals.n', 'tests/accessibility_labels/accessibility_labels.n', 'tests/desktop/desktop.n', 'tests/multiwindow/multiwindow.n', 'tests/desktop_shell/desktop_shell.n', 'tests/desktop_lifecycle/desktop_lifecycle.n', 'tests/svg/svg.n', 'tests/fuzz/fuzz.n')
if ($Suite.Count -gt 0) { $suites = $Suite }
foreach ($suite in $suites) {
    Write-Host "== $suite =="
    $log = Join-Path ([IO.Path]::GetTempPath()) ("naxui-nax-test-" + [guid]::NewGuid().ToString('N') + '.log')
    & $nax test $suite 2>&1 | Tee-Object -FilePath $log
    $status = $LASTEXITCODE
    if ($status -ne 0) {
        throw "nax test failed for $suite (exit $status); captured output: $log"
    }

    $lines = ([IO.File]::ReadAllText($log)) -split "\r?\n"
    $assertionFailures = @($lines | Where-Object {
        $_ -match 'FAILED\s*$' -or
        $_ -match 'testing\.ASSERTION_FAILED' -or
        $_ -match '[1-9][0-9]* failed\.'
    })
    if ($assertionFailures.Count -gt 0) {
        $assertionFailures | ForEach-Object { Write-Host $_ }
        throw "nax test reported assertion failures for $suite; captured output: $log"
    }
    Remove-Item -LiteralPath $log -Force
}
Write-Host 'all Nax suites passed'
