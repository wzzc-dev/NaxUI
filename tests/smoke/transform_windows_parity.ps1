<#
.SYNOPSIS
    Run the real Windows transform fixture across presentation and text backends.

.DESCRIPTION
    The transform probe is driven in a real interactive Session 1 desktop.  Each
    matrix case forces a Win32 presentation backend (D3D11 or GDI/DIB) and a text
    backend (DirectWrite/D2D or GDI TextOutW), then verifies:

      * the window title advertises the requested presentation backend;
      * the expected text-path diagnostic is present;
      * the transformed button has real near-white label pixels;
      * a real click hits the transformed button, an original-only point misses,
        and a second hit increments again;
      * the fixture exits 0 after WM_CLOSE.

    The fixture is read-only; this script only launches existing executables and
    writes smoke artifacts.  Missing desktop/tooling conditions exit 2, assertion
    failures exit 1, and a fully passing matrix exits 0.
#>
param(
    [string]$Exe,
    [string]$OutDir,
    [ValidateSet('auto', 'd3d11', 'gdi')]
    [string[]]$Backends = @('d3d11', 'gdi'),
    [ValidateSet('d2d', 'gdi')]
    [string[]]$TextModes = @('d2d', 'gdi'),
    [int]$TimeoutSeconds = 30,
    [int]$MinTextPixels = 40
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
. (Join-Path $PSScriptRoot 'windows_gui_helpers.ps1')

Assert-InteractiveDesktop

if (-not $Exe) {
    $Exe = Join-Path $Root 'build-win\transform_probe.exe'
}
if (-not $OutDir) {
    $OutDir = Join-Path $Root 'build-win\smoke\transform-parity'
}
$Exe = Require-File $Exe 'transform probe executable'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path

function Save-SharedText([string]$Source, [string]$Destination) {
    $text = Read-TextShared $Source
    if (Test-Path -LiteralPath $Source) {
        [System.IO.File]::WriteAllText($Destination, $text)
    }
}

function Test-Purple([int]$Red, [int]$Green, [int]$Blue) {
    return [Math]::Abs($Red - 192) -le 56 -and
        [Math]::Abs($Green - 64) -le 56 -and
        [Math]::Abs($Blue - 224) -le 56
}

function Find-PurpleCentroid([string]$Path) {
    $bitmap = [System.Drawing.Bitmap]::FromFile($Path)
    try {
        $sumX = [int64]0
        $sumY = [int64]0
        $count = 0
        for ($y = 0; $y -lt $bitmap.Height; $y++) {
            for ($x = 0; $x -lt $bitmap.Width; $x++) {
                $color = $bitmap.GetPixel($x, $y)
                if (Test-Purple $color.R $color.G $color.B) {
                    $sumX += $x
                    $sumY += $y
                    $count += 1
                }
            }
        }
    } finally {
        $bitmap.Dispose()
    }
    if ($count -lt 500) {
        Fail-Assertion "transformed purple button has only $count purple pixels in $Path"
    }
    return @{
        X = [int][Math]::Round($sumX / [double]$count)
        Y = [int][Math]::Round($sumY / [double]$count)
        Count = $count
    }
}

function Get-PixelRgb([string]$Path, [int]$X, [int]$Y) {
    $bitmap = [System.Drawing.Bitmap]::FromFile($Path)
    try {
        if ($X -lt 0 -or $Y -lt 0 -or
            $X -ge $bitmap.Width -or $Y -ge $bitmap.Height) {
            Fail-Assertion "pixel $X,$Y is outside $Path"
        }
        $color = $bitmap.GetPixel($X, $Y)
        return @{ R = [int]$color.R; G = [int]$color.G; B = [int]$color.B }
    } finally {
        $bitmap.Dispose()
    }
}

function Count-NearWhite([string]$Path, [int]$X, [int]$Y, [int]$Width,
                        [int]$Height) {
    $bitmap = [System.Drawing.Bitmap]::FromFile($Path)
    try {
        if ($X -lt 0 -or $Y -lt 0 -or
            $X + $Width -gt $bitmap.Width -or
            $Y + $Height -gt $bitmap.Height) {
            Fail-Assertion "near-white region $X,$Y ${Width}x${Height} is outside $Path"
        }
        $count = 0
        for ($row = $Y; $row -lt $Y + $Height; $row++) {
            for ($col = $X; $col -lt $X + $Width; $col++) {
                $color = $bitmap.GetPixel($col, $row)
                if ($color.R -ge 200 -and $color.G -ge 170 -and
                    $color.B -ge 170) {
                    $count += 1
                }
            }
        }
        return $count
    } finally {
        $bitmap.Dispose()
    }
}

function Wait-Condition([scriptblock]$Condition, [int]$TimeoutMs,
                        [string]$Label) {
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ([DateTime]::UtcNow -lt $deadline) {
        if (& $Condition) {
            return
        }
        Start-Sleep -Milliseconds 100
    }
    Fail-Assertion ("timed out waiting for " + $Label)
}

function Set-CaseEnvironment([string]$Backend, [string]$TextMode) {
    if ($Backend -eq 'auto') {
        Remove-Item Env:\NAXUI_WINDOWS_BACKEND -ErrorAction SilentlyContinue
    } else {
        $env:NAXUI_WINDOWS_BACKEND = $Backend
    }
    if ($TextMode -eq 'd2d') {
        Remove-Item Env:\NAXUI_WINDOWS_TEXT -ErrorAction SilentlyContinue
    } else {
        $env:NAXUI_WINDOWS_TEXT = $TextMode
    }
}

function Assert-BackendMarker([string]$Line, [string]$Backend) {
    if ($Backend -eq 'd3d11') {
        if ($Line -notmatch '\[windows-d3d11(-warp)?\]') {
            Fail-Assertion "window title does not advertise D3D11: $Line"
        }
    } elseif ($Backend -eq 'gdi') {
        if ($Line -notmatch '\[windows-win32-gdi\]') {
            Fail-Assertion "window title does not advertise GDI: $Line"
        }
    } elseif ($Line -notmatch '\[(windows-d3d11(-warp)?|windows-win32-gdi)\]') {
        Fail-Assertion "window title has no backend marker: $Line"
    }
}

function Assert-TextMarker([string]$Stderr, [string]$TextMode) {
    if ($TextMode -eq 'd2d') {
        if ($Stderr -notmatch 'Windows text path directwrite-d2d-color active') {
            Fail-Assertion "DirectWrite/D2D text diagnostic missing; stderr: $Stderr"
        }
    } else {
        if ($Stderr -notmatch 'NAXUI_WINDOWS_TEXT=gdi selected') {
            Fail-Assertion "forced GDI text diagnostic missing; stderr: $Stderr"
        }
    }
}

function Invoke-TransformCase([string]$Backend, [string]$TextMode) {
    $label = "$Backend-$TextMode"
    $caseDir = Join-Path $OutDir $label
    New-Item -ItemType Directory -Force -Path $caseDir | Out-Null
    $stdout = Join-Path $caseDir 'stdout.txt'
    $stderr = Join-Path $caseDir 'stderr.txt'
    Remove-Item -LiteralPath $stdout -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $stderr -ErrorAction SilentlyContinue

    $savedBackend = $env:NAXUI_WINDOWS_BACKEND
    $savedText = $env:NAXUI_WINDOWS_TEXT
    $process = $null
    try {
        Set-CaseEnvironment $Backend $TextMode
        $process = Start-Process -FilePath $Exe -WorkingDirectory $caseDir `
            -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        $window = Wait-AppWindow $process.Id 'NaxUI Transform Probe' ($TimeoutSeconds * 1000)
        if (-not $window) {
            Start-Sleep -Milliseconds 500
            $startErr = Read-TextShared $stderr
            if ($Backend -eq 'd3d11' -and
                $startErr -match 'NAXUI_WINDOWS_BACKEND=d3d11 requested but D3D11 initialization failed') {
                Stop-Precondition 'D3D11 is unavailable on this desktop; cannot verify the D3D11 transform matrix row'
            }
            Fail-Assertion "NaxUI transform probe window never appeared for $label; stderr: $startErr"
        }

        $hwnd = [IntPtr]$window.Handle
        Focus-AppWindow $hwnd
        Start-Sleep -Milliseconds 500
        $title = Get-WindowTitle $hwnd
        Assert-BackendMarker $title $Backend
        $stderrSoFar = Read-TextShared $stderr
        Assert-TextMarker $stderrSoFar $TextMode

        $initialPath = Join-Path $caseDir 'initial.png'
        $initialOrigin = Save-ClientShot $hwnd $initialPath
        [void](Assert-CompleteShot $initialPath "transform $label initial" 500 400)
        $scaleX = $initialOrigin.W / 640.0
        $scaleY = $initialOrigin.H / 560.0
        if ($scaleX -lt 0.5 -or $scaleY -lt 0.5 -or
            [Math]::Abs($scaleX - $scaleY) -gt 0.05) {
            Fail-Assertion "physical client $($initialOrigin.W)x$($initialOrigin.H) does not scale 640x560 uniformly for $label"
        }

        $hit = Find-PurpleCentroid $initialPath
        $clickX = $initialOrigin.X + $hit.X
        $clickY = $initialOrigin.Y + $hit.Y
        $textX = [int][Math]::Floor(402 * $scaleX)
        $textY = [int][Math]::Floor(352 * $scaleY)
        $textW = [int][Math]::Ceiling(176 * $scaleX)
        $textH = [int][Math]::Ceiling(44 * $scaleY)
        $textPixels = Count-NearWhite $initialPath $textX $textY $textW $textH
        if ($textPixels -lt $MinTextPixels) {
            Fail-Assertion "$label transformed button label has $textPixels near-white pixels, expected at least $MinTextPixels"
        }
        Write-Host "PASS $label backend='$title' text-pixels=$textPixels purple=$($hit.Count) centroid=$($hit.X),$($hit.Y)"

        $missX = [int][Math]::Round(380 * $scaleX)
        $missY = [int][Math]::Round(340 * $scaleY)
        $missColor = Get-PixelRgb $initialPath $missX $missY
        if (Test-Purple $missColor.R $missColor.G $missColor.B) {
            Fail-Assertion "$label original-only miss point is purple"
        }

        Invoke-RealClick $clickX $clickY
        Wait-NewMatchingLine $stdout '\[NaxUI\] transform-probe click=1$' 0 8000 | Out-Null
        $hitPath = Join-Path $caseDir 'hit-1.png'
        [void](Save-ClientShot $hwnd $hitPath)
        $hitStats = Assert-CompleteShot $hitPath "transform $label first hit" 500 400
        if ((Read-TextShared $stderr) -notmatch 'Windows text path directwrite-d2d-color|NAXUI_WINDOWS_TEXT=gdi') {
            Fail-Assertion "$label text path diagnostic disappeared after the first frame"
        }

        Invoke-RealClick ($initialOrigin.X + $missX) ($initialOrigin.Y + $missY)
        Start-Sleep -Milliseconds 700
        $missLines = @(Get-MatchingLines $stdout '^\[NaxUI\] transform-probe click=')
        if ($missLines.Count -ne 1) {
            Fail-Assertion "$label original-only miss changed click output to $($missLines.Count) lines"
        }

        Invoke-RealClick $clickX $clickY
        Wait-NewMatchingLine $stdout '\[NaxUI\] transform-probe click=2$' 0 8000 | Out-Null
        $hit2Path = Join-Path $caseDir 'hit-2.png'
        [void](Save-ClientShot $hwnd $hit2Path)
        $hit2Stats = Assert-CompleteShot $hit2Path "transform $label second hit" 500 400
        if ($hitStats.Hash -eq $hit2Stats.Hash) {
            Fail-Assertion "$label second transformed click did not change pixels"
        }

        Save-SharedText $stdout (Join-Path $caseDir 'stdout.final.txt')
        Save-SharedText $stderr (Join-Path $caseDir 'stderr.final.txt')
        Send-WmClose $hwnd
        if (-not (Wait-ProcessExit $process 10000)) {
            Fail-Assertion "WM_CLOSE did not exit the $label transform probe"
        }
        if ($process.ExitCode -ne 0) {
            Fail-Assertion "$label transform probe exited $($process.ExitCode)"
        }
        Write-Host "PASS $label transformed click hit/miss/hit and exit 0"
    } finally {
        if ($process -and -not $process.HasExited) {
            try { $process.Kill() } catch {}
        }
        if ($null -eq $savedBackend) {
            Remove-Item Env:\NAXUI_WINDOWS_BACKEND -ErrorAction SilentlyContinue
        } else {
            $env:NAXUI_WINDOWS_BACKEND = $savedBackend
        }
        if ($null -eq $savedText) {
            Remove-Item Env:\NAXUI_WINDOWS_TEXT -ErrorAction SilentlyContinue
        } else {
            $env:NAXUI_WINDOWS_TEXT = $savedText
        }
    }
}

$failure = ''
try {
    foreach ($backend in $Backends) {
        foreach ($textMode in $TextModes) {
            Invoke-TransformCase $backend $textMode
        }
    }
} catch {
    $failure = $_.Exception.Message
}

if ($failure) {
    Write-Host "FAIL transform-windows-parity: $failure"
    exit 1
}

Write-Host "PASS transform-windows-parity matrix=$($Backends -join ',')/$($TextModes -join ',') artifacts=$OutDir"
exit 0
