<#
.SYNOPSIS
    Windows smoke test for the NaxUI native backend.

.DESCRIPTION
    Without -Interactive this verifies the headless part that also runs on a
    CI service session: the example renders the shared Nax node tree through
    the real Win32/DIB backend (DirectWrite/D2D text with GDI fallback) into a
    non-empty PNG.

    With -Interactive it additionally drives a real window on the current
    desktop: it finds the NaxUIWin32 window, captures the client area, types
    printable characters, clicks the +1 button, resizes, and sends WM_CLOSE.
    This branch must be launched from an interactive Win32 desktop; a CI
    service session has no visible desktop, so CI reports the GUI step as
    skipped rather than claiming a window run.
#>
param(
    [string]$Exe,
    [string]$OutDir,
    [switch]$Interactive,
    [switch]$RequireD3D,
    [switch]$RequireUIA,
    [string]$LogFile
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $Root
$transcribing = $false
if ($LogFile) {
    Start-Transcript -Path $LogFile -Force | Out-Null
    $transcribing = $true
}
function Done([int]$code) {
    if ($transcribing) { try { Stop-Transcript | Out-Null } catch {} }
    exit $code
}

if (-not $Exe) { $Exe = Join-Path $Root 'build-win\run\native_counter.exe' }
if (-not $OutDir) { $OutDir = Join-Path $Root 'build-win\smoke' }
if (-not (Test-Path $Exe)) { throw "missing $Exe; run scripts/build-native.ps1 first" }
$Exe = (Resolve-Path $Exe).Path
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$failures = @()
function Pass([string]$m) { Write-Host "PASS $m" }
function Fail([string]$m) { Write-Host "FAIL $m"; $script:failures += $m }

# A PNG is only complete once its IEND chunk is on disk. Waiting for the
# path alone can race the snapshot writer and kill native_counter mid-flush.
function Test-CompletePng([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    $signature = $null
    $iend = $null
    try {
        $stream = [System.IO.File]::Open(
            $path,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::ReadWrite)
        try {
            if ($stream.Length -lt 1000) { return $false }
            $signature = New-Object byte[] 8
            [void]$stream.Read($signature, 0, $signature.Length)
            $iend = New-Object byte[] 12
            [void]$stream.Seek(-12, [System.IO.SeekOrigin]::End)
            [void]$stream.Read($iend, 0, $iend.Length)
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
    $iendOk = $iend[4] -eq 0x49 -and $iend[5] -eq 0x45 -and
        $iend[6] -eq 0x4e -and $iend[7] -eq 0x44 -and
        $iend[8] -eq 0xae -and $iend[9] -eq 0x42 -and
        $iend[10] -eq 0x60 -and $iend[11] -eq 0x82
    return $sigOk -and $iendOk
}

# ---- Headless snapshot: real Win32/DIB rendering written straight to a PNG. ----
$snapDir = Join-Path $OutDir 'snapshot'
New-Item -ItemType Directory -Force -Path $snapDir | Out-Null
$png = Join-Path $snapDir 'naxui-native.png'
$complete = $false
for ($attempt = 1; $attempt -le 2 -and -not $complete; $attempt++) {
    $attemptDir = Join-Path $snapDir "attempt-$attempt"
    New-Item -ItemType Directory -Force -Path $attemptDir | Out-Null
    $stdout = Join-Path $attemptDir 'stdout.txt'
    $stderr = Join-Path $attemptDir 'stderr.txt'
    if (Test-Path $png) { Remove-Item -LiteralPath $png -Force }
    $snap = Start-Process -FilePath $Exe -WorkingDirectory $snapDir -PassThru `
        -RedirectStandardOutput $stdout `
        -RedirectStandardError $stderr
    $deadline = [DateTime]::UtcNow.AddSeconds(20)
    while (-not (Test-CompletePng $png) -and [DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 200
        if ($snap.HasExited) { break }
    }
    $complete = Test-CompletePng $png
    if (-not $snap.HasExited) {
        try { $snap.Kill(); $snap.WaitForExit(5000) } catch {}
    }
    if (-not $complete) {
        Write-Host "INFO snapshot attempt $attempt did not produce a complete PNG"
        if (Test-Path $stdout) { Write-Host "--- stdout attempt $attempt"; Get-Content $stdout }
        if (Test-Path $stderr) { Write-Host "--- stderr attempt $attempt"; Get-Content $stderr }
        if ($attempt -lt 2) { Start-Sleep -Milliseconds 500 }
    }
}
if (-not $complete) {
    Fail 'snapshot png was not written to completion (two attempts)'
} else {
    $bytes = [System.IO.File]::ReadAllBytes($png)
    $signature = ($bytes.Length -ge 24) -and
        $bytes[0] -eq 0x89 -and $bytes[1] -eq 0x50 -and $bytes[2] -eq 0x4e -and $bytes[3] -eq 0x47 -and
        $bytes[4] -eq 0x0d -and $bytes[5] -eq 0x0a -and $bytes[6] -eq 0x1a -and $bytes[7] -eq 0x0a
    if (-not $signature) { Fail 'snapshot is not a PNG' }
    $w = if ($bytes.Length -ge 20) { ([int]$bytes[16] -shl 24) -bor ([int]$bytes[17] -shl 16) -bor ([int]$bytes[18] -shl 8) -bor [int]$bytes[19] } else { 0 }
    $h = if ($bytes.Length -ge 24) { ([int]$bytes[20] -shl 24) -bor ([int]$bytes[21] -shl 16) -bor ([int]$bytes[22] -shl 8) -bor [int]$bytes[23] } else { 0 }
    if ($signature -and $bytes.Length -gt 1000 -and $w -ge 400 -and $h -ge 500) {
        Pass "snapshot png bytes=$($bytes.Length) size=${w}x${h}"
    } else {
        Fail "snapshot png empty or malformed bytes=$($bytes.Length) size=${w}x${h}"
    }
}

# ---- Backend identity markers: the PE must advertise the GPU path honestly. ----
$exeBytes = [System.IO.File]::ReadAllBytes($Exe)
$exeText = [System.Text.Encoding]::ASCII.GetString($exeBytes)
foreach ($marker in @('windows-d3d11', 'windows-d3d11-warp', 'windows-win32-gdi',
                      'NAXUI_WINDOWS_BACKEND', 'flip-model',
                      'directwrite-d2d-color', 'D2D1CreateFactory',
                      'DWriteCreateFactory',
                      'D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT',
                      'using GDI text fallback', 'windows-uia',
                      'UiaReturnRawElementProvider', 'UIAutomationCore.dll')) {
    if ($exeText.Contains($marker)) {
        Pass "backend marker present: $marker"
    } else {
        Fail "backend marker missing: $marker"
    }
}
# UIAutomationCore.dll is also referenced as UTF-16 by LoadLibraryW.
$exeUtf16Length = $exeBytes.Length - ($exeBytes.Length % 2)
$exeUtf16 = [System.Text.Encoding]::Unicode.GetString($exeBytes, 0, $exeUtf16Length)
if ($exeUtf16.Contains('UIAutomationCore.dll')) {
    Pass 'uia loader marker present (UTF-16): UIAutomationCore.dll'
} else {
    Fail 'uia loader marker missing (UTF-16): UIAutomationCore.dll'
}
if ($exeText.Contains('no GDI fallback')) {
    Pass 'fail-closed diagnostic present: no GDI fallback'
} else {
    Fail 'fail-closed diagnostic missing: no GDI fallback'
}

# ---- Fail-closed check: an injected D3D11 init failure must never fall back to GDI. ----
$failDir = Join-Path $OutDir 'failclosed'
New-Item -ItemType Directory -Force -Path $failDir | Out-Null
$savedFailHooks = $env:NAXUI_TEST_HOOKS
$savedFailBackend = $env:NAXUI_WINDOWS_BACKEND
$savedFailInit = $env:NAXUI_D3D_FAIL_INIT
try {
    $env:NAXUI_TEST_HOOKS = '1'
    $env:NAXUI_WINDOWS_BACKEND = 'd3d11'
    $env:NAXUI_D3D_FAIL_INIT = '1'
    $failStdout = Join-Path $failDir 'stdout.txt'
    $failStderr = Join-Path $failDir 'stderr.txt'
    $fp = Start-Process -FilePath $Exe -WorkingDirectory $failDir -PassThru `
        -RedirectStandardOutput $failStdout -RedirectStandardError $failStderr
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while (-not $fp.HasExited -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 200 }
    if (-not $fp.HasExited) { try { $fp.Kill() } catch {} }
    $failErr = if (Test-Path $failStderr) { Get-Content $failStderr -Raw } else { '' }
    if ($failErr -match 'no GDI fallback') {
        Pass 'fail-closed: NAXUI_WINDOWS_BACKEND=d3d11 refused the GDI fallback'
    } elseif ($failErr -match 'no window backend available') {
        Pass 'fail-closed: no window backend in this session (D3D not claimed)'
    } else {
        Fail "fail-closed diagnostic unexpected: $failErr"
    }
    if ($failErr -match 'device active') {
        Fail 'fail-closed run claimed an active D3D11 device'
    }
} finally {
    if ($null -eq $savedFailHooks) { Remove-Item Env:\NAXUI_TEST_HOOKS -ErrorAction SilentlyContinue } else { $env:NAXUI_TEST_HOOKS = $savedFailHooks }
    if ($null -eq $savedFailBackend) { Remove-Item Env:\NAXUI_WINDOWS_BACKEND -ErrorAction SilentlyContinue } else { $env:NAXUI_WINDOWS_BACKEND = $savedFailBackend }
    if ($null -eq $savedFailInit) { Remove-Item Env:\NAXUI_D3D_FAIL_INIT -ErrorAction SilentlyContinue } else { $env:NAXUI_D3D_FAIL_INIT = $savedFailInit }
}

if (-not $Interactive) {
    Write-Host 'SKIP gui: pass -Interactive from a real desktop to drive window, screenshot, input and resize'
    Write-Host 'SKIP d3d11-present/ime/msaa evidence: requires an interactive Win32 desktop; CI only checks headless render + marker strings'
    Write-Host 'SKIP uia tree: a real UI Automation client needs an interactive Win32 desktop; CI only checks static provider markers'
    Write-Host 'SKIP uia events: a real UI Automation event client needs an interactive Win32 desktop; CI does not claim event delivery'
    if ($failures.Count -gt 0) { Write-Host "SUMMARY FAIL ($($failures -join '; '))"; Done 1 }
    Write-Host 'SUMMARY PASS'
    Done 0
}

# ---- Interactive desktop: real window, screenshots, click, keyboard, resize. ----
$guiTmp = Join-Path $OutDir 'gui\tmp'
New-Item -ItemType Directory -Force -Path $guiTmp | Out-Null
$env:TEMP = $guiTmp
$env:TMP = $guiTmp
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Accessibility
Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class W {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  public struct RECT { public int Left, Top, Right, Bottom; }
  public struct POINT { public int X, Y; }
  [StructLayout(LayoutKind.Sequential)] public struct COPYDATASTRUCT { public IntPtr dwData; public int cbData; public IntPtr lpData; }
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", SetLastError=true)] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll", SetLastError=true)] public static extern bool GetClientRect(IntPtr h, out RECT r);
  [DllImport("user32.dll", SetLastError=true)] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
  [DllImport("user32.dll", SetLastError=true)] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hgt, uint flags);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr w, ref COPYDATASTRUCT l);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("oleacc.dll")] public static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out object ppv);
}
"@
try { [void][W]::SetProcessDPIAware() } catch {}

function Find-AppWindow([int]$procId) {
  $script:found = [IntPtr]::Zero
  $cb = [W+EnumProc] { param($h, $l)
    $wpid = 0
    [void][W]::GetWindowThreadProcessId($h, [ref]$wpid)
    if ($wpid -eq $procId) {
      $cn = New-Object System.Text.StringBuilder 256
      [void][W]::GetClassName($h, $cn, 256)
      if ($cn.ToString() -eq 'NaxUIWin32') { $script:found = $h; return $false }
    }
    return $true
  }
  [void][W]::EnumWindows($cb, [IntPtr]::Zero)
  return $script:found
}

function WindowTitle([IntPtr]$hwnd) {
  $sb = New-Object System.Text.StringBuilder 512
  [void][W]::GetWindowText($hwnd, $sb, 512)
  return $sb.ToString()
}

# Deterministic IME hook: the native window accepts WM_COPYDATA test hooks when
# NAXUI_TEST_HOOKS=1.  Codes match NAXUI_TEST_HOOK_PREEDIT/COMMIT in win32.c.
function Send-PreeditHook([IntPtr]$hwnd, [int]$caret, [byte[]]$utf8) {
  $payload = New-Object byte[] ($utf8.Length + 4)
  [Array]::Copy([BitConverter]::GetBytes([int]$caret), 0, $payload, 0, 4)
  [Array]::Copy($utf8, 0, $payload, 4, $utf8.Length)
  $h = [Runtime.InteropServices.Marshal]::AllocHGlobal($payload.Length)
  try {
    [Runtime.InteropServices.Marshal]::Copy($payload, 0, $h, $payload.Length)
    $cds = New-Object W+COPYDATASTRUCT
    $cds.dwData = [IntPtr]0x4e415850
    $cds.cbData = $payload.Length
    $cds.lpData = $h
    [void][W]::SendMessageW($hwnd, 0x004A, [IntPtr]0, [ref]$cds)
  } finally {
    [Runtime.InteropServices.Marshal]::FreeHGlobal($h)
  }
}

function Send-CommitHook([IntPtr]$hwnd, [byte[]]$utf8) {
  $h = [Runtime.InteropServices.Marshal]::AllocHGlobal($utf8.Length)
  try {
    [Runtime.InteropServices.Marshal]::Copy($utf8, 0, $h, $utf8.Length)
    $cds = New-Object W+COPYDATASTRUCT
    $cds.dwData = [IntPtr]0x4e415843
    $cds.cbData = $utf8.Length
    $cds.lpData = $h
    [void][W]::SendMessageW($hwnd, 0x004A, [IntPtr]0, [ref]$cds)
  } finally {
    [Runtime.InteropServices.Marshal]::FreeHGlobal($h)
  }
}

function Get-AccObject([IntPtr]$hwnd) {
  $iid = [Accessibility.IAccessible].GUID
  $acc = $null
  $hr = [W]::AccessibleObjectFromWindow($hwnd, [uint32]4294967292, [ref]$iid, [ref]$acc)
  return @{ Hr = $hr; Acc = $acc }
}

function Shot([IntPtr]$hwnd, [string]$path) {
  $r = New-Object W+RECT
  if (-not [W]::GetWindowRect($hwnd, [ref]$r)) { throw 'GetWindowRect failed' }
  $w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($r.Left, $r.Top, 0, 0, (New-Object System.Drawing.Size $w, $h))
  $g.Dispose(); $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  return @{ W = $w; H = $h }
}

function Stats([string]$path) {
  $bmp = [System.Drawing.Bitmap]::FromFile($path)
  $rect = New-Object System.Drawing.Rectangle 0, 0, $bmp.Width, $bmp.Height
  $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $bytes = New-Object byte[] ($data.Stride * $bmp.Height)
  [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
  $bmp.UnlockBits($data); $w = $bmp.Width; $h = $bmp.Height; $bmp.Dispose()
  $sha = [System.Security.Cryptography.SHA1]::Create()
  $hash = -join ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })
  $sha.Dispose()
  $set = New-Object 'System.Collections.Generic.HashSet[int]'
  for ($i = 0; $i -lt $bytes.Length; $i += 160) {
    [void]$set.Add([int]($bytes[$i] -bor ($bytes[$i + 1] -shl 8) -bor ($bytes[$i + 2] -shl 16)))
  }
  return @{ Hash = $hash; Unique = $set.Count; W = $w; H = $h }
}

function ShotClient([IntPtr]$hwnd, [string]$path) {
  $r = New-Object W+RECT
  if (-not [W]::GetClientRect($hwnd, [ref]$r)) { throw 'GetClientRect failed' }
  $p = New-Object W+POINT
  $p.X = 0; $p.Y = 0
  if (-not [W]::ClientToScreen($hwnd, [ref]$p)) { throw 'ClientToScreen failed' }
  $w = $r.Right; $h = $r.Bottom
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($p.X, $p.Y, 0, 0, (New-Object System.Drawing.Size $w, $h))
  $g.Dispose(); $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  return @{ W = $w; H = $h }
}

function Click([IntPtr]$hwnd, [int]$x, [int]$y) {
  $lp = [IntPtr](($y -shl 16) -bor ($x -band 0xFFFF))
  [void][W]::SendMessageW($hwnd, 0x0201, [IntPtr]1, $lp)
  [void][W]::SendMessageW($hwnd, 0x0202, [IntPtr]0, $lp)
}

$guiDir = Join-Path $OutDir 'gui'
New-Item -ItemType Directory -Force -Path $guiDir | Out-Null
$p = $null
$savedHooks = $env:NAXUI_TEST_HOOKS
$savedBackend = $env:NAXUI_WINDOWS_BACKEND
try {
  $env:NAXUI_TEST_HOOKS = '1'
  if ($RequireD3D) {
    $env:NAXUI_WINDOWS_BACKEND = 'd3d11'
  } else {
    Remove-Item Env:\NAXUI_WINDOWS_BACKEND -ErrorAction SilentlyContinue
  }
  $p = Start-Process -FilePath $Exe -WorkingDirectory $guiDir -PassThru
  $hwnd = [IntPtr]::Zero
  for ($i = 0; $i -lt 60; $i++) {
    Start-Sleep -Milliseconds 250
    if ($p.HasExited) { break }
    $hwnd = Find-AppWindow $p.Id
    if ($hwnd -ne [IntPtr]::Zero) { break }
  }
  if ($hwnd -eq [IntPtr]::Zero) { throw 'NaxUIWin32 window not found' }
  [void][W]::ShowWindow($hwnd, 5)
  [void][W]::SetForegroundWindow($hwnd)
  [void][W]::SetWindowPos($hwnd, [IntPtr]::Zero, 40, 40, 0, 0, 0x0005)
  Start-Sleep -Milliseconds 700

  $title = WindowTitle $hwnd
  if ($RequireD3D) {
    if ($title -match '\[windows-d3d11(-warp)?\]') {
      Pass "backend marker $title"
    } else {
      Fail "backend marker is not D3D11: $title"
    }
  } else {
    if ($title -match '\[(windows-d3d11(-warp)?|windows-win32-gdi)\]') {
      Pass "backend marker $title"
    } else {
      Fail "backend marker missing: $title"
    }
  }

  $initial = Join-Path $guiDir 'shot_initial.png'
  $r0 = Shot $hwnd $initial
  $s0 = Stats $initial
  $client = Join-Path $guiDir 'shot_initial_client.png'
  $c0 = ShotClient $hwnd $client
  if ($s0.Unique -gt 50 -and $r0.W -ge 400 -and $r0.H -ge 500) {
    Pass "gui render $($r0.W)x$($r0.H) colors=$($s0.Unique) shot=$initial"
  } else {
    Fail "gui render weak $($r0.W)x$($r0.H) colors=$($s0.Unique)"
  }
  if ($c0.W -eq 480 -and $c0.H -eq 620) {
    Pass "gui client screenshot $($c0.W)x$($c0.H) shot=$client"
  } else {
    Fail "gui client screenshot unexpected size $($c0.W)x$($c0.H)"
  }

  Click $hwnd 150 425
  Start-Sleep -Milliseconds 400
  foreach ($ch in 'NaxUI'.ToCharArray()) { [void][W]::SendMessageW($hwnd, 0x0102, [IntPtr][int]$ch, [IntPtr]1) }
  Start-Sleep -Milliseconds 700
  $keyboard = Join-Path $guiDir 'shot_keyboard.png'
  Shot $hwnd $keyboard | Out-Null
  $sk = Stats $keyboard
  if ($sk.Hash -ne $s0.Hash) { Pass "gui keyboard changed framebuffer shot=$keyboard" } else { Fail 'gui keyboard did not change framebuffer' }

  # ---- Deterministic IME preedit + commit through the NAXUI_TEST_HOOKS path. ----
  $hello = [byte[]](0xE4, 0xBD, 0xA0, 0xE5, 0xA5, 0xBD) # UTF-8 for U+4F60 U+597D
  $helloText = [string][char]0x4F60 + [string][char]0x597D
  Click $hwnd 150 425
  Start-Sleep -Milliseconds 300
  $beforePreedit = Join-Path $guiDir 'shot_before_preedit.png'
  Shot $hwnd $beforePreedit | Out-Null
  $sBefore = Stats $beforePreedit
  Send-PreeditHook $hwnd 6 $hello
  Start-Sleep -Milliseconds 700
  $preedit = Join-Path $guiDir 'shot_preedit.png'
  Shot $hwnd $preedit | Out-Null
  $sPreedit = Stats $preedit
  if ($sPreedit.Hash -ne $sBefore.Hash) {
    Pass "ime preedit rendered marked text shot=$preedit"
  } else {
    Fail 'ime preedit did not change framebuffer'
  }
  Send-CommitHook $hwnd $hello
  Start-Sleep -Milliseconds 700
  $commit = Join-Path $guiDir 'shot_commit.png'
  Shot $hwnd $commit | Out-Null
  $sCommit = Stats $commit
  if ($sCommit.Hash -ne $sPreedit.Hash) {
    Pass "ime commit rendered text shot=$commit"
  } else {
    Fail 'ime commit did not change framebuffer'
  }

  # ---- Real UIA client over the same a11y tree ----------------------------
  # The probe walks the live provider (IRawElementProviderFragmentRoot), reads
  # the IME-committed ValuePattern, and drives the +1 button through
  # InvokePattern so the counter must move 12 -> 13.  A real assertion failure
  # is always a failure; only an unavailable UIA precondition may be skipped,
  # and -RequireUIA turns even that into a failure.
  $uiaProbe = Join-Path $PSScriptRoot 'native_uia_probe.ps1'
  $uiaLog = Join-Path $guiDir 'uia_probe.log'
  $probeStdout = Join-Path $guiDir 'uia_probe.stdout.txt'
  $probeStderr = Join-Path $guiDir 'uia_probe.stderr.txt'
  $probeArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $uiaProbe,
                 '-Hwnd', [string]($hwnd.ToInt64()), '-ExpectCommitted', '-LogFile', $uiaLog)
  if ($RequireUIA) { $probeArgs += '-RequireUIA' }
  $probeProc = Start-Process -FilePath 'powershell.exe' -ArgumentList $probeArgs -Wait -PassThru `
    -WindowStyle Hidden -RedirectStandardOutput $probeStdout -RedirectStandardError $probeStderr
  $uiaExit = $probeProc.ExitCode
  if ($uiaExit -eq 0) {
    Pass "uia tree/value/invoke verified log=$uiaLog"
  } elseif ($uiaExit -eq 3) {
    if ($RequireUIA) { Fail 'uia probe skipped a precondition despite -RequireUIA' }
    else { Write-Host "SKIP uia probe precondition unavailable log=$uiaLog" }
  } else {
    Fail "uia probe failed exit=$uiaExit log=$uiaLog"
  }

  # ---- Real UIA event client over the same live provider -------------------
  # Subscribes to Invoke/Text/Selection/Structure/PropertyChanged and drives
  # input, click, SetValue, Toggle, Select and resize. This is the automated
  # fallback for the screen-reader E2E: it proves the provider raises real UIA
  # events in Session 1 even when NVDA cannot be run unattended.
  $uiaEvents = Join-Path $PSScriptRoot 'native_uia_events.ps1'
  $eventsLog = Join-Path $guiDir 'uia_events.log'
  $eventsStdout = Join-Path $guiDir 'uia_events.stdout.txt'
  $eventsStderr = Join-Path $guiDir 'uia_events.stderr.txt'
  $eventsArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $uiaEvents,
                  '-Hwnd', [string]($hwnd.ToInt64()), '-LogFile', $eventsLog)
  if ($RequireUIA) { $eventsArgs += '-RequireEvents' }
  $eventsProc = Start-Process -FilePath 'powershell.exe' -ArgumentList $eventsArgs -Wait -PassThru `
    -WindowStyle Hidden -RedirectStandardOutput $eventsStdout -RedirectStandardError $eventsStderr
  $eventsExit = $eventsProc.ExitCode
  if ($eventsExit -eq 0) {
    Pass "uia events Invoke/Text/Selection/Structure/PropertyChanged verified log=$eventsLog"
  } elseif ($eventsExit -eq 3) {
    if ($RequireUIA) { Fail 'uia event client skipped a precondition despite -RequireUIA' }
    else { Write-Host "SKIP uia event client precondition unavailable log=$eventsLog" }
  } else {
    Fail "uia event client failed exit=$eventsExit log=$eventsLog"
  }

  # Raw mouse click path must still change the framebuffer after UIA Invoke
  # moved the counter 12 -> 13; this click moves it 13 -> 14.
  Click $hwnd 143 295
  Start-Sleep -Milliseconds 700
  $click = Join-Path $guiDir 'shot_click.png'
  Shot $hwnd $click | Out-Null
  $sc = Stats $click
  if ($sc.Hash -ne $sCommit.Hash) { Pass "gui click changed framebuffer shot=$click" } else { Fail 'gui click did not change framebuffer' }

  # ---- MSAA bridge: query the real process through oleacc. ----
  $accInfo = Get-AccObject $hwnd
  if ($null -eq $accInfo.Acc) {
    Fail ("msaa AccessibleObjectFromWindow hr=0x{0:x8}" -f $accInfo.Hr)
  } else {
    $acc = $accInfo.Acc
    $children = [int]$acc.accChildCount
    $roles = @{}
    $names = @()
    for ($c = 1; $c -le $children; $c++) {
      try {
        $role = [int]$acc.accRole($c)
        if ($roles.ContainsKey($role)) { $roles[$role]++ } else { $roles[$role] = 1 }
        $names += [string]$acc.accName($c)
      } catch {}
    }
    if ($children -ge 6 -and $roles.ContainsKey(42) -and $roles.ContainsKey(48)) {
      Pass "msaa root children=$children textbox(42)=$($roles[42]) progressbar(48)=$($roles[48])"
    } else {
      Fail "msaa tree incomplete children=$children roles=$($roles.Keys -join ',')"
    }
    $value = ''
    try { $value = [string]$acc.accValue(4) } catch {}
    # The UIA event client types extra characters into the first Edit to drive
    # text/selection events, so assert the IME-committed text is present rather
    # than requiring it to be the final suffix.
    if ($value.Contains($helloText)) {
      Pass "msaa value after ime commit=<${value}>"
    } else {
      Fail "msaa value after ime commit unexpected <${value}>"
    }
  }

  [void][W]::SetWindowPos($hwnd, [IntPtr]::Zero, 40, 40, 620, 420, 0x0004)
  Start-Sleep -Milliseconds 900
  $resize = Join-Path $guiDir 'shot_resize.png'
  $rr = Shot $hwnd $resize
  $sr = Stats $resize
  if (($rr.W -ne $r0.W -or $rr.H -ne $r0.H) -and $sr.Hash -ne $sc.Hash) {
    Pass "gui resize $($rr.W)x$($rr.H) repainted shot=$resize"
  } else {
    Fail 'gui resize did not relayout/repaint'
  }

  [void][W]::SendMessageW($hwnd, 0x0010, [IntPtr]0, [IntPtr]0)
  $exited = $false
  for ($i = 0; $i -lt 20; $i++) { Start-Sleep -Milliseconds 250; if ($p.HasExited) { $exited = $true; break } }
  if ($exited) { Pass 'gui WM_CLOSE exited the event loop' } else { Fail 'gui WM_CLOSE did not exit' }
} catch {
  Fail ("gui " + $_.Exception.Message)
} finally {
  if ($p -and -not $p.HasExited) { try { $p.Kill() } catch {} }
  if ($null -eq $savedHooks) { Remove-Item Env:\NAXUI_TEST_HOOKS -ErrorAction SilentlyContinue } else { $env:NAXUI_TEST_HOOKS = $savedHooks }
  if ($null -eq $savedBackend) { Remove-Item Env:\NAXUI_WINDOWS_BACKEND -ErrorAction SilentlyContinue } else { $env:NAXUI_WINDOWS_BACKEND = $savedBackend }
}

if ($failures.Count -gt 0) { Write-Host "SUMMARY FAIL ($($failures -join '; '))"; Done 1 }
Write-Host 'SUMMARY PASS'
Done 0
