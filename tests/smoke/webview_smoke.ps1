<#
.SYNOPSIS
    Windows WebView2 runtime/window smoke test.

.DESCRIPTION
    Runs build-win/webview_smoke.exe, which probes the real WebView2 runtime,
    creates a NaxUIWebView2 top-level window, loads HTML, evaluates JavaScript,
    and round-trips page -> native and native -> page messages.

    Without -Interactive this is the CI-safe path: it may report SKIP (with
    RUNTIME UNVERIFIED and the loader/runtime diagnostic) when the session has
    no visible desktop, or when the runtime is absent and
    -AllowUnverifiedRuntime is set.  It never prints PASS without the executable
    reporting a real window, eval result and both message round trips.

    With -Interactive it must run on the logged-in console desktop (Session 1,
    for example via tests/smoke/session1_exec.ps1).  It then also captures a
    real client-area screenshot and fails if the window, screenshot or message
    round trips are missing.
#>
param(
    [string]$Exe,
    [string]$OutDir,
    [switch]$Interactive,
    [switch]$AllowUnverifiedRuntime,
    [string]$LogFile
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $Root
if (-not $Exe) { $Exe = Join-Path $Root 'build-win\webview_smoke.exe' }
if (-not $OutDir) { $OutDir = Join-Path $Root 'build-win\smoke\webview' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
if (-not (Test-Path -LiteralPath $Exe)) { throw "missing $Exe; run scripts/build-webview.ps1 first" }
$Exe = (Resolve-Path -LiteralPath $Exe).Path

$transcribing = $false
if ($LogFile) {
    Start-Transcript -Path $LogFile -Force | Out-Null
    $transcribing = $true
}
function Done([int]$code) {
    if ($transcribing) { try { Stop-Transcript | Out-Null } catch {} }
    exit $code
}

$session = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
if ($Interactive -and $session -eq 0) {
    Write-Host 'FAIL interactive WebView2 smoke is in Session 0; launch it on the console desktop with tests/smoke/session1_exec.ps1.'
    Done 1
}

$stdout = Join-Path $OutDir 'webview_smoke.out.txt'
$stderr = Join-Path $OutDir 'webview_smoke.err.txt'
if (Test-Path -LiteralPath $stdout) { Remove-Item -LiteralPath $stdout -Force }
if (Test-Path -LiteralPath $stderr) { Remove-Item -LiteralPath $stderr -Force }
$startArgs = @{
    FilePath = $Exe
    PassThru = $true
    RedirectStandardOutput = $stdout
    RedirectStandardError = $stderr
}
if (-not $Interactive) { $startArgs.WindowStyle = 'Hidden' }
$process = Start-Process @startArgs

$screenshotOk = $false
$screenshotPath = Join-Path $OutDir 'webview2-shot.png'
if ($Interactive) {
    Add-Type -AssemblyName System.Drawing
    Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class WVSmoke {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  public struct RECT { public int Left, Top, Right, Bottom; }
  public struct POINT { public int X, Y; }
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hgt, uint flags);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
}
"@
    try { [void][WVSmoke]::SetProcessDPIAware() } catch {}

    function Find-WebViewWindow([int]$procId) {
        $script:found = [IntPtr]::Zero
        $cb = [WVSmoke+EnumProc] { param($h, $l)
            $wpid = 0
            [void][WVSmoke]::GetWindowThreadProcessId($h, [ref]$wpid)
            if ($wpid -eq $procId) {
                $name = New-Object System.Text.StringBuilder 256
                [void][WVSmoke]::GetClassName($h, $name, 256)
                if ($name.ToString() -eq 'NaxUIWebView2') { $script:found = $h; return $false }
            }
            return $true
        }
        [void][WVSmoke]::EnumWindows($cb, [IntPtr]::Zero)
        return $script:found
    }

    $hwnd = [IntPtr]::Zero
    for ($i = 0; $i -lt 80; $i++) {
        Start-Sleep -Milliseconds 250
        if ($process.HasExited) { break }
        $hwnd = Find-WebViewWindow $process.Id
        if ($hwnd -ne [IntPtr]::Zero) { break }
    }
    if ($hwnd -eq [IntPtr]::Zero) {
        Write-Host 'FAIL NaxUIWebView2 window was not created'
    } else {
        # Let the page paint before capturing; the example holds the window for
        # six seconds after PASS so this does not race teardown.
        Start-Sleep -Milliseconds 3000
        [void][WVSmoke]::ShowWindow($hwnd, 9)
        [void][WVSmoke]::SetWindowPos($hwnd, [IntPtr]::new(-1), 60, 60, 0, 0, 0x0041)
        [void][WVSmoke]::BringWindowToTop($hwnd)
        [void][WVSmoke]::SetForegroundWindow($hwnd)
        Start-Sleep -Milliseconds 800
        [void][WVSmoke]::SetWindowPos($hwnd, [IntPtr]::new(-1), 60, 60, 0, 0, 0x0041)
        [void][WVSmoke]::BringWindowToTop($hwnd)
        Start-Sleep -Milliseconds 300
        $rect = New-Object WVSmoke+RECT
        $origin = New-Object WVSmoke+POINT
        if (-not [WVSmoke]::GetClientRect($hwnd, [ref]$rect) -or -not [WVSmoke]::ClientToScreen($hwnd, [ref]$origin)) {
            Write-Host 'FAIL could not read the WebView2 client rectangle'
        } else {
            $w = $rect.Right - $rect.Left
            $h = $rect.Bottom - $rect.Top
            if ($w -lt 300 -or $h -lt 200) {
                Write-Host "FAIL WebView2 client area is too small: ${w}x${h}"
            } else {
                $bmp = New-Object System.Drawing.Bitmap $w, $h
                $graphics = [System.Drawing.Graphics]::FromImage($bmp)
                $graphics.CopyFromScreen($origin.X, $origin.Y, 0, 0, (New-Object System.Drawing.Size $w, $h))
                $graphics.Dispose()
                $bmp.Save($screenshotPath, [System.Drawing.Imaging.ImageFormat]::Png)
                $bmp.Dispose()
                $bits = [System.Drawing.Bitmap]::FromFile($screenshotPath)
                $data = $bits.LockBits((New-Object System.Drawing.Rectangle 0, 0, $bits.Width, $bits.Height),
                    [System.Drawing.Imaging.ImageLockMode]::ReadOnly,
                    [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
                $bytes = New-Object byte[] ($data.Stride * $bits.Height)
                [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
                $bits.UnlockBits($data)
                $bits.Dispose()
                $colors = New-Object 'System.Collections.Generic.HashSet[int]'
                for ($i = 0; $i -lt $bytes.Length; $i += 160) {
                    [void]$colors.Add([int]($bytes[$i] -bor ($bytes[$i + 1] -shl 8) -bor ($bytes[$i + 2] -shl 16)))
                }
                $pngBytes = (Get-Item -LiteralPath $screenshotPath).Length
                $isPng = $bytes.Length -gt 0
                if ($isPng -and $pngBytes -gt 5000 -and $colors.Count -gt 5) {
                    $screenshotOk = $true
                    Write-Host "PASS webview2 screenshot ${w}x${h} bytes=$pngBytes colors=$($colors.Count) shot=$screenshotPath"
                } else {
                    Write-Host "FAIL webview2 screenshot weak ${w}x${h} bytes=$pngBytes colors=$($colors.Count)"
                }
            }
        }
    }
}

$deadline = [DateTime]::UtcNow.AddSeconds(45)
while (-not $process.HasExited -and [DateTime]::UtcNow -lt $deadline) {
    Start-Sleep -Milliseconds 100
}
if (-not $process.HasExited) {
    Write-Host 'FAIL webview_smoke timed out'
    Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
    Done 1
}

$output = if (Test-Path -LiteralPath $stdout) { Get-Content -LiteralPath $stdout -Raw } else { '' }
$errors = if (Test-Path -LiteralPath $stderr) { Get-Content -LiteralPath $stderr -Raw } else { '' }
Write-Host $output
if ($errors) { Write-Host $errors }

$diagnostic = ''
$match = [regex]::Match($output, 'diagnostic:\s*(.+)')
if ($match.Success) { $diagnostic = $match.Groups[1].Value.Trim() }

if ($output -match '\[webview-smoke\] PASS') {
    if ($Interactive -and -not $screenshotOk) {
        Write-Host 'SUMMARY FAIL: the window and message round trips passed but no usable screenshot was captured'
        Done 1
    }
    Write-Host "SUMMARY PASS: WebView2 window, JS evaluation and bidirectional messaging verified (session=$session)"
    Done 0
}

if ($output -match '\[webview-smoke\] UNAVAILABLE') {
    Write-Host "WebView2 runtime UNVERIFIED: $diagnostic"
    if ($Interactive) { Done 1 }
    if ($AllowUnverifiedRuntime) {
        Write-Host 'SUMMARY SKIP: WebView2 loader/runtime unavailable; build glue and diagnostic shipped, runtime unverified'
        Done 0
    }
    Write-Host 'SUMMARY FAIL: WebView2 runtime is unavailable; install the Evergreen WebView2 runtime.'
    Done 2
}

if ($output -match '\[webview-smoke\] NOT-READY') {
    if ($Interactive) {
        Write-Host "SUMMARY FAIL: WebView2 controller/window did not become ready: $diagnostic"
        Done 1
    }
    if ($session -eq 0) {
        Write-Host "SUMMARY SKIP: WebView2 runtime probe ran in Session 0 (no visible desktop); controller/window unverified: $diagnostic"
        if ($AllowUnverifiedRuntime) { Done 0 }
        Done 2
    }
    Write-Host "SUMMARY FAIL: WebView2 controller/window did not become ready: $diagnostic"
    Done 1
}

Write-Host 'SUMMARY FAIL: webview_smoke did not report PASS; see output above'
Done 1
