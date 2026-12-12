<#
.SYNOPSIS
    Drive real NaxUI multi-window, monitor/DPI, and transform GUI probes.

.DESCRIPTION
    Runs in the active Windows console session and verifies three independent
    interactive fixtures:

      * two real NaxUIWin32 windows side by side, with UI Automation and real
        mouse clicks proving counter state isolation and per-window close;
      * monitor/DPI enumeration cross-checked against Screen.AllScreens;
      * the 640x560 transform fixture, its transformed hit region, a real
        click, an original-only miss, and a second successful click.

    This script must run on the logged-in Session 1 desktop. It exits 2 when a
    GUI/precondition or build artifact is missing, and 1 when an assertion
    fails.
#>
param(
    [string]$MultiwindowExe,
    [string]$MonitorExe,
    [string]$TransformExe,
    [string]$OutDir,
    [int]$TimeoutSeconds = 30
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
. (Join-Path $PSScriptRoot 'windows_gui_helpers.ps1')

Assert-InteractiveDesktop

if (-not $MultiwindowExe) {
    $MultiwindowExe = Join-Path $Root 'build-win\multiwindow.exe'
}
if (-not $MonitorExe) {
    $MonitorExe = Join-Path $Root 'build-win\monitor_probe.exe'
}
if (-not $TransformExe) {
    $TransformExe = Join-Path $Root 'build-win\transform_probe.exe'
}
if (-not $OutDir) {
    $OutDir = Join-Path $Root 'build-win\smoke\desktop'
}
$MultiwindowExe = Require-File $MultiwindowExe 'multiwindow executable'
$MonitorExe = Require-File $MonitorExe 'monitor probe executable'
$TransformExe = Require-File $TransformExe 'transform probe executable'

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
$MultiwindowDir = Join-Path $OutDir 'multiwindow'
$MonitorDir = Join-Path $OutDir 'monitor'
$TransformDir = Join-Path $OutDir 'transform'
New-Item -ItemType Directory -Force -Path $MultiwindowDir, $MonitorDir, $TransformDir | Out-Null

$script:spawned = @()
$failure = ''

function Start-SmokeProcess([string]$FilePath, [string]$WorkingDirectory,
                            [string]$Stdout, [string]$Stderr) {
    Remove-Item -LiteralPath $Stdout -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $Stderr -ErrorAction SilentlyContinue
    $process = Start-Process -FilePath $FilePath -WorkingDirectory $WorkingDirectory `
        -PassThru -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr
    $script:spawned = @($script:spawned) + $process
    return $process
}

function Save-SharedText([string]$Source, [string]$Destination) {
    $text = Read-TextShared $Source
    if (Test-Path -LiteralPath $Source) {
        [System.IO.File]::WriteAllText($Destination, $text)
    }
}

function Save-StageLogs([string]$Directory, [string]$Label,
                        [string]$Stdout, [string]$Stderr) {
    Save-SharedText $Stdout (Join-Path $Directory "stdout.$Label.txt")
    Save-SharedText $Stderr (Join-Path $Directory "stderr.$Label.txt")
}

function Save-CheckedShot([string]$Path, [string]$Label,
                          [int]$MinWidth = 200, [int]$MinHeight = 150) {
    $stats = Assert-CompleteShot $Path $Label $MinWidth $MinHeight 20
    Write-Host "PASS $Label shot=$Path size=$($stats.W)x$($stats.H) colors=$($stats.Unique) hash=$($stats.Hash)"
    return $stats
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

function Get-WindowProcessWindows([int]$ProcessId) {
    return @(Get-AppWindows $ProcessId)
}

function Find-ExactWindow([int]$ProcessId, [string]$Title) {
    return Get-WindowProcessWindows $ProcessId |
        Where-Object { $_.Visible -and $_.Title -eq $Title } |
        Select-Object -First 1
}

function Move-WindowTo([IntPtr]$Hwnd, [int]$X, [int]$Y) {
    if (-not [NaxUIWin32]::SetWindowPos(
            $Hwnd, [IntPtr]::Zero, $X, $Y, 0, 0, 0x0015)) {
        Fail-Assertion "SetWindowPos failed for window at $X,$Y"
    }
}

function Invoke-UiaClickByName([IntPtr]$Hwnd, [string]$Name) {
    $element = Find-UiaByName $Hwnd @($Name)
    if (-not $element) {
        Fail-Assertion "UI Automation did not expose '$Name'"
    }
    $center = Get-UiaCenter $element
    Invoke-RealClick $center.X $center.Y
    Write-Host "PASS clicked UIA '$Name' at $($center.X),$($center.Y)"
}

function Assert-UiaName([IntPtr]$Hwnd, [string]$Name) {
    $element = Find-UiaByName $Hwnd @($Name)
    if (-not $element) {
        Fail-Assertion "UI Automation did not expose expected text '$Name'"
    }
}

function Assert-ClickLog([string]$Path, [string]$Window, [int]$Count,
                         [int]$ExpectedLines) {
    $pattern = 'multiwindow-probe window=' + $Window +
        ' action=increment count=' + $Count + '$'
    Wait-NewMatchingLine $Path $pattern 0 8000 | Out-Null
    $lines = @(Get-MatchingLines $Path (
        'multiwindow-probe window=' + $Window + ' action=increment '))
    if ($lines.Count -ne $ExpectedLines) {
        Fail-Assertion "window $Window emitted $($lines.Count) increment lines, expected $ExpectedLines"
    }
}

function Test-MonitorGeometry([object]$Monitor, [object]$Screen,
                              [int]$Tolerance, [switch]$WorkArea) {
    if ($WorkArea) {
        Assert-Near $Monitor.work_x $Screen.WorkingArea.X $Tolerance 'monitor work x'
        Assert-Near $Monitor.work_y $Screen.WorkingArea.Y $Tolerance 'monitor work y'
        Assert-Near $Monitor.work_width $Screen.WorkingArea.Width $Tolerance 'monitor work width'
        Assert-Near $Monitor.work_height $Screen.WorkingArea.Height $Tolerance 'monitor work height'
    } else {
        Assert-Near $Monitor.x $Screen.Bounds.X $Tolerance 'monitor x'
        Assert-Near $Monitor.y $Screen.Bounds.Y $Tolerance 'monitor y'
        Assert-Near $Monitor.width $Screen.Bounds.Width $Tolerance 'monitor width'
        Assert-Near $Monitor.height $Screen.Bounds.Height $Tolerance 'monitor height'
    }
}

function Find-MatchingScreen([object]$Monitor, [object[]]$Screens,
                             [int]$Tolerance) {
    foreach ($screen in $Screens) {
        if ([Math]::Abs($Monitor.x - $screen.Bounds.X) -le $Tolerance -and
            [Math]::Abs($Monitor.y - $screen.Bounds.Y) -le $Tolerance -and
            [Math]::Abs($Monitor.width - $screen.Bounds.Width) -le $Tolerance -and
            [Math]::Abs($Monitor.height - $screen.Bounds.Height) -le $Tolerance) {
            return $screen
        }
    }
    return $null
}

function Test-Purple([int]$Red, [int]$Green, [int]$Blue) {
    return [Math]::Abs($Red - 192) -le 56 -and
        [Math]::Abs($Green - 64) -le 56 -and
        [Math]::Abs($Blue - 224) -le 56
}

function Find-PurpleCentroid([string]$Path, [int]$MinX, [int]$MinY,
                             [int]$MaxX, [int]$MaxY) {
    $bitmap = [System.Drawing.Bitmap]::FromFile($Path)
    try {
        $sumX = [int64]0
        $sumY = [int64]0
        $count = 0
        $left = [Math]::Max(0, $MinX)
        $top = [Math]::Max(0, $MinY)
        $right = [Math]::Min($bitmap.Width - 1, $MaxX)
        $bottom = [Math]::Min($bitmap.Height - 1, $MaxY)
        for ($y = $top; $y -le $bottom; $y++) {
            for ($x = $left; $x -le $right; $x++) {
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

try {
    # ---------------------------------------------------------------
    # Multi-window: side-by-side real windows, UIA clicks, isolation.
    # ---------------------------------------------------------------
    $mwStdout = Join-Path $MultiwindowDir 'stdout.txt'
    $mwStderr = Join-Path $MultiwindowDir 'stderr.txt'
    $mw = Start-SmokeProcess $MultiwindowExe $MultiwindowDir $mwStdout $mwStderr
    $titleA = 'NaxUI Multi-Window A'
    $titleB = 'NaxUI Multi-Window B'
    Wait-Condition {
        $null -ne (Find-ExactWindow $mw.Id $titleA) -and
        $null -ne (Find-ExactWindow $mw.Id $titleB)
    } ($TimeoutSeconds * 1000) 'two NaxUI multi-window windows'
    $windowA = Find-ExactWindow $mw.Id $titleA
    $windowB = Find-ExactWindow $mw.Id $titleB
    if (-not $windowA -or -not $windowB) {
        Fail-Assertion 'multi-window A/B windows did not both appear'
    }
    $script:mwA = [IntPtr]$windowA.Handle
    $script:mwB = [IntPtr]$windowB.Handle

    $rectA = Get-WindowRect $script:mwA
    $rectB = Get-WindowRect $script:mwB
    $monitor = Get-WindowMonitorInfo $script:mwA
    $workLeft = $monitor.rcWork.Left
    $workTop = $monitor.rcWork.Top
    $workWidth = $monitor.rcWork.Right - $monitor.rcWork.Left
    $windowWidth = [Math]::Max($rectA.Right - $rectA.Left, $rectB.Right - $rectB.Left)
    if (($windowWidth * 2 + 80) -gt $workWidth) {
        Fail-Assertion "work area ${workWidth}px is too narrow for two side-by-side windows"
    }
    $gap = 40
    $targetX = $workLeft + 40
    $targetY = $workTop + 60
    Move-WindowTo $script:mwA $targetX $targetY
    Move-WindowTo $script:mwB ($targetX + $windowWidth + $gap) $targetY
    Start-Sleep -Milliseconds 500
    Focus-AppWindow $script:mwA
    Start-Sleep -Milliseconds 300

    $rectA = Get-WindowRect $script:mwA
    $rectB = Get-WindowRect $script:mwB
    if ([Math]::Abs($rectA.Top - $rectB.Top) -gt 2) {
        Fail-Assertion "multi-window tops differ: A=$($rectA.Top) B=$($rectB.Top)"
    }
    if ($rectA.Left -ge $rectB.Left) {
        Fail-Assertion "multi-window A is not left of B: A=$($rectA.Left) B=$($rectB.Left)"
    }
    if ($rectA.Right -gt $rectB.Left) {
        Fail-Assertion "multi-window A/B overlap: A.right=$($rectA.Right) B.left=$($rectB.Left)"
    }
    Write-Host "PASS multi-window side-by-side A=$($rectA.Left),$($rectA.Top) B=$($rectB.Left),$($rectB.Top)"

    $shotA = Join-Path $MultiwindowDir 'initial-a.png'
    $shotB = Join-Path $MultiwindowDir 'initial-b.png'
    $clientA = Save-ClientShot $script:mwA $shotA
    $clientB = Save-ClientShot $script:mwB $shotB
    $statsA = Save-CheckedShot $shotA 'initial window A' 300 300
    $statsB = Save-CheckedShot $shotB 'initial window B' 300 300
    Assert-Near $clientA.W 420 2 'window A client width'
    Assert-Near $clientA.H 520 2 'window A client height'
    Assert-Near $clientB.W 420 2 'window B client width'
    Assert-Near $clientB.H 520 2 'window B client height'
    Save-StageLogs $MultiwindowDir 'initial' $mwStdout $mwStderr

    Assert-UiaName $script:mwA 'A counter: 0'
    Assert-UiaName $script:mwB 'B counter: 10'
    Invoke-UiaClickByName $script:mwA 'A increment'
    Assert-ClickLog $mwStdout 'A' 1 1
    if (@(Get-MatchingLines $mwStdout 'multiwindow-probe window=B action=increment ').Count -ne 0) {
        Fail-Assertion 'clicking A emitted a B increment line'
    }
    Assert-UiaName $script:mwA 'A counter: 1'
    Assert-UiaName $script:mwB 'B counter: 10'
    $shotBA = Join-Path $MultiwindowDir 'after-a-click-b.png'
    [void](Save-ClientShot $script:mwB $shotBA)
    $statsBA = Save-CheckedShot $shotBA 'window B after A click' 300 300
    if ($statsBA.Hash -ne $statsB.Hash) {
        Fail-Assertion 'clicking A changed window B pixels'
    }
    $shotAA = Join-Path $MultiwindowDir 'after-a-click-a.png'
    [void](Save-ClientShot $script:mwA $shotAA)
    $statsAA = Save-CheckedShot $shotAA 'window A after A click' 300 300
    if ($statsAA.Hash -eq $statsA.Hash) {
        Fail-Assertion 'clicking A did not change window A pixels'
    }
    Save-StageLogs $MultiwindowDir 'after-a-click' $mwStdout $mwStderr
    Write-Host 'PASS A counter=1 with B unchanged at 10'

    Invoke-UiaClickByName $script:mwB 'B increment'
    Assert-ClickLog $mwStdout 'B' 11 1
    $aLinesAfterB = @(Get-MatchingLines $mwStdout 'multiwindow-probe window=A action=increment ')
    if ($aLinesAfterB.Count -ne 1) {
        Fail-Assertion "clicking B changed A's increment count to $($aLinesAfterB.Count)"
    }
    Assert-UiaName $script:mwA 'A counter: 1'
    Assert-UiaName $script:mwB 'B counter: 11'
    $shotB = Join-Path $MultiwindowDir 'after-b-click-b.png'
    [void](Save-ClientShot $script:mwB $shotB)
    [void](Save-CheckedShot $shotB 'window B after B click' 300 300)
    Save-StageLogs $MultiwindowDir 'after-b-click' $mwStdout $mwStderr
    Write-Host 'PASS B counter=11 with A unchanged at 1'

    Send-WmClose $script:mwA
    Wait-Condition {
        $null -eq (Find-ExactWindow $mw.Id $titleA)
    } 10000 'window A to close'
    if ($mw.HasExited) {
        Fail-Assertion 'closing window A terminated the multi-window process'
    }
    $windowBAfterA = Find-ExactWindow $mw.Id $titleB
    if (-not $windowBAfterA) {
        Fail-Assertion 'window B disappeared after closing A'
    }
    $shotBAlive = Join-Path $MultiwindowDir 'after-close-a-b.png'
    [void](Save-ClientShot $script:mwB $shotBAlive)
    [void](Save-CheckedShot $shotBAlive 'window B after closing A' 300 300)
    Assert-UiaName $script:mwB 'B counter: 11'
    $bLinesAfterClose = @(Get-MatchingLines $mwStdout 'multiwindow-probe window=B action=increment ')
    if ($bLinesAfterClose.Count -ne 1) {
        Fail-Assertion 'closing A changed B increment output'
    }
    Save-StageLogs $MultiwindowDir 'after-close-a' $mwStdout $mwStderr
    Write-Host 'PASS closing A kept B alive and responsive'

    Send-WmClose $script:mwB
    if (-not (Wait-ProcessExit $mw 10000)) {
        Fail-Assertion 'closing the last multi-window did not exit the process'
    }
    if ($mw.ExitCode -ne 0) {
        Fail-Assertion "multi-window process exited $($mw.ExitCode)"
    }
    Save-StageLogs $MultiwindowDir 'final' $mwStdout $mwStderr
    Write-Host 'PASS multi-window process exited 0 after last close'

    # ---------------------------------------------------------------
    # Monitor/DPI: real enumeration cross-checked with Windows Forms.
    # ---------------------------------------------------------------
    $monStdout = Join-Path $MonitorDir 'stdout.txt'
    $monStderr = Join-Path $MonitorDir 'stderr.txt'
    $monitorProcess = Start-SmokeProcess $MonitorExe $MonitorDir $monStdout $monStderr
    $monitorWindow = Wait-AppWindow $monitorProcess.Id 'NaxUI Monitor Probe' ($TimeoutSeconds * 1000)
    if (-not $monitorWindow) {
        Fail-Assertion 'NaxUI monitor probe window never appeared'
    }
    Focus-AppWindow ([IntPtr]$monitorWindow.Handle)
    $summaryLine = Wait-NewMatchingLine $monStdout '^monitor-probe: count=' 0 ($TimeoutSeconds * 1000)
    $monitorCount = [int](Get-LineField $summaryLine 'count')
    if ($monitorCount -lt 1) {
        Fail-Assertion "monitor count is $monitorCount"
    }
    Wait-Condition {
        @(Get-MatchingLines $monStdout '^monitor-probe: monitor=').Count -ge $monitorCount
    } ($TimeoutSeconds * 1000) "$monitorCount monitor detail lines"
    $allMonitorLines = @(Get-MatchingLines $monStdout '^monitor-probe: monitor=')
    $monitorLines = @($allMonitorLines | Select-Object -Last $monitorCount)
    if ($monitorLines.Count -ne $monitorCount) {
        Fail-Assertion "monitor detail count is $($monitorLines.Count), expected $monitorCount"
    }
    $summaries = @(Get-MatchingLines $monStdout '^monitor-probe: count=')
    $summaryLine = $summaries[$summaries.Count - 1]
    $primaryIndex = [int](Get-LineField $summaryLine 'primary')
    $windowMonitor = [int](Get-LineField $summaryLine 'window_monitor')
    $windowScale = [int](Get-LineField $summaryLine 'window_scale_milli')
    if ($primaryIndex -lt 0 -or $primaryIndex -ge $monitorCount) {
        Fail-Assertion "primary monitor index $primaryIndex is outside 0..$($monitorCount - 1)"
    }
    if ($windowMonitor -lt 0 -or $windowMonitor -ge $monitorCount) {
        Fail-Assertion "window_monitor $windowMonitor is outside 0..$($monitorCount - 1)"
    }
    if ($windowScale -le 0) {
        Fail-Assertion "window_scale_milli is $windowScale"
    }

    $monitors = @()
    $primaryFlags = 0
    foreach ($line in $monitorLines) {
        $item = [pscustomobject]@{
            Index = [int](Get-LineField $line 'monitor')
            Primary = [int](Get-LineField $line 'primary')
            X = [int](Get-LineField $line 'x')
            Y = [int](Get-LineField $line 'y')
            Width = [int](Get-LineField $line 'width')
            Height = [int](Get-LineField $line 'height')
            WorkX = [int](Get-LineField $line 'work_x')
            WorkY = [int](Get-LineField $line 'work_y')
            WorkWidth = [int](Get-LineField $line 'work_width')
            WorkHeight = [int](Get-LineField $line 'work_height')
            Scale = [int](Get-LineField $line 'scale_milli')
            Valid = [int](Get-LineField $line 'valid')
            Line = $line
        }
        if ($item.Valid -ne 1) {
            Fail-Assertion "monitor $($item.Index) is invalid: $line"
        }
        if ($item.Width -le 0 -or $item.Height -le 0) {
            Fail-Assertion "monitor $($item.Index) has non-positive geometry: $line"
        }
        if ($item.WorkWidth -le 0 -or $item.WorkHeight -le 0) {
            Fail-Assertion "monitor $($item.Index) has empty work area: $line"
        }
        if ($item.WorkX -lt $item.X -or $item.WorkY -lt $item.Y -or
            ($item.WorkX + $item.WorkWidth) -gt ($item.X + $item.Width) -or
            ($item.WorkY + $item.WorkHeight) -gt ($item.Y + $item.Height)) {
            Fail-Assertion "monitor $($item.Index) work area is outside bounds: $line"
        }
        if ($item.Scale -le 0) {
            Fail-Assertion "monitor $($item.Index) scale_milli is $($item.Scale)"
        }
        if ($item.Primary -eq 1) {
            $primaryFlags += 1
        }
        $monitors += $item
    }
    if ($primaryFlags -ne 1) {
        Fail-Assertion "expected exactly one primary monitor, found $primaryFlags"
    }
    if ($monitors[$primaryIndex].Primary -ne 1) {
        Fail-Assertion "summary primary=$primaryIndex does not identify the primary monitor"
    }
    $monitorShot = Join-Path $MonitorDir 'monitor.png'
    [void](Save-ClientShot ([IntPtr]$monitorWindow.Handle) $monitorShot)
    [void](Save-CheckedShot $monitorShot 'monitor probe window' 400 260)

    $screens = @([System.Windows.Forms.Screen]::AllScreens)
    if ($screens.Count -ne $monitorCount) {
        Fail-Assertion "Screen.AllScreens has $($screens.Count) entries, probe has $monitorCount"
    }
    foreach ($item in $monitors) {
        $screen = Find-MatchingScreen $item $screens 2
        if (-not $screen) {
            Fail-Assertion "monitor $($item.Index) geometry $($item.X),$($item.Y) $($item.Width)x$($item.Height) did not match Screen.AllScreens"
        }
        Test-MonitorGeometry $item $screen 2
        Test-MonitorGeometry $item $screen 4 -WorkArea
    }
    $primaryScreen = [System.Windows.Forms.Screen]::PrimaryScreen
    $primaryProbe = $monitors[$primaryIndex]
    Test-MonitorGeometry $primaryProbe $primaryScreen 2
    Test-MonitorGeometry $primaryProbe $primaryScreen 4 -WorkArea
    Save-StageLogs $MonitorDir 'final' $monStdout $monStderr
    Write-Host "PASS monitor/DPI count=$monitorCount primary=$primaryIndex window-monitor=$windowMonitor window-scale=$windowScale"

    Send-WmClose ([IntPtr]$monitorWindow.Handle)
    if (-not (Wait-ProcessExit $monitorProcess 10000)) {
        Fail-Assertion 'WM_CLOSE did not exit the monitor probe'
    }
    if ($monitorProcess.ExitCode -ne 0) {
        Fail-Assertion "monitor probe exited $($monitorProcess.ExitCode)"
    }
    Write-Host 'PASS monitor probe exited 0'

    # ---------------------------------------------------------------
    # Transform: transformed purple button and real hit testing.
    # ---------------------------------------------------------------
    $trStdout = Join-Path $TransformDir 'stdout.txt'
    $trStderr = Join-Path $TransformDir 'stderr.txt'
    $transform = Start-SmokeProcess $TransformExe $TransformDir $trStdout $trStderr
    $transformWindow = Wait-AppWindow $transform.Id 'NaxUI Transform Probe' ($TimeoutSeconds * 1000)
    if (-not $transformWindow) {
        Fail-Assertion 'NaxUI transform probe window never appeared'
    }
    $script:transformHwnd = [IntPtr]$transformWindow.Handle
    Focus-AppWindow $script:transformHwnd
    Start-Sleep -Milliseconds 500
    $initialPath = Join-Path $TransformDir 'initial.png'
    $initialOrigin = Save-ClientShot $script:transformHwnd $initialPath
    $initialStats = Save-CheckedShot $initialPath 'transform initial' 500 400
    $scaleX = $initialOrigin.W / 640.0
    $scaleY = $initialOrigin.H / 560.0
    if ($scaleX -lt 0.5 -or $scaleY -lt 0.5 -or
        [Math]::Abs($scaleX - $scaleY) -gt 0.05) {
        Fail-Assertion "physical client $($initialOrigin.W)x$($initialOrigin.H) does not scale 640x560 uniformly (scaleX=$scaleX scaleY=$scaleY)"
    }
    $cropLeft = [int][Math]::Floor(395 * $scaleX)
    $cropTop = [int][Math]::Floor(345 * $scaleY)
    $cropRight = [int][Math]::Ceiling(585 * $scaleX)
    $cropBottom = [int][Math]::Ceiling(405 * $scaleY)
    $hit = Find-PurpleCentroid $initialPath $cropLeft $cropTop $cropRight $cropBottom
    Write-Host "PASS transformed purple region pixels=$($hit.Count) physical-centroid=$($hit.X),$($hit.Y) scale=$scaleX"
    $missX = [int][Math]::Round(380 * $scaleX)
    $missY = [int][Math]::Round(340 * $scaleY)
    $missColor = Get-PixelRgb $initialPath $missX $missY
    if (Test-Purple $missColor.R $missColor.G $missColor.B) {
        Fail-Assertion "original-only miss point $missX,$missY is purple"
    }
    Write-Host "PASS original-only miss point rgb=$($missColor.R),$($missColor.G),$($missColor.B)"
    Save-StageLogs $TransformDir 'initial' $trStdout $trStderr

    Invoke-RealClick ($initialOrigin.X + $hit.X) ($initialOrigin.Y + $hit.Y)
    Wait-NewMatchingLine $trStdout '\[NaxUI\] transform-probe click=1$' 0 8000 | Out-Null
    $clickLines = @(Get-MatchingLines $trStdout '^\[NaxUI\] transform-probe click=')
    if ($clickLines.Count -ne 1) {
        Fail-Assertion "first transformed click emitted $($clickLines.Count) lines"
    }
    $hit1Path = Join-Path $TransformDir 'hit-1.png'
    [void](Save-ClientShot $script:transformHwnd $hit1Path)
    $hit1Stats = Save-CheckedShot $hit1Path 'transform first hit' 500 400
    Save-StageLogs $TransformDir 'hit-1' $trStdout $trStderr
    Write-Host 'PASS transformed button first click=1'

    Invoke-RealClick ($initialOrigin.X + $missX) ($initialOrigin.Y + $missY)
    Start-Sleep -Milliseconds 700
    $missLines = @(Get-MatchingLines $trStdout '^\[NaxUI\] transform-probe click=')
    if ($missLines.Count -ne 1) {
        Fail-Assertion "original-only miss changed click output to $($missLines.Count) lines"
    }
    $missPath = Join-Path $TransformDir 'miss.png'
    [void](Save-ClientShot $script:transformHwnd $missPath)
    [void](Save-CheckedShot $missPath 'transform original-only miss' 500 400)
    Save-StageLogs $TransformDir 'miss' $trStdout $trStderr
    Write-Host 'PASS original-only click did not increment'

    Invoke-RealClick ($initialOrigin.X + $hit.X) ($initialOrigin.Y + $hit.Y)
    Wait-NewMatchingLine $trStdout '\[NaxUI\] transform-probe click=2$' 0 8000 | Out-Null
    $finalClickLines = @(Get-MatchingLines $trStdout '^\[NaxUI\] transform-probe click=')
    if ($finalClickLines.Count -ne 2) {
        Fail-Assertion "second transformed click emitted $($finalClickLines.Count) total lines"
    }
    $hit2Path = Join-Path $TransformDir 'hit-2.png'
    [void](Save-ClientShot $script:transformHwnd $hit2Path)
    $hit2Stats = Save-CheckedShot $hit2Path 'transform second hit' 500 400
    if ($hit2Stats.Hash -eq $hit1Stats.Hash) {
        Fail-Assertion 'second transformed click did not change the fixture pixels'
    }
    if ($initialStats.Hash -eq $hit1Stats.Hash) {
        Fail-Assertion 'first transformed click did not change the fixture pixels'
    }
    Save-StageLogs $TransformDir 'hit-2' $trStdout $trStderr
    Write-Host 'PASS transformed button second click=2'

    Send-WmClose $script:transformHwnd
    if (-not (Wait-ProcessExit $transform 10000)) {
        Fail-Assertion 'WM_CLOSE did not exit the transform probe'
    }
    if ($transform.ExitCode -ne 0) {
        Fail-Assertion "transform probe exited $($transform.ExitCode)"
    }
    Save-StageLogs $TransformDir 'final' $trStdout $trStderr
    Write-Host 'PASS transform probe exited 0'
} catch {
    $failure = $_.Exception.Message
} finally {
    foreach ($process in $script:spawned) {
        if ($process -and -not $process.HasExited) {
            try { $process.Kill() } catch {}
        }
    }
}

if ($failure) {
    Write-Host "FAIL desktop-windows-smoke: $failure"
    foreach ($directory in @($MultiwindowDir, $MonitorDir, $TransformDir)) {
        foreach ($name in @('stderr.txt')) {
            $path = Join-Path $directory $name
            if (Test-Path -LiteralPath $path) {
                Write-Host "--- $path ---"
                Get-Content -LiteralPath $path -ErrorAction SilentlyContinue
            }
        }
    }
    exit 1
}

Write-Host "PASS desktop-windows-smoke artifacts=$OutDir"
exit 0
