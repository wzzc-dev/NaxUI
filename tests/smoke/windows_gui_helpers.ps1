Set-StrictMode -Version Latest

$script:UiaAvailable = $false
try {
    Add-Type -AssemblyName System.Drawing
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
    $script:UiaAvailable = $true
} catch {
    $script:UiaAvailable = $false
}

if (-not ('NaxUIWin32' -as [type])) {
    Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class NaxUIWin32 {
    public delegate bool EnumProc(IntPtr hwnd, IntPtr lparam);
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)]
    public struct MONITORINFO {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("kernel32.dll")] public static extern uint WTSGetActiveConsoleSessionId();
    [DllImport("kernel32.dll")] public static extern bool ProcessIdToSessionId(uint processId, out uint sessionId);
    [DllImport("user32.dll")] public static extern IntPtr GetProcessWindowStation();
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool GetUserObjectInformationW(IntPtr hObj, int nIndex, StringBuilder pvInfo, uint nLength, out uint nLengthNeeded);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lparam);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hwnd, ref POINT point);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int command);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr hwnd, uint message, IntPtr wparam, IntPtr lparam);
    [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr hwnd, uint message, IntPtr wparam, IntPtr lparam);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassNameW(IntPtr hwnd, StringBuilder text, int capacity);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr hwnd, StringBuilder text, int capacity);
    [DllImport("user32.dll")] public static extern IntPtr GetWindowLongPtrW(IntPtr hwnd, int index);
    [DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint flags);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool GetMonitorInfoW(IntPtr monitor, ref MONITORINFO info);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, IntPtr extra);
}
"@
}

if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
    [void][NaxUIWin32]::SetProcessDPIAware()
}

function Stop-Precondition([string]$Message) {
    [Console]::Error.WriteLine("error: $Message")
    exit 2
}

function Fail-Assertion([string]$Message) {
    throw ("ASSERT: " + $Message)
}

function Get-WindowStationName {
    $name = New-Object System.Text.StringBuilder 256
    $needed = [uint32]0
    if (-not [NaxUIWin32]::GetUserObjectInformationW(
            [NaxUIWin32]::GetProcessWindowStation(), 2, $name, 256,
            [ref]$needed)) {
        return ''
    }
    return $name.ToString()
}

function Get-CurrentSessionId {
    $session = [uint32]0
    $processId = [uint32][System.Diagnostics.Process]::GetCurrentProcess().Id
    if (-not [NaxUIWin32]::ProcessIdToSessionId($processId, [ref]$session)) {
        return -1
    }
    return [int]$session
}

function Assert-InteractiveDesktop {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        Stop-Precondition 'Windows interactive smoke must run on Windows'
    }
    $active = [int][NaxUIWin32]::WTSGetActiveConsoleSessionId()
    $session = Get-CurrentSessionId
    $station = Get-WindowStationName
    if ($active -le 0) {
        Stop-Precondition 'no active Windows console session is present'
    }
    if ($session -ne $active) {
        Stop-Precondition ("smoke must run in active console session $active, current session is $session")
    }
    if ($station -ne 'WinSta0') {
        Stop-Precondition ("smoke must run on the interactive WinSta0 desktop, current window station is '$station'")
    }
    Write-Host "PASS interactive desktop session=$session window-station=$station"
}

function Require-File([string]$Path, [string]$Label) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) {
        Stop-Precondition "missing $Label at $Path; build it first"
    }
    return (Resolve-Path -LiteralPath $Path).Path
}

function Assert-UiaAvailable {
    if (-not $script:UiaAvailable) {
        Stop-Precondition 'UI Automation client assemblies are unavailable on this desktop'
    }
}

function Read-TextShared([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) {
        return ''
    }
    $stream = $null
    $reader = $null
    try {
        $stream = [System.IO.File]::Open(
            $Path,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::ReadWrite)
        $reader = New-Object System.IO.StreamReader($stream)
        return $reader.ReadToEnd()
    } catch {
        return ''
    } finally {
        if ($reader) { $reader.Dispose() }
        if ($stream) { $stream.Dispose() }
    }
}

function Get-MatchingLines([string]$Path, [string]$Pattern) {
    $text = Read-TextShared $Path
    if (-not $text) {
        return @()
    }
    return @($text -split "`r?`n" | Where-Object { $_ -match $Pattern })
}

function Wait-NewMatchingLine([string]$Path, [string]$Pattern, [int]$AfterCount, [int]$TimeoutMs) {
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ([DateTime]::UtcNow -lt $deadline) {
        $lines = @(Get-MatchingLines $Path $Pattern)
        if ($lines.Count -gt $AfterCount) {
            return $lines[$AfterCount]
        }
        Start-Sleep -Milliseconds 100
    }
    Fail-Assertion ("timed out waiting for new output matching /$Pattern/ in $Path")
}

function Get-LineField([string]$Line, [string]$Name) {
    $pattern = '(?:^| )' + [regex]::Escape($Name) + '=([^ ]+)'
    if ($Line -match $pattern) {
        return $matches[1]
    }
    return ''
}

function Get-AppWindows {
    param(
        [int]$ProcessId,
        [string]$ClassName = 'NaxUIWin32'
    )
    $script:NaxUIEnumProcessId = $ProcessId
    $script:NaxUIEnumClassName = $ClassName
    $script:NaxUIEnumList = New-Object System.Collections.Generic.List[object]
    $callback = [NaxUIWin32+EnumProc]{
        param($hwnd, $lparam)
        $windowProcess = [uint32]0
        [void][NaxUIWin32]::GetWindowThreadProcessId($hwnd, [ref]$windowProcess)
        if ([int]$windowProcess -ne $script:NaxUIEnumProcessId) {
            return $true
        }
        $class = New-Object System.Text.StringBuilder 256
        [void][NaxUIWin32]::GetClassNameW($hwnd, $class, 256)
        if ($class.ToString() -ne $script:NaxUIEnumClassName) {
            return $true
        }
        $title = New-Object System.Text.StringBuilder 512
        [void][NaxUIWin32]::GetWindowTextW($hwnd, $title, 512)
        [void]$script:NaxUIEnumList.Add([pscustomobject]@{
            Handle = $hwnd
            Title = $title.ToString()
            Visible = [NaxUIWin32]::IsWindowVisible($hwnd)
        })
        return $true
    }
    [void][NaxUIWin32]::EnumWindows($callback, [IntPtr]::Zero)
    return @($script:NaxUIEnumList)
}

function Wait-AppWindow {
    param(
        [int]$ProcessId,
        [string]$TitlePrefix,
        [int]$TimeoutMs = 30000
    )
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ([DateTime]::UtcNow -lt $deadline) {
        $match = Get-AppWindows $ProcessId |
            Where-Object { $_.Visible -and $_.Title.StartsWith($TitlePrefix) } |
            Select-Object -First 1
        if ($match) {
            return $match
        }
        Start-Sleep -Milliseconds 150
    }
    return $null
}

function Get-WindowTitle([IntPtr]$Hwnd) {
    $title = New-Object System.Text.StringBuilder 512
    [void][NaxUIWin32]::GetWindowTextW($Hwnd, $title, 512)
    return $title.ToString()
}

function Get-WindowRect([IntPtr]$Hwnd) {
    $rect = New-Object NaxUIWin32+RECT
    if (-not [NaxUIWin32]::GetWindowRect($Hwnd, [ref]$rect)) {
        Fail-Assertion 'GetWindowRect failed'
    }
    return $rect
}

function Get-ClientRect([IntPtr]$Hwnd) {
    $rect = New-Object NaxUIWin32+RECT
    if (-not [NaxUIWin32]::GetClientRect($Hwnd, [ref]$rect)) {
        Fail-Assertion 'GetClientRect failed'
    }
    return $rect
}

function Get-ClientOrigin([IntPtr]$Hwnd) {
    $point = New-Object NaxUIWin32+POINT
    $point.X = 0
    $point.Y = 0
    if (-not [NaxUIWin32]::ClientToScreen($Hwnd, [ref]$point)) {
        Fail-Assertion 'ClientToScreen failed'
    }
    return $point
}

function Get-WindowStyle([IntPtr]$Hwnd) {
    return [int64][NaxUIWin32]::GetWindowLongPtrW($Hwnd, -16)
}

function Get-WindowMonitorInfo([IntPtr]$Hwnd) {
    $monitor = [NaxUIWin32]::MonitorFromWindow($Hwnd, 2)
    if ($monitor -eq [IntPtr]::Zero) {
        Fail-Assertion 'MonitorFromWindow returned null'
    }
    $info = New-Object NaxUIWin32+MONITORINFO
    $info.cbSize = [Runtime.InteropServices.Marshal]::SizeOf([type][NaxUIWin32+MONITORINFO])
    if (-not [NaxUIWin32]::GetMonitorInfoW($monitor, [ref]$info)) {
        Fail-Assertion 'GetMonitorInfoW failed for the application window'
    }
    return $info
}

function Focus-AppWindow([IntPtr]$Hwnd) {
    [void][NaxUIWin32]::BringWindowToTop($Hwnd)
    [void][NaxUIWin32]::SetForegroundWindow($Hwnd)
    Start-Sleep -Milliseconds 200
}

function Assert-ForegroundWindow([IntPtr]$Hwnd, [string]$Label = 'application window') {
    if (-not [NaxUIWin32]::IsWindowVisible($Hwnd)) {
        Fail-Assertion "$Label is not visible"
    }
    $deadline = [DateTime]::UtcNow.AddSeconds(2)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ([NaxUIWin32]::GetForegroundWindow() -eq $Hwnd) {
            return
        }
        Focus-AppWindow $Hwnd
        Start-Sleep -Milliseconds 100
    }
    $foreground = [NaxUIWin32]::GetForegroundWindow()
    Fail-Assertion ("$Label is not the foreground window (foreground=0x{0:x}, target=0x{1:x})" -f $foreground.ToInt64(), $Hwnd.ToInt64())
}

function Send-VkKey {
    param(
        [IntPtr]$Hwnd,
        [int]$VirtualKey,
        [switch]$Repeat
    )
    $downFlags = [int64]1
    if ($Repeat) {
        $downFlags = $downFlags -bor [int64]0x40000000
    }
    [void][NaxUIWin32]::SendMessageW($Hwnd, 0x0100, [IntPtr]$VirtualKey, [IntPtr]$downFlags)
    Start-Sleep -Milliseconds 60
    [void][NaxUIWin32]::SendMessageW($Hwnd, 0x0101, [IntPtr]$VirtualKey, [IntPtr][int64]0xC0000001)
    Start-Sleep -Milliseconds 120
}

function Invoke-RealClick([int]$ScreenX, [int]$ScreenY) {
    if (-not [NaxUIWin32]::SetCursorPos($ScreenX, $ScreenY)) {
        Fail-Assertion "SetCursorPos failed for $ScreenX,$ScreenY"
    }
    Start-Sleep -Milliseconds 80
    [NaxUIWin32]::mouse_event(0x0002, 0, 0, 0, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 70
    [NaxUIWin32]::mouse_event(0x0004, 0, 0, 0, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 250
}

function Click-ClientPoint([IntPtr]$Hwnd, [int]$X, [int]$Y) {
    Focus-AppWindow $Hwnd
    $point = New-Object NaxUIWin32+POINT
    $point.X = $X
    $point.Y = $Y
    if (-not [NaxUIWin32]::ClientToScreen($Hwnd, [ref]$point)) {
        Fail-Assertion 'ClientToScreen failed for click target'
    }
    Invoke-RealClick $point.X $point.Y
}

function Send-WmClose([IntPtr]$Hwnd) {
    [void][NaxUIWin32]::SendMessageW($Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
}

function Wait-ProcessExit([System.Diagnostics.Process]$Process, [int]$TimeoutMs) {
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ($Process.HasExited) {
            return $true
        }
        Start-Sleep -Milliseconds 150
    }
    return $Process.HasExited
}

function Test-CompletePng([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) {
        return $false
    }
    try {
        $stream = [System.IO.File]::Open(
            $Path,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::ReadWrite)
        try {
            if ($stream.Length -lt 1000) {
                return $false
            }
            $signature = New-Object byte[] 8
            [void]$stream.Read($signature, 0, 8)
            $tail = New-Object byte[] 8
            [void]$stream.Seek(-8, [System.IO.SeekOrigin]::End)
            [void]$stream.Read($tail, 0, 8)
        } finally {
            $stream.Dispose()
        }
    } catch {
        return $false
    }
    $sigOk = $signature[0] -eq 0x89 -and $signature[1] -eq 0x50 -and
        $signature[2] -eq 0x4e -and $signature[3] -eq 0x47 -and
        $signature[4] -eq 0x0d -and $signature[5] -eq 0x0a -and
        $signature[6] -eq 0x1a -and $signature[7] -eq 0x0a
    $iendOk = $tail[0] -eq 0x49 -and $tail[1] -eq 0x45 -and
        $tail[2] -eq 0x4e -and $tail[3] -eq 0x44 -and
        $tail[4] -eq 0xae -and $tail[5] -eq 0x42 -and
        $tail[6] -eq 0x60 -and $tail[7] -eq 0x82
    return $sigOk -and $iendOk
}

function Get-PngSize([string]$Path) {
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $width = ([int]$bytes[16] -shl 24) -bor ([int]$bytes[17] -shl 16) -bor
        ([int]$bytes[18] -shl 8) -bor [int]$bytes[19]
    $height = ([int]$bytes[20] -shl 24) -bor ([int]$bytes[21] -shl 16) -bor
        ([int]$bytes[22] -shl 8) -bor [int]$bytes[23]
    return @{ Width = $width; Height = $height }
}

function Get-ImageStats([string]$Path) {
    $bitmap = [System.Drawing.Bitmap]::FromFile($Path)
    try {
        $width = $bitmap.Width
        $height = $bitmap.Height
        $rect = New-Object System.Drawing.Rectangle 0, 0, $width, $height
        $data = $bitmap.LockBits(
            $rect,
            [System.Drawing.Imaging.ImageLockMode]::ReadOnly,
            [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        try {
            $bytes = New-Object byte[] ($data.Stride * $height)
            [Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
        } finally {
            $bitmap.UnlockBits($data)
        }
    } finally {
        $bitmap.Dispose()
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = -join ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })
    } finally {
        $sha.Dispose()
    }
    $colors = New-Object 'System.Collections.Generic.HashSet[int]'
    $pixels = $width * $height
    $step = [Math]::Max(1, [int]($pixels / 50000))
    for ($pixel = 0; $pixel -lt $pixels; $pixel += $step) {
        $at = $pixel * 4
        [void]$colors.Add([int]($bytes[$at] -bor ($bytes[$at + 1] -shl 8) -bor ($bytes[$at + 2] -shl 16)))
    }
    return @{ Hash = $hash; Unique = $colors.Count; W = $width; H = $height }
}

function Assert-CompleteShot([string]$Path, [string]$Label, [int]$MinWidth = 1, [int]$MinHeight = 1, [int]$MinColors = 20) {
    if (-not (Test-CompletePng $Path)) {
        Fail-Assertion "$Label is missing or an incomplete PNG: $Path"
    }
    $size = Get-PngSize $Path
    if ($size.Width -lt $MinWidth -or $size.Height -lt $MinHeight) {
        Fail-Assertion "$Label is $($size.Width)x$($size.Height), expected at least ${MinWidth}x${MinHeight}"
    }
    $stats = Get-ImageStats $Path
    if ($stats.Unique -lt $MinColors) {
        Fail-Assertion "$Label is visually flat: colors=$($stats.Unique) path=$Path"
    }
    return $stats
}

function Save-ClientShot([IntPtr]$Hwnd, [string]$Path) {
    Assert-ForegroundWindow $Hwnd 'client screenshot target'
    $rect = Get-ClientRect $Hwnd
    $origin = Get-ClientOrigin $Hwnd
    $width = $rect.Right - $rect.Left
    $height = $rect.Bottom - $rect.Top
    if ($width -lt 1 -or $height -lt 1) {
        Fail-Assertion "client area is ${width}x${height}"
    }
    $bitmap = New-Object System.Drawing.Bitmap $width, $height
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.CopyFromScreen(
            $origin.X, $origin.Y, 0, 0,
            (New-Object System.Drawing.Size $width, $height))
        $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $graphics.Dispose()
        $bitmap.Dispose()
    }
    return @{ X = $origin.X; Y = $origin.Y; W = $width; H = $height }
}

function Save-WindowShot([IntPtr]$Hwnd, [string]$Path) {
    Assert-ForegroundWindow $Hwnd 'window screenshot target'
    $rect = Get-WindowRect $Hwnd
    $width = $rect.Right - $rect.Left
    $height = $rect.Bottom - $rect.Top
    if ($width -lt 1 -or $height -lt 1) {
        Fail-Assertion "window rect is ${width}x${height}"
    }
    $bitmap = New-Object System.Drawing.Bitmap $width, $height
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.CopyFromScreen(
            $rect.Left, $rect.Top, 0, 0,
            (New-Object System.Drawing.Size $width, $height))
        $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $graphics.Dispose()
        $bitmap.Dispose()
    }
    return @{ X = $rect.Left; Y = $rect.Top; W = $width; H = $height }
}

function Save-DesktopShot([string]$Path) {
    $screens = @([System.Windows.Forms.Screen]::AllScreens)
    if ($screens.Count -lt 1) {
        Fail-Assertion 'Screen.AllScreens is empty'
    }
    $left = ($screens | ForEach-Object { $_.Bounds.Left } | Measure-Object -Minimum).Minimum
    $top = ($screens | ForEach-Object { $_.Bounds.Top } | Measure-Object -Minimum).Minimum
    $right = ($screens | ForEach-Object { $_.Bounds.Right } | Measure-Object -Maximum).Maximum
    $bottom = ($screens | ForEach-Object { $_.Bounds.Bottom } | Measure-Object -Maximum).Maximum
    $width = $right - $left
    $height = $bottom - $top
    $bitmap = New-Object System.Drawing.Bitmap $width, $height
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.CopyFromScreen($left, $top, 0, 0, (New-Object System.Drawing.Size $width, $height))
        $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $graphics.Dispose()
        $bitmap.Dispose()
    }
    return @{ X = $left; Y = $top; W = $width; H = $height }
}

function Find-UiaByName([IntPtr]$Hwnd, [string[]]$Names) {
    Assert-UiaAvailable
    try {
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($Hwnd)
        foreach ($name in $Names) {
            $condition = New-Object System.Windows.Automation.PropertyCondition -ArgumentList @(
                [System.Windows.Automation.AutomationElement]::NameProperty,
                $name)
            $element = $root.FindFirst(
                [System.Windows.Automation.TreeScope]::Descendants,
                $condition)
            if ($element) {
                return $element
            }
        }
    } catch {
        Fail-Assertion ("UIA lookup failed: " + $_.Exception.Message)
    }
    return $null
}

function Get-UiaCenter($Element) {
    if (-not $Element) {
        Fail-Assertion 'UIA element is null'
    }
    $rect = $Element.Current.BoundingRectangle
    if ($rect.Width -le 0 -or $rect.Height -le 0) {
        Fail-Assertion 'UIA element has an empty bounding rectangle'
    }
    return @{
        X = [int][Math]::Round($rect.Left + $rect.Width / 2.0)
        Y = [int][Math]::Round($rect.Top + $rect.Height / 2.0)
        Rect = $rect
    }
}

function Assert-Near([int]$Actual, [int]$Expected, [int]$Tolerance, [string]$Label) {
    if ([Math]::Abs($Actual - $Expected) -gt $Tolerance) {
        Fail-Assertion "$Label is $Actual, expected $Expected +/-$Tolerance"
    }
}
