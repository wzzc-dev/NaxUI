<#
.SYNOPSIS
    Real Windows color-emoji pixel smoke for the DirectWrite/D2D text path.

.DESCRIPTION
    Runs the Windows color-emoji snapshot example on the current Windows host,
    requires the DirectWrite/D2D diagnostic, validates a complete 760x600 PNG,
    and classifies pixels in the simple-emoji, VS16, ZWJ-family, surrounding,
    wrapped, and missing-glyph regions.  A GDI-only run is also exercised as a
    fallback check, but it is never accepted as color evidence.
#>
param(
    [string]$Exe,
    [string]$OutDir,
    [string]$Screenshot,
    [switch]$AllowGdiFallback
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $Root

if (-not $Exe) { $Exe = Join-Path $Root 'build-win\color_emoji_windows.exe' }
if (-not $OutDir) { $OutDir = Join-Path $Root 'build-win\smoke\color-emoji' }
if (-not (Test-Path -LiteralPath $Exe)) {
    throw "missing $Exe; run scripts/build-native.ps1 first"
}

$Exe = (Resolve-Path -LiteralPath $Exe).Path
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path

function Pass([string]$message) { Write-Host "PASS $message" }
function Fail([string]$message) { Write-Host "FAIL $message" }
function Assert([bool]$condition, [string]$message) {
    if (-not $condition) { Fail $message; exit 1 }
}

function Restore-Env([string]$name, [string]$value) {
    if ($null -eq $value) {
        Remove-Item "Env:\$name" -ErrorAction SilentlyContinue
    } else {
        Set-Item "Env:\$name" $value
    }
}

function Invoke-Snapshot([string]$dir, [string]$name, [string]$textMode) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $png = Join-Path $dir $name
    $stdout = Join-Path $dir ($name + '.stdout.txt')
    $stderr = Join-Path $dir ($name + '.stderr.txt')
    Remove-Item -LiteralPath $png -ErrorAction SilentlyContinue
    $previous = $env:NAXUI_WINDOWS_TEXT
    try {
        if ($textMode) { $env:NAXUI_WINDOWS_TEXT = $textMode }
        else { Remove-Item Env:\NAXUI_WINDOWS_TEXT -ErrorAction SilentlyContinue }
        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = $Exe
        $startInfo.WorkingDirectory = $dir
        $startInfo.UseShellExecute = $false
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $process = [System.Diagnostics.Process]::Start($startInfo)
        if (-not $process.WaitForExit(30000)) {
            try { $process.Kill() } catch {}
            throw "snapshot process did not exit within 30 seconds"
        }
        $stdoutText = $process.StandardOutput.ReadToEnd()
        $stderrText = $process.StandardError.ReadToEnd()
        $exitCode = $process.ExitCode
        Set-Content -LiteralPath $stdout -Value $stdoutText -Encoding UTF8
        Set-Content -LiteralPath $stderr -Value $stderrText -Encoding UTF8
    } finally {
        Restore-Env 'NAXUI_WINDOWS_TEXT' $previous
    }
    return [pscustomobject]@{
        Path = $png
        Stdout = $stdoutText
        Stderr = $stderrText
        ExitCode = $exitCode
    }
}

function Test-CompletePng([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    $bytes = [System.IO.File]::ReadAllBytes($path)
    if ($bytes.Length -lt 1000) { return $false }
    $signature = $bytes[0] -eq 0x89 -and $bytes[1] -eq 0x50 -and
        $bytes[2] -eq 0x4e -and $bytes[3] -eq 0x47 -and
        $bytes[4] -eq 0x0d -and $bytes[5] -eq 0x0a -and
        $bytes[6] -eq 0x1a -and $bytes[7] -eq 0x0a
    $iend = $bytes.Length -ge 12 -and
        $bytes[$bytes.Length - 8] -eq 0x49 -and
        $bytes[$bytes.Length - 7] -eq 0x45 -and
        $bytes[$bytes.Length - 6] -eq 0x4e -and
        $bytes[$bytes.Length - 5] -eq 0x44 -and
        $bytes[$bytes.Length - 4] -eq 0xae -and
        $bytes[$bytes.Length - 3] -eq 0x42 -and
        $bytes[$bytes.Length - 2] -eq 0x60 -and
        $bytes[$bytes.Length - 1] -eq 0x82
    return $signature -and $iend
}

function Measure-Crop($image, [string]$name, [int]$x0, [int]$y0, [int]$x1, [int]$y1) {
    $counts = @{ pixels = 0; saturated = 0; yellow = 0; blue = 0; red = 0; green = 0 }
    for ($y = $y0; $y -lt $y1; $y++) {
        for ($x = $x0; $x -lt $x1; $x++) {
            $i = $y * $image.Stride + $x * 4
            $b = $image.Bytes[$i]
            $g = $image.Bytes[$i + 1]
            $r = $image.Bytes[$i + 2]
            $high = [Math]::Max($r, [Math]::Max($g, $b))
            $low = [Math]::Min($r, [Math]::Min($g, $b))
            $counts.pixels++
            if (($high - $low) -gt 35 -and $high -gt 80) { $counts.saturated++ }
            if ($r -gt 140 -and $g -gt 90 -and $b -lt 120 -and
                ($r - $b) -gt 45 -and ($g - $b) -gt 25) { $counts.yellow++ }
            if ($b -gt 90 -and ($b - $r) -gt 35 -and ($b - $g) -gt 15) {
                $counts.blue++
            }
            if (($r -gt 120 -and $g -gt 80 -and $b -lt 110 -and
                 ($r - $b) -gt 30 -and ($g - $b) -gt 15) -or
                ($r -gt 120 -and ($r - $g) -gt 60 -and ($r - $b) -gt 30)) {
                $counts.red++
            }
            if ($g -gt 120 -and ($g - $r) -gt 25 -and ($g - $b) -gt 25) {
                $counts.green++
            }
        }
    }
    Write-Host ("crop={0} pixels={1} saturated={2} yellow={3} blue={4} red={5} green={6}" -f
        $name, $counts.pixels, $counts.saturated, $counts.yellow,
        $counts.blue, $counts.red, $counts.green)
    return $counts
}

function Load-Image([string]$path) {
    Add-Type -AssemblyName System.Drawing
    $bitmap = [System.Drawing.Bitmap]::FromFile($path)
    $rect = New-Object System.Drawing.Rectangle 0, 0, $bitmap.Width, $bitmap.Height
    $data = $bitmap.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly,
        [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $bytes = New-Object byte[] ($data.Stride * $data.Height)
    [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
    $bitmap.UnlockBits($data)
    $result = @{
        Width = $bitmap.Width
        Height = $bitmap.Height
        Stride = $data.Stride
        Bytes = $bytes
    }
    $bitmap.Dispose()
    return $result
}

$exeBytes = [System.IO.File]::ReadAllBytes($Exe)
$exeText = [System.Text.Encoding]::ASCII.GetString($exeBytes)
foreach ($marker in @('directwrite-d2d-color', 'D2D1CreateFactory',
                       'DWriteCreateFactory',
                       'D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT',
                       'using GDI text fallback')) {
    Assert ($exeText.Contains($marker)) "backend marker missing: $marker"
}
Pass 'static DirectWrite/D2D marker checks (not accepted as pixel evidence alone)'

$runDir = Join-Path $OutDir 'directwrite'
$run = Invoke-Snapshot $runDir 'naxui-color-emoji-windows.png' $null
Assert ($run.ExitCode -eq 0) "DirectWrite snapshot exited $($run.ExitCode)"
Assert (Test-CompletePng $run.Path) "DirectWrite snapshot PNG is missing or incomplete"
if ($run.Stderr -notmatch 'directwrite-d2d-color active') {
    if (-not $AllowGdiFallback) {
        Fail "DirectWrite diagnostic missing; stderr: $($run.Stderr.Trim())"
        exit 1
    }
    Write-Host 'SKIP DirectWrite/D2D evidence: -AllowGdiFallback permits a diagnostic-only run'
} else {
    Pass "DirectWrite diagnostic: $($run.Stderr.Trim())"

    $image = Load-Image $run.Path
    Assert ($image.Width -eq 760 -and $image.Height -eq 600) `
        "snapshot dimensions $($image.Width)x$($image.Height), expected 760x600"

    $simple = Measure-Crop $image 'simple-emoji' 290 168 350 210
    $vs16 = Measure-Crop $image 'vs16-heart' 460 168 530 210
    $family = Measure-Crop $image 'zwj-family' 260 220 320 268
    $surround = Measure-Crop $image 'surrounding-text' 290 276 400 312
    $wrapped = Measure-Crop $image 'wrapped-line' 245 316 315 350
    $missing = Measure-Crop $image 'missing-glyph' 60 405 700 450

    Assert ($simple.yellow -ge 50 -and $simple.saturated -ge 100) `
        'simple emoji crop lacks expected yellow color pixels'
    Assert ($vs16.red -ge 50 -and $vs16.saturated -ge 80) `
        'VS16 crop lacks expected red color pixels'
    Assert ($family.saturated -ge 100 -and $family.blue -ge 20) `
        'ZWJ family crop lacks expected colored pixels'
    Assert ($surround.saturated -ge 100) `
        'surrounding CJK/Latin crop lacks a visible emoji run'
    Assert ($wrapped.saturated -ge 100) `
        'wrapped line crop lacks a visible emoji run'
    Assert ($missing.saturated -lt 10) `
        'missing-glyph crop contains invented saturated color'
    Pass 'real DirectWrite/D2D color pixels: simple, VS16, ZWJ, surrounding, wrapped'
    Pass 'missing-glyph fallback invents no colored box'

    $screenshotPath = if ($Screenshot) { $Screenshot } else { $null }
    if ($screenshotPath) {
        $parent = Split-Path -Parent (Join-Path $Root $screenshotPath)
        if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
        Copy-Item -LiteralPath $run.Path -Destination (Join-Path $Root $screenshotPath) -Force
        $saved = Join-Path $Root $screenshotPath
        $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $saved).Hash
        $size = (Get-Item -LiteralPath $saved).Length
        Pass "saved screenshot $saved bytes=$size sha256=$hash"
    }
}

$fallbackDir = Join-Path $OutDir 'gdi-fallback'
$fallback = Invoke-Snapshot $fallbackDir 'naxui-color-emoji-windows.png' 'gdi'
Assert ($fallback.ExitCode -eq 0) "GDI fallback snapshot exited $($fallback.ExitCode)"
Assert ($fallback.Stderr -match 'NAXUI_WINDOWS_TEXT=gdi selected') `
    "GDI fallback diagnostic missing: $($fallback.Stderr.Trim())"
Assert (Test-CompletePng $fallback.Path) 'GDI fallback snapshot PNG is missing or incomplete'
Pass 'GDI text fallback remains available (not counted as color evidence)'

Write-Host 'SUMMARY PASS'
