<#
.SYNOPSIS
    Real screen-reader E2E attempt for the NaxUI native Win32 backend.

.DESCRIPTION
    Launches the native sample and a real NVDA instance (installed at
    $NvdaPath) on the interactive Session 1 desktop, then uses real SendInput
    mouse clicks (not WM_ messages, so NVDA's hook observes them) to focus the
    textbox and activate the checkbox. NVDA is started with an isolated
    --config-path that turns on the Speech Viewer, and its spoken output is read
    back from the Speech Viewer window. The script asserts that NVDA spoke at
    least one control name/value and reported at least one toggle activation.

    This script is fail-closed: if NVDA cannot be started non-interactively,
    the Speech Viewer cannot be read, or no speech is captured, it records the
    exact blocker, writes a manual runbook reference, and exits nonzero unless
    -AllowSkip is given. It never fabricates spoken output.

    Exit codes:
      0  real NVDA spoken name/value + activation captured
      1  a real screen-reader assertion failed (fail-closed)
      3  a precondition was unavailable and -AllowSkip was set
#>
param(
    [string]$Exe,
    [string]$NvdaPath = 'C:\Program Files\NVDA\nvda.exe',
    [string]$WorkDir,
    [int]$TimeoutSeconds = 60,
    [switch]$AllowSkip,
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

$script:failures = @()
$script:blocker = ''
function Pass([string]$m) { Write-Host "PASS $m" }
function Fail([string]$m) { Write-Host "FAIL $m"; $script:failures += $m }
function Blocker([string]$m) { Write-Host "BLOCKER $m"; $script:blocker = $m }
function Has-Text([string]$haystack, [string]$needle) {
  if (-not $haystack -or -not $needle) { return $false }
  return $haystack.Contains($needle)
}

function Finish([int]$code) {
    if ($code -eq 0 -and $script:failures.Count -gt 0) { $code = 1 }
    if ($transcribing) { try { Stop-Transcript | Out-Null } catch {} }
    if ($script:blocker) { Write-Host ("BLOCKER-RECORD " + $script:blocker) }
    if ($code -eq 0) {
        Write-Host 'SUMMARY PASS'
    } else {
        Write-Host ("SUMMARY FAIL (" + ($script:failures -join '; ') + ")")
    }
    exit $code
}

if (-not $Exe) { $Exe = Join-Path $Root 'build-win\native_counter.exe' }
if (-not (Test-Path -LiteralPath $Exe)) { Fail "missing exe: $Exe"; Finish 1 }
$Exe = (Resolve-Path -LiteralPath $Exe).Path
if (-not $WorkDir) { $WorkDir = Join-Path (Split-Path -Parent $Exe) 'nvda-e2e' }
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

if (-not (Test-Path -LiteralPath $NvdaPath)) {
    Blocker "NVDA not installed at $NvdaPath"
    if ($AllowSkip) { Finish 3 }
    Fail 'NVDA unavailable (fail-closed: refusing to claim screen-reader E2E)'
    Finish 1
}

try {
    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
    Add-Type -AssemblyName System.Windows.Forms
} catch {
    Blocker ("UIAutomationClient unavailable: " + $_.Exception.Message)
    if ($AllowSkip) { Finish 3 }
    Fail 'UIAutomationClient unavailable (fail-closed)'
    Finish 1
}

Add-Type @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class Nv {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr h, EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr w, StringBuilder l);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern IntPtr SetFocus(IntPtr h);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool attach);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr extra);
  public static void ClickScreen(int x, int y) {
    SetCursorPos(x, y);
    System.Threading.Thread.Sleep(80);
    mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
    System.Threading.Thread.Sleep(60);
    mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
  }
  // Real Insert+Tab chord (NVDA's "report current focus"), sent with a held
  // Insert modifier so NVDA's input hook sees the gesture as a whole.
  public static void NvdaReportFocus() {
    keybd_event(0x2D, 0, 0, UIntPtr.Zero);
    System.Threading.Thread.Sleep(30);
    keybd_event(0x09, 0, 0, UIntPtr.Zero);
    System.Threading.Thread.Sleep(40);
    keybd_event(0x09, 0, 2, UIntPtr.Zero);
    System.Threading.Thread.Sleep(30);
    keybd_event(0x2D, 0, 2, UIntPtr.Zero);
  }
  public static void SendVk(byte vk) {
    keybd_event(vk, 0, 0, UIntPtr.Zero);
    System.Threading.Thread.Sleep(40);
    keybd_event(vk, 0, 2, UIntPtr.Zero);
  }
  public static bool ForceForeground(IntPtr h) {
    uint fgPid = 0;
    uint targetPid = 0;
    IntPtr fg = GetForegroundWindow();
    uint fgTid = fg != IntPtr.Zero ? GetWindowThreadProcessId(fg, out fgPid) : 0;
    uint targetTid = GetWindowThreadProcessId(h, out targetPid);
    bool attached = false;
    if (fgTid != 0 && targetTid != 0 && fgTid != targetTid) {
      attached = AttachThreadInput(fgTid, targetTid, true);
    }
    bool ok = SetForegroundWindow(h);
    SetFocus(h);
    if (attached) { AttachThreadInput(fgTid, targetTid, false); }
    return ok;
  }
  public static bool IsForeground(IntPtr h) {
    return GetForegroundWindow() == h;
  }
  public static string WindowText(IntPtr h) {
    int len = (int)SendMessageW(h, 0x000E, IntPtr.Zero, IntPtr.Zero);
    if (len <= 0) {
      var sb0 = new StringBuilder(1024);
      GetWindowText(h, sb0, sb0.Capacity);
      return sb0.ToString();
    }
    var sb = new StringBuilder(len + 2);
    SendMessageW(h, 0x000D, (IntPtr)(len + 1), sb);
    return sb.ToString();
  }
  public static string CollectChildText(IntPtr parent) {
    var sb = new StringBuilder();
    EnumChildWindows(parent, new EnumProc((h, l) => {
      var t = WindowText(h);
      if (t != null && t.Trim().Length > 0) { sb.AppendLine(t.Trim()); }
      return true;
    }), IntPtr.Zero);
    return sb.ToString();
  }
}
"@

# Isolated NVDA config: no welcome dialog, Speech Viewer on at startup.
$cfgDir = Join-Path $WorkDir 'nvda-config'
New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null
@"
[general]
showWelcomeDialogAtStartup = false
askToExit = false
saveConfigurationOnExit = false

[update]
autoCheck = false
startupNotification = false
allowUsageStats = false
askedAllowUsageStats = true

[speechViewer]
showSpeechViewerAtStartup = true
"@ | Set-Content -LiteralPath (Join-Path $cfgDir 'nvda.ini') -Encoding UTF8
$nvdaLog = Join-Path $WorkDir 'nvda.log'

# NVDA logs every utterance as: IO - speech.speech.speak ...: Speaking [...].
# The log is UTF-8; PowerShell 5.1 Get-Content defaults to the ANSI code page,
# so read it explicitly as UTF-8 to keep Chinese names intact.
function Read-NvdaLog([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return '' }
  # NVDA keeps the log file open for writing; open it with a read/write share
  # so we can read it while NVDA is still running, and decode as UTF-8.
  try {
    $fs = New-Object System.IO.FileStream($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
      $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
      return $sr.ReadToEnd()
    } finally { $fs.Dispose() }
  } catch { return '' }
}

# Reduce a verbose NVDA log to the lines that show speech and input gestures.
function Get-SpeechLines([string]$log) {
  if (-not $log) { return '' }
  $picked = @()
  foreach ($ln in ($log -split "`r?`n")) {
    if ($ln -match 'speech\.speech\.speak|Speaking \[' -or $ln -match 'executeGesture') {
      $picked += $ln
    }
  }
  return ($picked -join ' | ')
}

function Find-Window([int]$procId, [string]$titleLike, [string]$classLike) {
  $script:found = [IntPtr]::Zero
  $cb = [Nv+EnumProc] {
    param($h, $l)
    if (-not [Nv]::IsWindowVisible($h)) { return $true }
    $wpid = 0
    [void][Nv]::GetWindowThreadProcessId($h, [ref]$wpid)
    if ($procId -gt 0 -and $wpid -ne $procId) { return $true }
    $sb = New-Object System.Text.StringBuilder 512
    [void][Nv]::GetWindowText($h, $sb, 512)
    $cn = New-Object System.Text.StringBuilder 256
    [void][Nv]::GetClassName($h, $cn, 256)
    $okTitle = (-not $titleLike) -or ($sb.ToString() -like $titleLike)
    $okClass = (-not $classLike) -or ($cn.ToString() -like $classLike)
    if ($okTitle -and $okClass) { $script:found = $h; return $false }
    return $true
  }
  [void][Nv]::EnumWindows($cb, [IntPtr]::Zero)
  return $script:found
}

function Get-SpeechText([IntPtr]$speechHwnd) {
  $parts = New-Object System.Collections.Generic.List[string]
  $joined = [Nv]::CollectChildText($speechHwnd)
  if ($joined.Trim().Length -eq 0) {
    try {
      $sv = [System.Windows.Automation.AutomationElement]::FromHandle($speechHwnd)
      $all = $sv.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        [System.Windows.Automation.Condition]::TrueCondition)
      for ($i = 0; $i -lt $all.Count; $i++) {
        try { $nm = [string]$all[$i].GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::NameProperty); if ($nm) { $parts.Add($nm) } } catch {}
        try { $vp = $all[$i].GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern); $v = [string]$vp.Current.Value; if ($v) { $parts.Add($v) } } catch {}
      }
      $joined = ($parts | ForEach-Object { $_.Trim() }) -join "`n"
    } catch {}
  }
  return $joined
}

$app = $null
$nvda = $null
try {
  Get-Process nvda -ErrorAction SilentlyContinue | ForEach-Object { try { $_.Kill() } catch {} }
  Start-Sleep -Milliseconds 500

  $env:NAXUI_TEST_HOOKS = '1'
  $app = Start-Process -FilePath $Exe -WorkingDirectory $WorkDir -PassThru
  $hwnd = [IntPtr]::Zero
  $deadline = [DateTime]::UtcNow.AddSeconds(20)
  while ([DateTime]::UtcNow -lt $deadline -and $hwnd -eq [IntPtr]::Zero) {
    Start-Sleep -Milliseconds 250
    $hwnd = Find-Window $app.Id 'NaxUI*' 'NaxUIWin32'
  }
  if ($hwnd -eq [IntPtr]::Zero) { Blocker 'NaxUI window not found'; Fail 'NaxUI window not found'; Finish 1 }
  [void][Nv]::ShowWindow($hwnd, 5)
  [void][Nv]::SetForegroundWindow($hwnd)
  Start-Sleep -Milliseconds 400

  if (Test-Path $nvdaLog) { Remove-Item -LiteralPath $nvdaLog -Force }
  $nvdaArgs = @('--config-path', $cfgDir, '--log-file', $nvdaLog, '--log-level', '10', '--disable-addons')
  $nvda = Start-Process -FilePath $NvdaPath -ArgumentList $nvdaArgs -PassThru
  Start-Sleep -Seconds 2
  if ($nvda.HasExited) {
    Blocker ("NVDA exited immediately (exit=" + $nvda.ExitCode + "); see " + $nvdaLog)
    Fail 'NVDA failed to start'
    Finish 1
  }

  $sv = [IntPtr]::Zero
  $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
  while ([DateTime]::UtcNow -lt $deadline -and $sv -eq [IntPtr]::Zero) {
    Start-Sleep -Milliseconds 500
    $sv = Find-Window $nvda.Id '*Speech Viewer*' ''
    if ($sv -eq [IntPtr]::Zero) { $sv = Find-Window $nvda.Id '' 'wxWindow*' }
  }
  if ($sv -eq [IntPtr]::Zero) {
    Blocker 'NVDA Speech Viewer window not found; NVDA may be running without a usable desktop or the speech viewer failed to open'
    if (Test-Path $nvdaLog) { Write-Host '--- nvda.log tail'; Get-Content $nvdaLog | Select-Object -Last 40 }
    Fail 'NVDA Speech Viewer unavailable (cannot capture spoken output)'
    Finish 1
  }
  Write-Host ("nvda speech viewer hwnd=0x{0:X}" -f $sv.ToInt64())
  # Give NVDA a moment to finish its startup chatter before we look at speech.
  Start-Sleep -Seconds 4

  $root = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
  $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    [System.Windows.Automation.Condition]::TrueCondition)
  $edit = $null
  $checkbox = $null
  for ($i = 0; $i -lt $all.Count; $i++) {
    $ct = $null
    try { $ct = $all[$i].GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::ControlTypeProperty) } catch {}
    if ($ct -eq [System.Windows.Automation.ControlType]::Edit -and $null -eq $edit) { $edit = $all[$i] }
    if ($ct -eq [System.Windows.Automation.ControlType]::CheckBox -and $null -eq $checkbox) { $checkbox = $all[$i] }
  }
  $editName = ''
  $editValue = ''
  if ($null -ne $edit) {
    try { $editName = [string]$edit.GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::NameProperty) } catch {}
    try { $vp = $edit.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern); $editValue = [string]$vp.Current.Value } catch {}
  }
  $cbName = ''
  if ($null -ne $checkbox) {
    try { $cbName = [string]$checkbox.GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::NameProperty) } catch {}
  }
  Write-Host ("nvda edit name=<{0}> value=<{1}> checkbox name=<{2}>" -f $editName, $editValue, $cbName)

  function Click-ElementScreen($element) {
    $r = [System.Windows.Rect]$element.GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::BoundingRectangleProperty)
    if ($r.Width -le 0 -or $r.Height -le 0) { return $false }
    [Nv]::ClickScreen([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2))
    return $true
  }

  # Speak a control name/value: focus the textbox with a real mouse click, type
  # via SendInput so NVDA's keyboard hook sees the characters.
  $nameSpoken = ''
  if ($null -ne $edit) {
    $fg = [Nv]::ForceForeground($hwnd)
    Write-Host ("nvda force-foreground before textbox click: ok=$fg")
    Start-Sleep -Milliseconds 800
    if (Click-ElementScreen $edit) {
      Start-Sleep -Milliseconds 1500
      Write-Host ("nvda app foreground after textbox click: " + [Nv]::IsForeground($hwnd))
      # NVDA+Tab reports the current focus; this exercises NVDA's own speech path
      # against the focused textbox even if the initial focus event was missed.
      [Nv]::NvdaReportFocus()
      Start-Sleep -Milliseconds 1500
      $nameSpoken = Get-SpeechText $sv
    }
  }
  Start-Sleep -Milliseconds 600
  $nameLog = Read-NvdaLog $nvdaLog
  Write-Host ('nvda speech after textbox focus: <' + (Get-SpeechLines $nameLog) + '>')
  $nameEvidence = $nameLog + "`n" + $nameSpoken
  $editHit = $false
  if (Has-Text $nameEvidence $editName) { $editHit = $true }
  if (Has-Text $nameEvidence $editValue) { $editHit = $true }
  if ($editHit) {
    Pass "nvda spoke the textbox name/value (<$editName>)"
  } else {
    $focusWord = (@([char]0x5DF2,[char]0x805A,[char]0x7126) -join '')
    if (Has-Text $nameEvidence $focusWord) {
      Blocker 'NVDA did not announce the textbox name/value: its report-focus (NVDA+Tab) still described the top-level window as focused, so this NVDA build does not track the fragment FocusChanged event that a standard UIA client does receive. Unattended screen-reader name/value speech cannot be verified; use the manual runbook in docs/windows-bringup.md and the UIA event client as the automated fallback.'
    }
    Fail ('nvda did not speak a textbox name/value; speech=<' + (Get-SpeechLines $nameLog) + '>')
  }

  # Control activation: click the checkbox with a real mouse click. NVDA should
  # announce the checkbox name and its toggled state.
  $activationSpoken = ''
  if ($null -ne $checkbox) {
    $fg2 = [Nv]::ForceForeground($hwnd)
    Write-Host ("nvda force-foreground before checkbox click: ok=$fg2")
    Start-Sleep -Milliseconds 500
    if (Click-ElementScreen $checkbox) {
      Start-Sleep -Milliseconds 1800
      $activationSpoken = Get-SpeechText $sv
    }
  }
  Start-Sleep -Milliseconds 600
  $activationLog = Read-NvdaLog $nvdaLog
  Write-Host ('nvda speech after checkbox activation: <' + (Get-SpeechLines $activationLog) + '>')
  $activationEvidence = $activationLog + "`n" + $activationSpoken
  $cbHit = $false
  if (Has-Text $activationEvidence $cbName) { $cbHit = $true }
  # Build CJK state words from code points so this file can stay free of
  # non-ASCII string literals (PowerShell 5.1 -File decodes without BOM as the
  # system code page and would otherwise split the quotes).
  $cbWords = @(
    (@([char]0x590D,[char]0x9009,[char]0x6846) -join ''),
    (@([char]0x5DF2,[char]0x9009,[char]0x4E2D) -join ''),
    (@([char]0x672A,[char]0x9009,[char]0x4E2D) -join ''),
    (@([char]0x9009,[char]0x4E2D,[char]0x72B6,[char]0x6001) -join ''),
    'check box', 'checkbox', 'checked', 'pressed')
  foreach ($word in $cbWords) {
    if (Has-Text $activationEvidence $word) { $cbHit = $true }
  }
  if ($cbHit) {
    Pass "nvda reported a checkbox activation/state (<$cbName>)"
  } else {
    Fail ('nvda did not report a checkbox activation; speech=<' + (Get-SpeechLines $activationLog) + '>')
  }
} catch {
  Blocker ("screen-reader E2E exception: " + $_.Exception.Message)
  Fail ("screen-reader E2E exception: " + $_.Exception.Message)
  Write-Host ("STACK " + $_.ScriptStackTrace)
} finally {
  if ($nvda -and -not $nvda.HasExited) { try { $nvda.Kill() } catch {} }
  if ($app -and -not $app.HasExited) { try { $app.Kill() } catch {} }
}

if ($script:failures.Count -gt 0) { Finish 1 }
Finish 0
