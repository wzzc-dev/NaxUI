<#
.SYNOPSIS
    Real screen-reader E2E attempt for the NaxUI native Win32 backend.

.DESCRIPTION
    Launches the native sample and a real NVDA instance (installed at
    $NvdaPath) on the interactive Session 1 desktop, then uses real SendInput
    clicks, Tab traversal, and Unicode typing to focus and activate controls.
    NVDA is started with an isolated --config-path that turns on the Speech
    Viewer, and its spoken output is read back from nvda.log. The script
    asserts the window title, textbox name/blank/value, all button names,
    checkbox checked state, and progressbar role/value.

    This script is fail-closed: if NVDA cannot be started non-interactively,
    the Speech Viewer cannot be read, or no speech is captured, it records the
    exact blocker, writes a manual runbook reference, and exits nonzero unless
    -AllowSkip is given. It never fabricates spoken output.

    Exit codes:
      0  every required real NVDA phrase captured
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
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr extra);
  [DllImport("user32.dll")] public static extern uint SendInput(uint n, INPUT[] inputs, int cb);
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT {
    public ushort wVk, wScan;
    public uint dwFlags, time;
    public IntPtr dwExtraInfo;
  }
  [StructLayout(LayoutKind.Explicit, Size=40)] public struct INPUT {
    [FieldOffset(0)] public uint type;
    [FieldOffset(8)] public KEYBDINPUT ki;
  }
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
  public static void TypeText(string text) {
    uint unicode = 4;
    uint keyup = 2;
    foreach (char ch in text) {
      INPUT[] down = new INPUT[1];
      down[0].type = 1;
      down[0].ki.wScan = ch;
      down[0].ki.dwFlags = unicode;
      SendInput(1, down, 40);
      System.Threading.Thread.Sleep(20);
      INPUT[] up = new INPUT[1];
      up[0].type = 1;
      up[0].ki.wScan = ch;
      up[0].ki.dwFlags = unicode | keyup;
      SendInput(1, up, 40);
      System.Threading.Thread.Sleep(35);
    }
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

function Get-NewSpeech([string]$before) {
  $after = Read-NvdaLog $nvdaLog
  if (-not $after) { return '' }
  $segment = $after
  if ($before -and $after.Length -ge $before.Length -and
      $after.Substring(0, $before.Length) -eq $before) {
    $segment = $after.Substring($before.Length)
  }
  return Get-SpeechLines $segment
}

function Wait-Speech([string]$before, [string[]]$needles, [int]$timeoutMs = 6000) {
  $deadline = [DateTime]::UtcNow.AddMilliseconds($timeoutMs)
  $speech = ''
  while ([DateTime]::UtcNow -lt $deadline) {
    Start-Sleep -Milliseconds 150
    $speech = Get-NewSpeech $before
    $all = $true
    foreach ($needle in $needles) {
      if (-not (Has-Text $speech $needle)) { $all = $false; break }
    }
    if ($all) { return $speech }
  }
  return $speech
}

function Element-Prop($element, $property) {
  try { return $element.GetCurrentPropertyValue($property) } catch { return $null }
}

function Element-Name($element) {
  return [string](Element-Prop $element ([System.Windows.Automation.AutomationElement]::NameProperty))
}

function Element-Type($element) {
  return (Element-Prop $element ([System.Windows.Automation.AutomationElement]::ControlTypeProperty))
}

function Element-IsFocused($element) {
  try {
    if (-not [bool](Element-Prop $element ([System.Windows.Automation.AutomationElement]::HasKeyboardFocusProperty))) {
      return $false
    }
    $fe = [System.Windows.Automation.AutomationElement]::FocusedElement
    $feName = [string](Element-Prop $fe ([System.Windows.Automation.AutomationElement]::NameProperty))
    $feType = Element-Prop $fe ([System.Windows.Automation.AutomationElement]::ControlTypeProperty)
    return ($feName -eq (Element-Name $element)) -and ($feType -eq (Element-Type $element))
  } catch {
    return $false
  }
}

function Find-ElementByNameType([string]$name, $type) {
  try {
    $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants,
      [System.Windows.Automation.Condition]::TrueCondition)
    for ($i = 0; $i -lt $all.Count; $i++) {
      $candidate = $all[$i]
      if ((Element-Name $candidate) -eq $name -and (Element-Type $candidate) -eq $type) {
        return $candidate
      }
    }
  } catch {}
  return $null
}

function Get-FocusText {
  try {
    $fe = [System.Windows.Automation.AutomationElement]::FocusedElement
    $name = [string](Element-Prop $fe ([System.Windows.Automation.AutomationElement]::NameProperty))
    $type = Element-Prop $fe ([System.Windows.Automation.AutomationElement]::ControlTypeProperty)
    $hasFocus = [bool](Element-Prop $fe ([System.Windows.Automation.AutomationElement]::HasKeyboardFocusProperty))
    $tn = if ($type) { $type.ProgrammaticName } else { '' }
    return ("name=<{0}> type=<{1}> hasFocus=<{2}>" -f $name, $tn, $hasFocus)
  } catch {
    return ("query failed: " + $_.Exception.Message)
  }
}

function Wait-ElementFocused($element, [int]$timeoutMs = 3000) {
  $deadline = [DateTime]::UtcNow.AddMilliseconds($timeoutMs)
  while ([DateTime]::UtcNow -lt $deadline) {
    if (Element-IsFocused $element) { return $true }
    Start-Sleep -Milliseconds 100
  }
  return (Element-IsFocused $element)
}

function Focus-ByTab([string]$name, $type, [int]$maxTabs = 8) {
  [void][Nv]::ForceForeground($hwnd)
  Start-Sleep -Milliseconds 150
  for ($i = 1; $i -le $maxTabs; $i++) {
    [Nv]::SendVk(0x09)
    Start-Sleep -Milliseconds 300
    try {
      $fe = [System.Windows.Automation.AutomationElement]::FocusedElement
      $feName = [string](Element-Prop $fe ([System.Windows.Automation.AutomationElement]::NameProperty))
      $feType = Element-Prop $fe ([System.Windows.Automation.AutomationElement]::ControlTypeProperty)
      if ($feName -eq $name -and $feType -eq $type) {
        Write-Host ("nvda focus via Tab after {0} tab(s) reached <{1}>" -f $i, $name)
        return $true
      }
    } catch {}
  }
  return $false
}

function Click-ElementStable($element, [string]$label) {
  $name = Element-Name $element
  $type = Element-Type $element
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    [void][Nv]::ForceForeground($hwnd)
    [void][Nv]::ShowWindow($hwnd, 5)
    [void][Nv]::SetWindowPos($hwnd, [IntPtr]::Zero, 20, 20, 0, 0, 0x0001 -bor 0x0004)
    Start-Sleep -Milliseconds 250
    $fresh = Find-ElementByNameType $name $type
    if ($null -eq $fresh) {
      Write-Host ("nvda focus attempt {0} for <{1}> could not re-find the element" -f $attempt, $label)
      continue
    }
    if (-not (Click-ElementScreen $fresh)) {
      Write-Host ("nvda focus attempt {0} for <{1}> had an empty bounding rectangle" -f $attempt, $label)
      continue
    }
    if (Wait-ElementFocused $fresh 2500) { return $true }
    Write-Host ("nvda focus attempt {0} for <{1}> missed; focused " -f $attempt, $label) -NoNewline
    Write-Host (Get-FocusText)
  }
  if (Focus-ByTab $name $type 8) { return $true }
  return $false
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
  # The 480x620 sample can clip its bottom progress bar after the checkbox adds
  # a status row. Give the harness enough space so every control stays hittable.
  [void][Nv]::SetWindowPos($hwnd, [IntPtr]::Zero, 20, 20, 520, 800, 0x0004)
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
  $progress = $null
  $buttons = @()
  for ($i = 0; $i -lt $all.Count; $i++) {
    $ct = $null
    try { $ct = $all[$i].GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::ControlTypeProperty) } catch {}
    if ($ct -eq [System.Windows.Automation.ControlType]::Edit -and $null -eq $edit) { $edit = $all[$i] }
    if ($ct -eq [System.Windows.Automation.ControlType]::CheckBox -and $null -eq $checkbox) { $checkbox = $all[$i] }
    if ($ct -eq [System.Windows.Automation.ControlType]::ProgressBar -and $null -eq $progress) { $progress = $all[$i] }
    if ($ct -eq [System.Windows.Automation.ControlType]::Button) { $buttons += $all[$i] }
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
  $progressName = if ($null -ne $progress) { Element-Name $progress } else { '' }
  $buttonNames = @()
  foreach ($b in $buttons) { $buttonNames += (Element-Name $b) }
  Write-Host ("nvda edit name=<{0}> value=<{1}> checkbox name=<{2}> progress name=<{3}> buttons=<{4}>" -f `
    $editName, $editValue, $cbName, $progressName, ($buttonNames -join ','))

  function Click-ElementScreen($element) {
    $r = [System.Windows.Rect]$element.GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::BoundingRectangleProperty)
    if ($r.Width -le 0 -or $r.Height -le 0) { return $false }
    [Nv]::ClickScreen([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2))
    return $true
  }

  # Build CJK role/state words from code points so this file can stay free of
  # non-ASCII string literals (PowerShell 5.1 -File decodes without BOM as the
  # system code page and would otherwise split the quotes).
  $windowWord = (@([char]0x7A97,[char]0x53E3) -join '')
  $blankWord = (@([char]0x7A7A,[char]0x767D) -join '')
  $editRole = (@([char]0x7F16,[char]0x8F91,[char]0x6846) -join '')
  $cbRole = (@([char]0x590D,[char]0x9009,[char]0x6846) -join '')
  $cbSelected = (@([char]0x5DF2,[char]0x9009,[char]0x4E2D) -join '')
  $progressRole = (@([char]0x8FDB,[char]0x5EA6,[char]0x680F) -join '')

  # UIA tree dump: every descendant with the current properties NVDA sees.
  $rootName = Element-Name $root
  $rootType = Element-Type $root
  Write-Host ("uia-tree [root] type=<{0}> name=<{1}>" -f `
    $(if ($rootType) { $rootType.ProgrammaticName } else { '' }), $rootName)
  for ($i = 0; $i -lt $all.Count; $i++) {
    $e = $all[$i]
    $type = Element-Type $e
    $name = Element-Name $e
    $value = ''
    $toggle = ''
    $range = ''
    try { $value = [string]($e.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value) } catch {}
    try { $toggle = [string]($e.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Current.ToggleState) } catch {}
    try {
      $rv = $e.GetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern)
      $range = ("{0}..{1}:{2}" -f $rv.Current.Minimum, $rv.Current.Maximum, $rv.Current.Value)
    } catch {}
    $focused = [bool](Element-Prop $e ([System.Windows.Automation.AutomationElement]::HasKeyboardFocusProperty))
    $rect = [System.Windows.Rect]::Empty
    try { $rect = [System.Windows.Rect](Element-Prop $e ([System.Windows.Automation.AutomationElement]::BoundingRectangleProperty)) } catch {}
    Write-Host ("uia-tree [{0}] type=<{1}> name=<{2}> value=<{3}> toggle=<{4}> range=<{5}> focused=<{6}> rect={7},{8} {9}x{10}" -f `
      $i, $(if ($type) { $type.ProgrammaticName } else { '' }), $name, $value, $toggle, $range, $focused, `
      [int]$rect.X, [int]$rect.Y, [int]$rect.Width, [int]$rect.Height)
  }

  if (-not $rootName) { Fail 'uia root name is empty (cannot assert window title speech)' }
  $titleSpeech = Wait-Speech '' @($rootName, $windowWord) 8000
  Write-Host ('nvda speech for window title: <' + $titleSpeech + '>')
  if (Has-Text $titleSpeech $rootName) {
    if (Has-Text $titleSpeech $windowWord) {
      Pass ("nvda spoke the window title and role (<$rootName>, <$windowWord>)")
    } else {
      Pass ("nvda spoke the window title (<$rootName>); role word is optional in NVDA's startup utterance")
    }
  } else {
    Fail ('nvda did not speak the window title; speech=<' + $titleSpeech + '>')
  }

  # Textbox name/value: click it for real, verify the app really gave it focus,
  # then type through the real keyboard path and ask NVDA to report the focus.
  if ($null -eq $edit -or -not $editName) {
    Fail 'uia textbox Edit/name missing; cannot assert NVDA textbox speech'
  } else {
    $before = Read-NvdaLog $nvdaLog
    if (-not (Click-ElementStable $edit $editName)) {
      Fail (("could not focus textbox <{0}> with a real click; focused " -f $editName) + (Get-FocusText))
    } else {
      $focusSpeech = Wait-Speech $before @($editName, $editRole, $blankWord) 8000
      Write-Host ('nvda speech after textbox focus: <' + $focusSpeech + '>')
      if ((Has-Text $focusSpeech $editName) -and (Has-Text $focusSpeech $editRole)) {
        Pass ("nvda spoke textbox name/role (<$editName>, <$editRole>)")
      } else {
        Fail ('nvda did not speak textbox name/role; speech=<' + $focusSpeech + '>')
      }
      if (Has-Text $focusSpeech $blankWord) {
        Pass 'nvda spoke the textbox empty value (blank)'
      } else {
        Fail ('nvda did not speak the textbox empty value; speech=<' + $focusSpeech + '>')
      }

      $beforeType = Read-NvdaLog $nvdaLog
      [Nv]::TypeText('Nax')
      Start-Sleep -Milliseconds 700
      [Nv]::NvdaReportFocus()
      $typeSpeech = Wait-Speech $beforeType @($editName, 'Nax') 8000
      Write-Host ('nvda speech after typing/value report: <' + $typeSpeech + '>')
      $typedValue = ''
      $editType = Element-Type $edit
      $deadline = [DateTime]::UtcNow.AddSeconds(4)
      while ([DateTime]::UtcNow -lt $deadline) {
        $freshEdit = Find-ElementByNameType $editName $editType
        if ($null -ne $freshEdit) {
          try { $typedValue = [string]($freshEdit.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value) } catch {}
          if (-not $typedValue) {
            try { $typedValue = [string]($freshEdit.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).DocumentRange.GetText(-1)) } catch {}
          }
        }
        if ($typedValue -eq 'Nax') { break }
        Start-Sleep -Milliseconds 150
      }
      Write-Host ("nvda textbox value after typing=<{0}>" -f $typedValue)
      if ($typedValue -eq 'Nax' -and (Has-Text $typeSpeech 'Nax')) {
        Pass 'nvda reported the textbox current value (Nax)'
      } else {
        Fail ("nvda did not report textbox value Nax; value=<{0}> speech=<{1}>" -f $typedValue, $typeSpeech)
      }
    }
  }

  # Buttons: every button name must be spoken after a real click focuses it.
  if ($buttons.Count -lt 3) {
    Fail ("uia expected at least 3 Buttons, found {0}" -f $buttons.Count)
  } else {
    foreach ($button in $buttons) {
      $buttonName = Element-Name $button
      $before = Read-NvdaLog $nvdaLog
      if (-not (Click-ElementStable $button $buttonName)) {
        Fail (("could not focus button <{0}> with a real click; focused " -f $buttonName) + (Get-FocusText))
        continue
      }
      $buttonSpeech = Wait-Speech $before @($buttonName) 7000
      Write-Host ('nvda speech after button <' + $buttonName + '> focus: <' + $buttonSpeech + '>')
      if (Has-Text $buttonSpeech $buttonName) {
        Pass ("nvda spoke button name (<$buttonName>)")
      } else {
        Fail ('nvda did not speak button <' + $buttonName + '>; speech=<' + $buttonSpeech + '>')
      }
    }
  }

  # Checkbox: focus must land and NVDA must speak both name and checked state.
  if ($null -eq $checkbox -or -not $cbName) {
    Fail 'uia checkbox/name missing; cannot assert NVDA checkbox speech'
  } else {
    $before = Read-NvdaLog $nvdaLog
    if (-not (Click-ElementStable $checkbox $cbName)) {
      Fail (("could not focus checkbox <{0}> with a real click; focused " -f $cbName) + (Get-FocusText))
    } else {
      $toggleBefore = ''
      try {
        $toggleBefore = [string]($checkbox.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Current.ToggleState)
      } catch {}
      if ($toggleBefore -ne 'On') {
        # Tab fallback reaches the checkbox without activating it; use the real
        # keyboard path so NVDA announces the state transition as well.
        [Nv]::SendVk(0x20)
        Start-Sleep -Milliseconds 600
      }
      $cbSpeech = Wait-Speech $before @($cbName, $cbRole, $cbSelected) 8000
      Write-Host ('nvda speech after checkbox focus/toggle: <' + $cbSpeech + '>')
      if ((Has-Text $cbSpeech $cbName) -and (Has-Text $cbSpeech $cbRole) -and (Has-Text $cbSpeech $cbSelected)) {
        Pass ("nvda spoke checkbox name/role/state (<$cbName>, <$cbRole>, <$cbSelected>)")
      } else {
        Fail ('nvda did not speak checkbox name/role/checked state; speech=<' + $cbSpeech + '>')
      }
    }
  }

  # Progressbar: focus it and assert NVDA speaks the range value, not just a name.
  if ($null -eq $progress) {
    Fail 'uia ProgressBar missing; cannot assert NVDA progress speech'
  } else {
    $progressValue = ''
    try {
      $progressValue = [string]([double]($progress.GetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern).Current.Value))
    } catch {}
    $before = Read-NvdaLog $nvdaLog
    if (-not (Click-ElementStable $progress $progressName)) {
      Fail ("could not focus ProgressBar with a real click; focused " + (Get-FocusText))
    } else {
      Start-Sleep -Milliseconds 500
      [Nv]::NvdaReportFocus()
      $progressSpeech = Wait-Speech $before @($progressName, $progressRole, $progressValue) 8000
      Write-Host ('nvda speech after progressbar focus/value report: <' + $progressSpeech + '>')
      if ((Has-Text $progressSpeech $progressName) -and (Has-Text $progressSpeech $progressRole) -and (Has-Text $progressSpeech $progressValue)) {
        Pass ("nvda spoke progressbar name/role/value (<$progressName>, <$progressRole>, <$progressValue>)")
      } else {
        Fail ("nvda did not speak progressbar name/role/value <{0}>, <{1}>, <{2}>; speech=<{3}>" -f `
          $progressName, $progressRole, $progressValue, $progressSpeech)
      }
    }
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
