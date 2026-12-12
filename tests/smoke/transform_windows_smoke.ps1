<#
.SYNOPSIS
    Windows transform snapshot smoke for the Win32/DIB backend.

.DESCRIPTION
    Runs the real transform probe offscreen through the Win32/DIB raster path,
    requires a complete 640x560 PNG, and samples the translated, rotated,
    scaled, nested and clipped geometry plus the transformed button fill.
    This is runtime pixel evidence for the headless Windows backend; it does
    not claim an interactive desktop click/window run.
#>
param(
    [string]$Exe,
    [string]$OutDir,
    [string]$Screenshot
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $Root

if (-not $Exe) {
    $Exe = Join-Path $Root 'build-win\transform_probe.exe'
}
if (-not $OutDir) {
    $OutDir = Join-Path $Root 'build-win\smoke\transform'
}
if (-not $Screenshot) {
    $Screenshot = 'docs/screenshots/windows/native-transform-probe.png'
}
if (-not (Test-Path -LiteralPath $Exe)) {
    throw "missing $Exe; run scripts/build-native.ps1 first"
}
$Exe = (Resolve-Path -LiteralPath $Exe).Path
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path

$failures = @()
function Pass([string]$message) {
    Write-Host "PASS $message"
}
function Fail([string]$message) {
    Write-Host "FAIL $message"
    $script:failures += $message
}

function Test-CompletePng([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) {
        return $false
    }
    $bytes = [System.IO.File]::ReadAllBytes($path)
    if ($bytes.Length -lt 1000) {
        return $false
    }
    $signature = $bytes[0] -eq 0x89 -and $bytes[1] -eq 0x50 -and
        $bytes[2] -eq 0x4e -and $bytes[3] -eq 0x47 -and
        $bytes[4] -eq 0x0d -and $bytes[5] -eq 0x0a -and
        $bytes[6] -eq 0x1a -and $bytes[7] -eq 0x0a
    $iend = $bytes[$bytes.Length - 8] -eq 0x49 -and
        $bytes[$bytes.Length - 7] -eq 0x45 -and
        $bytes[$bytes.Length - 6] -eq 0x4e -and
        $bytes[$bytes.Length - 5] -eq 0x44 -and
        $bytes[$bytes.Length - 4] -eq 0xae -and
        $bytes[$bytes.Length - 3] -eq 0x42 -and
        $bytes[$bytes.Length - 2] -eq 0x60 -and
        $bytes[$bytes.Length - 1] -eq 0x82
    return $signature -and $iend
}

function Png-Size([string]$path) {
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $width = ([int]$bytes[16] -shl 24) -bor ([int]$bytes[17] -shl 16) -bor
        ([int]$bytes[18] -shl 8) -bor [int]$bytes[19]
    $height = ([int]$bytes[20] -shl 24) -bor ([int]$bytes[21] -shl 16) -bor
        ([int]$bytes[22] -shl 8) -bor [int]$bytes[23]
    return @{ Width = $width; Height = $height }
}

$png = Join-Path $OutDir 'naxui-transform-probe.png'
$stdout = Join-Path $OutDir 'transform-probe.stdout.txt'
$stderr = Join-Path $OutDir 'transform-probe.stderr.txt'
Remove-Item -LiteralPath $png -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $stdout -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $stderr -ErrorAction SilentlyContinue

$startInfo = New-Object System.Diagnostics.ProcessStartInfo
$startInfo.FileName = $Exe
$startInfo.WorkingDirectory = $OutDir
$startInfo.Arguments = "--snapshot `"$png`""
$startInfo.UseShellExecute = $false
$startInfo.RedirectStandardOutput = $true
$startInfo.RedirectStandardError = $true
$process = [System.Diagnostics.Process]::Start($startInfo)
if (-not $process.WaitForExit(30000)) {
    try { $process.Kill() } catch {}
    Fail 'transform probe did not exit within 30 seconds'
    $process.WaitForExit(5000) | Out-Null
}
$stdoutText = $process.StandardOutput.ReadToEnd()
$stderrText = $process.StandardError.ReadToEnd()
$exitCode = $process.ExitCode
Set-Content -LiteralPath $stdout -Value $stdoutText -Encoding UTF8
Set-Content -LiteralPath $stderr -Value $stderrText -Encoding UTF8

if ($exitCode -eq 0) {
    Pass "transform probe exited 0"
} else {
    Fail "transform probe exited $exitCode"
}
if ($stdoutText -match 'wrote .*naxui-transform-probe\.png') {
    Pass "snapshot diagnostic present: $($stdoutText.Trim())"
} else {
    Fail "snapshot diagnostic missing; stdout: $($stdoutText.Trim())"
}
if ($stderrText -match 'unsupported|failed|error') {
    Fail "transform probe reported an error: $($stderrText.Trim())"
} else {
    Pass 'transform probe stderr has no backend failure'
}
if (-not (Test-CompletePng $png)) {
    Fail 'transform snapshot PNG is missing or incomplete'
} else {
    $size = Png-Size $png
    $bytes = (Get-Item -LiteralPath $png).Length
    if ($size.Width -eq 640 -and $size.Height -eq 560) {
        Pass "snapshot is a complete 640x560 PNG ($bytes bytes)"
    } else {
        Fail "snapshot dimensions $($size.Width)x$($size.Height), expected 640x560"
    }
}

Add-Type -AssemblyName System.Drawing
$bitmap = [System.Drawing.Bitmap]::FromFile($png)
if ($bitmap.Width -ne 640 -or $bitmap.Height -ne 560) {
    Fail "decoded PNG is $($bitmap.Width)x$($bitmap.Height), expected 640x560"
}

function Check-Pixel([string]$name, [int]$x, [int]$y, [string]$expectedHex) {
    $color = $bitmap.GetPixel($x, $y)
    $er = [Convert]::ToInt32($expectedHex.Substring(0, 2), 16)
    $eg = [Convert]::ToInt32($expectedHex.Substring(2, 2), 16)
    $eb = [Convert]::ToInt32($expectedHex.Substring(4, 2), 16)
    $dr = [Math]::Abs([int]$color.R - $er)
    $dg = [Math]::Abs([int]$color.G - $eg)
    $db = [Math]::Abs([int]$color.B - $eb)
    $actual = '#{0:x2}{1:x2}{2:x2}' -f $color.R, $color.G, $color.B
    if ($dr -le 24 -and $dg -le 24 -and $db -le 24) {
        Pass "$name at $x,$y rgb=$actual expected=#$expectedHex"
    } else {
        Fail "$name at $x,$y rgb=$actual expected=#$expectedHex"
    }
}

Check-Pixel 'translate target' 184 94 'ff4040'
Check-Pixel 'translate original position' 94 94 '141820'
Check-Pixel 'rotate target' 374 94 '4080ff'
Check-Pixel 'rotate original orientation' 334 64 '141820'
Check-Pixel 'scale target' 114 264 '40dc60'
Check-Pixel 'scale original outside fill' 64 234 '141820'
Check-Pixel 'scale outside transformed bounds' 134 294 '141820'
Check-Pixel 'nested child transform center' 144 384 'ffa020'
Check-Pixel 'nested child transform near corner' 110 350 'ffa020'
Check-Pixel 'nested child outside bounds' 84 364 '141820'
Check-Pixel 'root background' 34 474 '141820'
Check-Pixel 'translated button fill' 440 410 'c040e0'

$bitmap.Dispose()

if ($Screenshot) {
    $target = Join-Path $Root $Screenshot
    $parent = Split-Path -Parent $target
    if ($parent) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    Copy-Item -LiteralPath $png -Destination $target -Force
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $target).Hash
    Pass "saved screenshot $target sha256=$hash"
}

if ($failures.Count -gt 0) {
    Write-Host "SUMMARY FAIL ($($failures -join '; '))"
    exit 1
}
Write-Host 'SUMMARY PASS'
exit 0
