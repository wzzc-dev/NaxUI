<#
.SYNOPSIS
    Build a NaxUI Web example or fixture for Windows x86_64.

.DESCRIPTION
    The Web backend is a real Nax HTTP server.  This script compiles the Nax
    source with the pinned compiler's internal COFF/PE linker; no WSL, Linux
    cross-build or browser is involved at build time.
#>
param(
    [string]$Source,
    [string]$Output,
    [string]$NaxSrc
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $Root

if (-not $NaxSrc) {
    $NaxSrc = if ($env:NAX_SRC) { $env:NAX_SRC } else { Join-Path $Root '.toolchain\nax-src' }
}
$nax = Join-Path $NaxSrc 'build-release\nax.exe'
if (-not (Test-Path -LiteralPath $nax)) {
    throw "Nax compiler not found at $nax. Run scripts/bootstrap-nax.ps1 first."
}

$msys = 'C:\msys64\ucrt64\bin'
if (Test-Path -LiteralPath $msys) { $env:PATH = "$msys;$env:PATH" }
$env:NAX_ROOT = (Resolve-Path -LiteralPath $NaxSrc).Path

if (-not $Source) { $Source = 'examples/web_counter/web_counter.n' }
if (-not (Test-Path -LiteralPath $Source)) { throw "missing Web source: $Source" }
if (-not $Output) {
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($Source)
    $Output = Join-Path $Root "build-win\web\$stem.exe"
}
if (-not $Output.EndsWith('.exe')) { $Output += '.exe' }
$outDir = Split-Path -Parent $Output
if ($outDir) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }

Write-Host "== nax build $Source =="
& $nax build --target windows_amd64 -o $Output $Source
if ($LASTEXITCODE -ne 0) { throw "nax build failed for $Source" }
if (-not (Test-Path -LiteralPath $Output)) { throw "nax build did not produce $Output" }
Write-Host "built $Output ($((Get-Item -LiteralPath $Output).Length) bytes)"
