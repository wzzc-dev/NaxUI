<#
.SYNOPSIS
    Drive the real NaxUI window-state probe on an interactive Windows desktop.

.DESCRIPTION
    Runs in the active console session, focuses the probe, sends real window
    messages, and verifies maximize/restore/fullscreen/move/borderless/
    minimize behavior through probe output, Win32 state, geometry, and
    complete screenshots. This script must be started from Session 1.
#>
param(
    [string]$Exe,
    [string]$OutDir,
    [int]$TimeoutSeconds = 30
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
. (Join-Path $PSScriptRoot 'windows_gui_helpers.ps1')

Assert-InteractiveDesktop
if (-not $Exe) {
    $Exe = Join-Path $Root 'build-win\window_state_probe.exe'
}
if (-not $OutDir) {
    $OutDir = Join-Path $Root 'build-win\smoke\window_state'
}
$Exe = Require-File $Exe 'window state probe executable'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path

$stdout = Join-Path $OutDir 'probe.stdout.txt'
$stderr = Join-Path $OutDir 'probe.stderr.txt'
Remove-Item -LiteralPath $stdout -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $stderr -ErrorAction SilentlyContinue

$TitlePrefix = 'NaxUI Window State Probe'
$process = $null
$failure = ''

function Assert-ProbeField([string]$Line, [string]$Name, [string]$Expected) {
    $actual = Get-LineField $Line $Name
    if ($actual -ne $Expected) {
        Fail-Assertion "probe field $Name=$actual, expected $Expected in: $Line"
    }
}

function Invoke-StateKey([int]$VirtualKey, [string]$Action) {
    $items = @(Get-MatchingLines $stdout ("window-state-probe action=" + $Action + " "))
    $before = $items.Count
    Send-VkKey $script:hwnd $VirtualKey
    return Wait-NewMatchingLine $stdout ("window-state-probe action=" + $Action + " ") $before 15000
}

function Assert-Shot([string]$Name, [string]$Label) {
    $path = Join-Path $OutDir $Name
    [void](Save-ClientShot $script:hwnd $path)
    $stats = Assert-CompleteShot $path $Label 200 150 20
    Write-Host "PASS $Label shot=$path size=$($stats.W)x$($stats.H) colors=$($stats.Unique) hash=$($stats.Hash)"
    return $stats
}

try {
    $process = Start-Process -FilePath $Exe -WorkingDirectory $OutDir -PassThru `
        -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    $window = Wait-AppWindow $process.Id $TitlePrefix ($TimeoutSeconds * 1000)
    if (-not $window) {
        Fail-Assertion "NaxUIWin32 window '$TitlePrefix' never appeared"
    }
    $script:hwnd = [IntPtr]$window.Handle
    Focus-AppWindow $script:hwnd
    Start-Sleep -Milliseconds 500

    $initialRect = Get-WindowRect $script:hwnd
    Assert-Near $initialRect.Left 120 12 'initial window x'
    Assert-Near $initialRect.Top 90 12 'initial window y'
    $initialStats = Assert-Shot 'initial.png' 'initial window'
    if ($initialStats.W -lt 400 -or $initialStats.H -lt 300) {
        Fail-Assertion "initial client area is too small: $($initialStats.W)x$($initialStats.H)"
    }

    Send-VkKey $script:hwnd 0x09
    $report = Invoke-StateKey 0x25 'report-left'
    Assert-ProbeField $report 'result' 'ok'
    Assert-ProbeField $report 'detail' 'none'
    Assert-ProbeField $report 'mode' '0'
    Assert-ProbeField $report 'mode_name' 'restored'
    Assert-ProbeField $report 'borderless' '0'
    Assert-ProbeField $report 'known' '1'
    Write-Host "PASS initial probe $report"

    $line = Invoke-StateKey 0x27 'maximize'
    Assert-ProbeField $line 'result' 'ok'
    Assert-ProbeField $line 'detail' 'none'
    Assert-ProbeField $line 'mode' '1'
    Assert-ProbeField $line 'mode_name' 'maximized'
    Start-Sleep -Milliseconds 500
    if (-not [NaxUIWin32]::IsZoomed($script:hwnd)) {
        Fail-Assertion 'maximize did not set IsZoomed'
    }
    $maxRect = Get-WindowRect $script:hwnd
    $monitor = Get-WindowMonitorInfo $script:hwnd
    Assert-Near $maxRect.Left $monitor.rcWork.Left 24 'maximized window x'
    Assert-Near $maxRect.Top $monitor.rcWork.Top 24 'maximized window y'
    Assert-Near ($maxRect.Right - $maxRect.Left) ($monitor.rcWork.Right - $monitor.rcWork.Left) 30 'maximized window width'
    Assert-Near ($maxRect.Bottom - $maxRect.Top) ($monitor.rcWork.Bottom - $monitor.rcWork.Top) 30 'maximized window height'
    Assert-Shot 'maximize.png' 'maximized window' | Out-Null
    Write-Host "PASS maximize probe=$line rect=$($maxRect.Left),$($maxRect.Top) $($maxRect.Right - $maxRect.Left)x$($maxRect.Bottom - $maxRect.Top)"

    $line = Invoke-StateKey 0x24 'restore'
    Assert-ProbeField $line 'result' 'ok'
    Assert-ProbeField $line 'detail' 'none'
    Assert-ProbeField $line 'mode' '0'
    Assert-ProbeField $line 'mode_name' 'restored'
    Assert-ProbeField $line 'x' '120'
    Assert-ProbeField $line 'y' '90'
    Assert-ProbeField $line 'width' '420'
    Assert-ProbeField $line 'height' '360'
    Start-Sleep -Milliseconds 400
    $restoreRect = Get-WindowRect $script:hwnd
    Assert-Near $restoreRect.Left 120 12 'restored window x'
    Assert-Near $restoreRect.Top 90 12 'restored window y'
    Assert-Shot 'restore.png' 'restored window' | Out-Null
    Write-Host "PASS restore probe=$line rect=$($restoreRect.Left),$($restoreRect.Top)"

    $line = Invoke-StateKey 0x23 'fullscreen'
    Assert-ProbeField $line 'result' 'ok'
    Assert-ProbeField $line 'detail' 'none'
    Assert-ProbeField $line 'mode' '3'
    Assert-ProbeField $line 'mode_name' 'fullscreen'
    Start-Sleep -Milliseconds 600
    $fullRect = Get-WindowRect $script:hwnd
    $monitor = Get-WindowMonitorInfo $script:hwnd
    Assert-Near $fullRect.Left $monitor.rcMonitor.Left 6 'fullscreen window x'
    Assert-Near $fullRect.Top $monitor.rcMonitor.Top 6 'fullscreen window y'
    Assert-Near ($fullRect.Right - $fullRect.Left) ($monitor.rcMonitor.Right - $monitor.rcMonitor.Left) 6 'fullscreen window width'
    Assert-Near ($fullRect.Bottom - $fullRect.Top) ($monitor.rcMonitor.Bottom - $monitor.rcMonitor.Top) 6 'fullscreen window height'
    Assert-Shot 'fullscreen.png' 'fullscreen window' | Out-Null
    Write-Host "PASS fullscreen probe=$line rect=$($fullRect.Left),$($fullRect.Top) $($fullRect.Right - $fullRect.Left)x$($fullRect.Bottom - $fullRect.Top)"

    $line = Invoke-StateKey 0x28 'move'
    Assert-ProbeField $line 'result' 'unsupported'
    Assert-ProbeField $line 'detail' 'fullscreen-move-conflict'
    Assert-ProbeField $line 'mode' '3'
    $afterMoveRect = Get-WindowRect $script:hwnd
    Assert-Near $afterMoveRect.Left $fullRect.Left 4 'fullscreen move must not alter x'
    Assert-Near $afterMoveRect.Top $fullRect.Top 4 'fullscreen move must not alter y'
    Assert-Shot 'fullscreen-move.png' 'fullscreen move conflict' | Out-Null
    Write-Host "PASS fullscreen move conflict probe=$line"

    $line = Invoke-StateKey 0x21 'borderless-on'
    Assert-ProbeField $line 'result' 'unsupported'
    Assert-ProbeField $line 'detail' 'fullscreen-borderless-conflict'
    Assert-ProbeField $line 'mode' '3'
    Assert-ProbeField $line 'borderless' '0'
    Assert-Shot 'fullscreen-borderless.png' 'fullscreen borderless conflict' | Out-Null
    Write-Host "PASS fullscreen borderless conflict probe=$line"

    $line = Invoke-StateKey 0x24 'restore'
    Assert-ProbeField $line 'result' 'ok'
    Assert-ProbeField $line 'mode' '0'
    Assert-ProbeField $line 'x' '120'
    Assert-ProbeField $line 'y' '90'
    Start-Sleep -Milliseconds 400

    $line = Invoke-StateKey 0x28 'move'
    Assert-ProbeField $line 'result' 'ok'
    Assert-ProbeField $line 'detail' 'none'
    Assert-ProbeField $line 'mode' '0'
    Assert-ProbeField $line 'x' '40'
    Assert-ProbeField $line 'y' '60'
    Start-Sleep -Milliseconds 400
    $moveRect = Get-WindowRect $script:hwnd
    Assert-Near $moveRect.Left 40 8 'moved window x'
    Assert-Near $moveRect.Top 60 8 'moved window y'
    Assert-Shot 'move.png' 'moved window' | Out-Null
    Write-Host "PASS move probe=$line rect=$($moveRect.Left),$($moveRect.Top)"

    $line = Invoke-StateKey 0x21 'borderless-on'
    Assert-ProbeField $line 'result' 'ok'
    Assert-ProbeField $line 'detail' 'none'
    Assert-ProbeField $line 'mode' '0'
    Assert-ProbeField $line 'borderless' '1'
    Start-Sleep -Milliseconds 400
    $style = Get-WindowStyle $script:hwnd
    if (($style -band 0x80000000) -eq 0) {
        Fail-Assertion ("borderless-on did not set WS_POPUP; style=0x{0:x}" -f $style)
    }
    if (($style -band 0x00C00000) -ne 0) {
        Fail-Assertion ("borderless-on still exposes WS_CAPTION; style=0x{0:x}" -f $style)
    }
    Assert-Shot 'borderless-on.png' 'borderless window' | Out-Null
    Write-Host "PASS borderless-on probe=$line style=0x$($style.ToString('x'))"

    $line = Invoke-StateKey 0x27 'maximize'
    Assert-ProbeField $line 'result' 'unsupported'
    Assert-ProbeField $line 'detail' 'borderless-maximize-conflict'
    Assert-ProbeField $line 'mode' '0'
    Assert-ProbeField $line 'borderless' '1'
    if ([NaxUIWin32]::IsZoomed($script:hwnd)) {
        Fail-Assertion 'borderless maximize conflict changed IsZoomed'
    }
    Assert-Shot 'borderless-maximize.png' 'borderless maximize conflict' | Out-Null
    Write-Host "PASS borderless maximize conflict probe=$line"

    $line = Invoke-StateKey 0x23 'fullscreen'
    Assert-ProbeField $line 'result' 'unsupported'
    Assert-ProbeField $line 'detail' 'borderless-fullscreen-conflict'
    Assert-ProbeField $line 'mode' '0'
    Assert-ProbeField $line 'borderless' '1'
    Assert-Shot 'borderless-fullscreen.png' 'borderless fullscreen conflict' | Out-Null
    Write-Host "PASS borderless fullscreen conflict probe=$line"

    $line = Invoke-StateKey 0x22 'borderless-off'
    Assert-ProbeField $line 'result' 'ok'
    Assert-ProbeField $line 'detail' 'none'
    Assert-ProbeField $line 'mode' '0'
    Assert-ProbeField $line 'borderless' '0'
    Start-Sleep -Milliseconds 400
    $style = Get-WindowStyle $script:hwnd
    if (($style -band 0x00C00000) -eq 0) {
        Fail-Assertion ("borderless-off did not restore WS_CAPTION; style=0x{0:x}" -f $style)
    }
    if (($style -band 0x80000000) -ne 0) {
        Fail-Assertion ("borderless-off still exposes WS_POPUP; style=0x{0:x}" -f $style)
    }
    Assert-Shot 'borderless-off.png' 'standard frame restored' | Out-Null
    Write-Host "PASS borderless-off probe=$line style=0x$($style.ToString('x'))"

    $line = Invoke-StateKey 0x26 'minimize'
    Assert-ProbeField $line 'result' 'ok'
    Assert-ProbeField $line 'detail' 'none'
    Assert-ProbeField $line 'mode' '2'
    Assert-ProbeField $line 'mode_name' 'minimized'
    Start-Sleep -Milliseconds 500
    if (-not [NaxUIWin32]::IsIconic($script:hwnd)) {
        Fail-Assertion 'minimize did not set IsIconic'
    }
    $desktopShot = Join-Path $OutDir 'minimize-desktop.png'
    $desktopRect = Save-DesktopShot $desktopShot
    $desktopStats = Assert-CompleteShot $desktopShot 'minimized desktop' 200 150 20
    Write-Host "PASS minimize probe=$line desktop=$($desktopRect.W)x$($desktopRect.H) colors=$($desktopStats.Unique)"

    $line = Invoke-StateKey 0x24 'restore'
    Assert-ProbeField $line 'result' 'ok'
    Assert-ProbeField $line 'detail' 'none'
    Assert-ProbeField $line 'mode' '0'
    Assert-ProbeField $line 'mode_name' 'restored'
    Start-Sleep -Milliseconds 500
    if ([NaxUIWin32]::IsIconic($script:hwnd)) {
        Fail-Assertion 'restore from minimize left the window iconic'
    }
    Assert-Shot 'restore-minimized.png' 'restored from minimized' | Out-Null
    Write-Host "PASS restore from minimized probe=$line"

    Send-WmClose $script:hwnd
    if (-not (Wait-ProcessExit $process 10000)) {
        Fail-Assertion 'WM_CLOSE did not exit the window state probe'
    }
    if ($process.ExitCode -ne 0) {
        Fail-Assertion "window state probe exited $($process.ExitCode)"
    }
    Write-Host 'PASS WM_CLOSE exited 0'
} catch {
    $failure = $_.Exception.Message
} finally {
    if ($process -and -not $process.HasExited) {
        try { $process.Kill() } catch {}
    }
    if (Test-Path -LiteralPath $stdout) {
        Copy-Item -LiteralPath $stdout -Destination (Join-Path $OutDir 'probe.out') -Force
    }
    if (Test-Path -LiteralPath $stderr) {
        Copy-Item -LiteralPath $stderr -Destination (Join-Path $OutDir 'probe.err') -Force
    }
}

if ($failure) {
    Write-Host "FAIL window-state-windows-smoke: $failure"
    if (Test-Path -LiteralPath $stderr) {
        Get-Content -LiteralPath $stderr -ErrorAction SilentlyContinue
    }
    exit 1
}

Write-Host "PASS window-state-windows-smoke artifacts=$OutDir"
exit 0
