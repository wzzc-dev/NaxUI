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

function Invoke-Probe([string]$TextMode, [string]$PngPath,
                      [string]$StdoutPath, [string]$StderrPath) {
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $Exe
    $startInfo.WorkingDirectory = $OutDir
    $startInfo.Arguments = "--snapshot `"$PngPath`""
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.EnvironmentVariables['NAXUI_SNAPSHOT_DIAGNOSTICS'] = '1'
    if ($TextMode) {
        $startInfo.EnvironmentVariables['NAXUI_WINDOWS_TEXT'] = $TextMode
    }
    $process = [System.Diagnostics.Process]::Start($startInfo)
    $timedOut = $false
    if (-not $process.WaitForExit(30000)) {
        $timedOut = $true
        try { $process.Kill() } catch {}
        $process.WaitForExit(5000) | Out-Null
    }
    $outText = $process.StandardOutput.ReadToEnd()
    $errText = $process.StandardError.ReadToEnd()
    $code = -1
    if (-not $timedOut) {
        $code = $process.ExitCode
    }
    Set-Content -LiteralPath $StdoutPath -Value $outText -Encoding UTF8
    Set-Content -LiteralPath $StderrPath -Value $errText -Encoding UTF8
    return @{
        TimedOut = $timedOut
        ExitCode = $code
        Stdout = $outText
        Stderr = $errText
    }
}

$probe = Invoke-Probe '' $png $stdout $stderr
$stdoutText = $probe.Stdout
$stderrText = $probe.Stderr
$exitCode = $probe.ExitCode
if ($probe.TimedOut) {
    Fail 'transform probe did not exit within 30 seconds'
}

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

$diagLines = @($stdoutText -split "`r?`n" | Where-Object { $_ -match '^\[(snapshot|paint)\] ' })
foreach ($line in $diagLines) {
    Write-Host "DIAG $line"
}
$snapshotLine = @($diagLines | Where-Object { $_ -match '^\[snapshot\] ' } | Select-Object -First 1)
$paintLine = @($diagLines | Where-Object { $_ -match '^\[paint\] ' } | Select-Object -First 1)
if ($snapshotLine.Count -eq 0) {
    Fail 'missing [snapshot] root/layout diagnostics'
} elseif ($snapshotLine[0] -match 'root x=(-?\d+) y=(-?\d+) w=(\d+) h=(\d+)') {
    $rootW = [int]$Matches[3]
    $rootH = [int]$Matches[4]
    if ($rootW -lt 1 -or $rootH -lt 1) {
        Fail "snapshot root box is $($rootW)x$($rootH), expected non-empty"
    } else {
        Pass "snapshot root box is $($rootW)x$($rootH)"
    }
} else {
    Fail "snapshot diagnostics malformed: $($snapshotLine[0])"
}
if ($paintLine.Count -eq 0) {
    Fail 'missing [paint] display-list diagnostics'
} elseif ($paintLine[0] -match 'recorded=(\d+) replayed=(\d+)') {
    $recorded = [int]$Matches[1]
    $replayed = [int]$Matches[2]
    if ($recorded -eq 0 -and $replayed -eq 0) {
        Fail 'paint cache recorded and replayed zero commands; the snapshot display list is empty'
    } else {
        Pass "snapshot display list has recorded=$recorded replayed=$replayed commands"
    }
} else {
    Fail "paint diagnostics malformed: $($paintLine[0])"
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

$pixelChecks = @(
    @{ Name = 'translate target'; X = 184; Y = 94; Hex = 'ff4040' },
    @{ Name = 'translate original position'; X = 94; Y = 94; Hex = '141820' },
    @{ Name = 'rotate target'; X = 374; Y = 94; Hex = '4080ff' },
    @{ Name = 'rotate original orientation'; X = 334; Y = 64; Hex = '141820' },
    @{ Name = 'scale target'; X = 114; Y = 264; Hex = '40dc60' },
    @{ Name = 'scale original outside fill'; X = 64; Y = 234; Hex = '141820' },
    @{ Name = 'scale outside transformed bounds'; X = 134; Y = 294; Hex = '141820' },
    @{ Name = 'nested child transform center'; X = 144; Y = 384; Hex = 'ffa020' },
    @{ Name = 'nested child transform near corner'; X = 110; Y = 350; Hex = 'ffa020' },
    @{ Name = 'nested child outside bounds'; X = 84; Y = 364; Hex = '141820' },
    @{ Name = 'root background'; X = 34; Y = 474; Hex = '141820' },
    @{ Name = 'translated button fill'; X = 440; Y = 410; Hex = 'c040e0' }
)

function Compare-Pixel([System.Drawing.Bitmap]$image, [int]$x, [int]$y,
                       [string]$expectedHex) {
    $color = $image.GetPixel($x, $y)
    $er = [Convert]::ToInt32($expectedHex.Substring(0, 2), 16)
    $eg = [Convert]::ToInt32($expectedHex.Substring(2, 2), 16)
    $eb = [Convert]::ToInt32($expectedHex.Substring(4, 2), 16)
    $dr = [Math]::Abs([int]$color.R - $er)
    $dg = [Math]::Abs([int]$color.G - $eg)
    $db = [Math]::Abs([int]$color.B - $eb)
    $actual = '#{0:x2}{1:x2}{2:x2}' -f $color.R, $color.G, $color.B
    return @{
        Actual = $actual
        Match = $dr -le 24 -and $dg -le 24 -and $db -le 24
    }
}

function Check-Pixel([string]$name, [int]$x, [int]$y, [string]$expectedHex) {
    $result = Compare-Pixel $bitmap $x $y $expectedHex
    if ($result.Match) {
        Pass "$name at $x,$y rgb=$($result.Actual) expected=#$expectedHex"
    } else {
        Fail "$name at $x,$y rgb=$($result.Actual) expected=#$expectedHex"
    }
}

foreach ($check in $pixelChecks) {
    Check-Pixel $check.Name $check.X $check.Y $check.Hex
}

$bitmap.Dispose()

# If the default D2D path produced wrong pixels, rerun the same probe with the
# GDI text path. Equal diagnostics plus a correct GDI image isolates the text
# compositor/D2D surface from an empty display list or a broken snapshot.
if ($failures.Count -gt 0 -and $stderrText -notmatch 'NAXUI_WINDOWS_TEXT=gdi selected') {
    Write-Host 'DIAG rerunning the probe with NAXUI_WINDOWS_TEXT=gdi for comparison'
    $gdiPng = Join-Path $OutDir 'naxui-transform-probe-gdi.png'
    $gdiStdout = Join-Path $OutDir 'transform-probe-gdi.stdout.txt'
    $gdiStderr = Join-Path $OutDir 'transform-probe-gdi.stderr.txt'
    Remove-Item -LiteralPath $gdiPng -ErrorAction SilentlyContinue
    $gdiProbe = Invoke-Probe 'gdi' $gdiPng $gdiStdout $gdiStderr
    if ($gdiProbe.TimedOut) {
        Write-Host 'DIAG gdi comparison probe timed out'
    } elseif (-not (Test-CompletePng $gdiPng)) {
        Write-Host "DIAG gdi comparison probe produced no complete PNG; stderr: $($gdiProbe.Stderr.Trim())"
    } else {
        $gdiBitmap = [System.Drawing.Bitmap]::FromFile($gdiPng)
        $gdiMismatches = @()
        foreach ($check in $pixelChecks) {
            $result = Compare-Pixel $gdiBitmap $check.X $check.Y $check.Hex
            if ($result.Match) {
                Write-Host "DIAG gdi PASS $($check.Name) at $($check.X),$($check.Y) rgb=$($result.Actual)"
            } else {
                Write-Host "DIAG gdi FAIL $($check.Name) at $($check.X),$($check.Y) rgb=$($result.Actual) expected=#$($check.Hex)"
                $gdiMismatches += $check.Name
            }
        }
        $gdiBitmap.Dispose()
        if ($gdiMismatches.Count -eq 0) {
            Write-Host 'DIAG the default text path differs while the GDI text path matches every sample'
        } else {
            Write-Host "DIAG both text paths mismatch samples: $($gdiMismatches -join '; ')"
        }
    }
}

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
