<#
.SYNOPSIS
    Real UI Automation event client for the NaxUI native Win32 backend.

.DESCRIPTION
    Loads the in-box UI Automation client (UIAutomationClient/UIAutomationTypes)
    and registers real event handlers against a live NaxUIWin32 window:

      * InvokePattern.InvokedEvent,
      * TextPattern.TextChangedEvent and TextPattern.TextSelectionChangedEvent,
      * StructureChanged (children invalidated on a11y tree mutation),
      * AutomationPropertyChanged for Name, ValuePattern.Value,
        TogglePattern.ToggleState and RangeValuePattern.Value.

    It then drives the app over the real Session 1 GUI (WM_LBUTTONDOWN/UP and
    WM_CHAR into the textbox, TogglePattern.Toggle on the checkbox,
    RangeValuePattern.SetValue on the progressbar, InvokePattern.Invoke on the
    +1 button, a TextRange Select for a selection change, and a window resize)
    and pumps the UIA message queue between actions.

    It prints one "EVENT <kind> count=<n>" line per distinct event kind seen and
    fails when any required kind is missing. This is the automated fallback for
    the screen-reader E2E: it proves the provider raises real UIA events even
    when NVDA cannot be automated unattended.

    Exit codes:
      0  every required UIA event kind was observed
      1  a required event kind was missing, or an assertion failed
      3  a precondition was unavailable and -RequireEvents was not set

    Must run on a real interactive desktop (Windows Session 1); a CI service
    session has no visible desktop and cannot exercise this path.
#>
param(
    [string]$Hwnd = '',
    [int]$ProcessId = 0,
    [string]$Exe,
    [string]$ExeStderr,
    [switch]$RequireEvents,
    [switch]$TraceUia,
    [int]$TimeoutSeconds = 20,
    [string]$LogFile
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $Root
$hw = [IntPtr]::Zero
if ($Hwnd) { $hw = [IntPtr]([int64]$Hwnd) }
if ($LogFile) {
    Start-Transcript -Path $LogFile -Force | Out-Null
}
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch {}

$script:failures = @()
function Pass([string]$m) { Write-Host "PASS $m" }
function Fail([string]$m) { Write-Host "FAIL $m"; $script:failures += $m }

function Finish([int]$code) {
    if ($code -eq 0 -and $script:failures.Count -gt 0) { $code = 1 }
    if ($LogFile) { try { Stop-Transcript | Out-Null } catch {} }
    if ($code -eq 0) {
        Write-Host 'SUMMARY PASS'
    } elseif ($script:failures.Count -gt 0) {
        Write-Host ("SUMMARY FAIL (" + ($script:failures -join '; ') + ")")
    }
    exit $code
}

function PreconditionMissing([string]$m) {
    if ($RequireEvents) {
        Fail $m
        Finish 1
    } else {
        Write-Host "SKIP $m"
        Finish 3
    }
}

try {
    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
    Add-Type -AssemblyName System.Windows.Forms
} catch {
    PreconditionMissing ("UIAutomationClient unavailable: " + $_.Exception.Message)
}

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class UiaWin {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
  [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
}
"@

Add-Type -ReferencedAssemblies 'UIAutomationClient','UIAutomationTypes','WindowsBase','System.Windows.Forms','System' @"
using System;
using System.Collections.Generic;
using System.Threading;
using System.Windows.Automation;
using System.Windows.Forms;

public static class UiaEvents {
    static readonly object Gate = new object();
    static readonly List<string> Seen = new List<string>();
    static AutomationEventHandler _auto;
    static AutomationPropertyChangedEventHandler _prop;
    static StructureChangedEventHandler _struct;

    public static void Start(AutomationElement root) {
        lock (Gate) { Seen.Clear(); }
        _auto = OnAutomation;
        _prop = OnProperty;
        _struct = OnStructure;
        Automation.AddStructureChangedEventHandler(root, TreeScope.Subtree, _struct);
        Automation.AddAutomationPropertyChangedEventHandler(root, TreeScope.Subtree, _prop,
            AutomationElement.NameProperty,
            ValuePattern.ValueProperty,
            TogglePattern.ToggleStateProperty,
            RangeValuePattern.ValueProperty);
        Automation.AddAutomationEventHandler(InvokePatternIdentifiers.InvokedEvent,
            root, TreeScope.Subtree, _auto);
        Automation.AddAutomationEventHandler(TextPatternIdentifiers.TextChangedEvent,
            root, TreeScope.Subtree, _auto);
        Automation.AddAutomationEventHandler(TextPatternIdentifiers.TextSelectionChangedEvent,
            root, TreeScope.Subtree, _auto);
    }

    public static void Stop() {
        try { Automation.RemoveAllEventHandlers(); } catch {}
    }

    static void Record(string kind) {
        lock (Gate) { Seen.Add(kind); }
    }

    static void OnAutomation(object sender, AutomationEventArgs e) {
        Record(e.EventId.ProgrammaticName);
    }

    static void OnProperty(object sender, AutomationPropertyChangedEventArgs e) {
        Record(e.Property.ProgrammaticName);
    }

    static void OnStructure(object sender, StructureChangedEventArgs e) {
        Record("StructureChanged:" + e.StructureChangeType);
    }

    // UIA delivers events through the registering thread's message queue.
    public static void Pump(int milliseconds) {
        int deadline = Environment.TickCount + milliseconds;
        while (Environment.TickCount < deadline) {
            Application.DoEvents();
            Thread.Sleep(15);
        }
    }

    public static string[] Snapshot() {
        lock (Gate) { return Seen.ToArray(); }
    }
}
"@

function Find-AppWindow([int]$procId) {
    $script:found = [IntPtr]::Zero
    $cb = [UiaWin+EnumProc] {
        param($h, $l)
        if (-not [UiaWin]::IsWindowVisible($h)) { return $true }
        $wpid = 0
        [void][UiaWin]::GetWindowThreadProcessId($h, [ref]$wpid)
        if ($procId -gt 0 -and $wpid -ne $procId) { return $true }
        $cn = New-Object System.Text.StringBuilder 256
        [void][UiaWin]::GetClassName($h, $cn, 256)
        if ($cn.ToString() -eq 'NaxUIWin32') { $script:found = $h; return $false }
        return $true
    }
    [void][UiaWin]::EnumWindows($cb, [IntPtr]::Zero)
    return $script:found
}

function WindowTitle([IntPtr]$hwnd) {
    $sb = New-Object System.Text.StringBuilder 512
    [void][UiaWin]::GetWindowText($hwnd, $sb, 512)
    return $sb.ToString()
}

$launched = $null
if ($hw -eq [IntPtr]::Zero) {
    if ($Exe) {
        if (-not (Test-Path -LiteralPath $Exe)) { PreconditionMissing "missing exe: $Exe" }
        $Exe = (Resolve-Path -LiteralPath $Exe).Path
        $work = Split-Path -Parent $Exe
        $env:NAXUI_TEST_HOOKS = '1'
        if ($TraceUia) { $env:NAXUI_TRACE_UIA = '1' }
        if ($ExeStderr) {
            $launched = Start-Process -FilePath $Exe -WorkingDirectory $work -RedirectStandardError $ExeStderr -PassThru
        } else {
            $launched = Start-Process -FilePath $Exe -WorkingDirectory $work -PassThru
        }
        $ProcessId = $launched.Id
    }
    if ($ProcessId -le 0) { PreconditionMissing 'no -Hwnd, -ProcessId, or -Exe supplied' }
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline -and $hw -eq [IntPtr]::Zero) {
        Start-Sleep -Milliseconds 200
        if ($launched -and $launched.HasExited) { break }
        $hw = Find-AppWindow $ProcessId
    }
    if ($hw -eq [IntPtr]::Zero) {
        if ($launched -and -not $launched.HasExited) { try { $launched.Kill() } catch {} }
        PreconditionMissing "NaxUIWin32 window not found for process $ProcessId"
    }
}

Write-Host ("uia-events hwnd=0x{0:X} title=<{1}>" -f $hw.ToInt64(), (WindowTitle $hw))

$root = $null
try { $root = [System.Windows.Automation.AutomationElement]::FromHandle($hw) } catch { $root = $null }
if ($null -eq $root) {
    if ($launched -and -not $launched.HasExited) { try { $launched.Kill() } catch {} }
    PreconditionMissing 'AutomationElement.FromHandle returned null'
}

function ElType($element) {
    try { return $element.GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::ControlTypeProperty) } catch { return $null }
}
function ElName($element) {
    try { return [string]$element.GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::NameProperty) } catch { return '' }
}
function ElRect($element) {
    try { return [System.Windows.Rect]$element.GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::BoundingRectangleProperty) } catch { return [System.Windows.Rect]::Empty }
}
function Find-First([System.Windows.Automation.ControlType]$type, [string]$nameLike) {
    $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
    for ($i = 0; $i -lt $all.Count; $i++) {
        $e = $all[$i]
        if ((ElType $e) -ne $type) { continue }
        if ($nameLike -and (ElName $e) -ne $nameLike) { continue }
        return $e
    }
    return $null
}
function Click-Element($element) {
    $r = ElRect $element
    if ($r.Width -le 0 -or $r.Height -le 0) { return $false }
    $pt = New-Object UiaWin+POINT
    $pt.X = [int]($r.X + $r.Width / 2)
    $pt.Y = [int]($r.Y + $r.Height / 2)
    [void][UiaWin]::ScreenToClient($hw, [ref]$pt)
    $lp = [IntPtr]([int]((($pt.Y -shl 16) -bor ($pt.X -band 0xFFFF))))
    [void][UiaWin]::SendMessageW($hw, 0x0201, [IntPtr]1, $lp)
    [void][UiaWin]::SendMessageW($hw, 0x0202, [IntPtr]0, $lp)
    return $true
}

[UiaEvents]::Start($root)
try {
    [void][UiaWin]::ShowWindow($hw, 5)
    [void][UiaWin]::SetForegroundWindow($hw)
    [UiaEvents]::Pump(400)

    # 1. Text/IME: type characters into the first Edit so ValuePattern.Value and
    #    the text change both fire a real PropertyChanged/TextChanged event.
    $edit = Find-First ([System.Windows.Automation.ControlType]::Edit) ''
    if ($null -eq $edit) {
        Fail 'uia-events textbox Edit missing'
    } else {
        if (Click-Element $edit) {
            [UiaEvents]::Pump(250)
            foreach ($ch in 'Nax'.ToCharArray()) {
                [void][UiaWin]::SendMessageW($hw, 0x0102, [IntPtr][int]$ch, [IntPtr]1)
            }
            [UiaEvents]::Pump(1200)
            Pass 'uia-events drove WM_CHAR text input into the textbox'
        }
    }

    # 2. RangeValue: SetValue drives a RangeValuePattern.Value property change
    #    (and the app re-publishes the a11y tree).
    $progress = Find-First ([System.Windows.Automation.ControlType]::ProgressBar) ''
    if ($null -eq $progress) {
        Fail 'uia-events ProgressBar missing'
    } else {
        try {
            $rv = $progress.GetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern)
            $rv.SetValue(63)
            [UiaEvents]::Pump(1200)
            Pass 'uia-events drove RangeValuePattern.SetValue(63)'
        } catch {
            Fail ("uia-events RangeValuePattern failed: " + $_.Exception.Message)
        }
    }

    # 3. Invoke: InvokePattern.Invoke on the +1 button raises InvokedEvent.
    $plus = Find-First ([System.Windows.Automation.ControlType]::Button) '+1'
    if ($null -eq $plus) {
        Fail 'uia-events +1 button missing'
    } else {
        try {
            $ip = $plus.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
            $ip.Invoke()
            [UiaEvents]::Pump(1200)
            Pass 'uia-events drove InvokePattern.Invoke on +1'
        } catch {
            Fail ("uia-events InvokePattern failed: " + $_.Exception.Message)
        }
    }

    # 4. Toggle + StructureChanged: toggling the checkbox flips done, which both
    #    raises ToggleState and appends a text node, invalidating the child tree.
    $checkbox = Find-First ([System.Windows.Automation.ControlType]::CheckBox) ''
    if ($null -eq $checkbox) {
        Fail 'uia-events checkbox missing'
    } else {
        try {
            $tg = $checkbox.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern)
            if ($tg.Current.ToggleState -eq [System.Windows.Automation.ToggleState]::Off) {
                $tg.Toggle()
            } else {
                $tg.Toggle()
                [UiaEvents]::Pump(600)
                $tg.Toggle()
            }
            [UiaEvents]::Pump(2500)
            Pass 'uia-events drove TogglePattern.Toggle on the checkbox'
        } catch {
            Fail ("uia-events TogglePattern failed: " + $_.Exception.Message)
        }
    }

    # 5. Text selection: select a small range and expect TextSelectionChanged.
    if ($null -ne $edit) {
        try {
            $tp = $edit.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern)
            $selRange = $tp.DocumentRange
            $selRange.MoveEndpointByUnit([System.Windows.Automation.Text.TextPatternRangeEndpoint]::Start,
                [System.Windows.Automation.Text.TextUnit]::Character, 0) | Out-Null
            $selRange.MoveEndpointByUnit([System.Windows.Automation.Text.TextPatternRangeEndpoint]::End,
                [System.Windows.Automation.Text.TextUnit]::Character, 2) | Out-Null
            $selRange.Select()
            [UiaEvents]::Pump(1500)
            Pass 'uia-events drove TextPattern document range Select()'
        } catch {
            Fail ("uia-events TextPattern selection failed: " + $_.Exception.Message)
        }
    }

    # 6. Resize: exercise the real window resize path and keep pumping so any
    #    events queued around the repaint are drained too (no event is required).
    $cr = New-Object UiaWin+RECT
    if ([UiaWin]::GetClientRect($hw, [ref]$cr)) {
        $w = $cr.Right - $cr.Left
        $h = $cr.Bottom - $cr.Top
        if ($w -gt 0 -and $h -gt 0) {
            [void][UiaWin]::SetWindowPos($hw, [IntPtr]::Zero, 0, 0, $w + 40, $h + 30, 0x0002 -bor 0x0004)
            [UiaEvents]::Pump(800)
            [void][UiaWin]::SetWindowPos($hw, [IntPtr]::Zero, 0, 0, $w, $h, 0x0002 -bor 0x0004)
            [UiaEvents]::Pump(500)
            Pass ('uia-events resized window {0}x{1} -> {2}x{3} and restored' -f $w, $h, ($w + 40), ($h + 30))
        }
    }
} finally {
    [UiaEvents]::Stop()
}

$seen = [UiaEvents]::Snapshot()
$counts = @{}
foreach ($k in $seen) {
    if ($counts.ContainsKey($k)) { $counts[$k] = [int]$counts[$k] + 1 } else { $counts[$k] = 1 }
}
Write-Host "uia-events total=$($seen.Count)"
foreach ($k in ($counts.Keys | Sort-Object)) {
    Write-Host ("EVENT {0} count={1}" -f $k, $counts[$k])
}

function Count-Of([string[]]$patterns) {
    $n = 0
    foreach ($k in $counts.Keys) {
        foreach ($p in $patterns) {
            if ($k -like $p) { $n += [int]$counts[$k]; break }
        }
    }
    return $n
}

$textCount = Count-Of @('*TextPatternIdentifiers.TextChangedEvent*', '*ValuePatternIdentifiers.ValueProperty*')
$toggleCount = Count-Of @('*TogglePatternIdentifiers.ToggleStateProperty*')
$rangeCount = Count-Of @('*RangeValuePatternIdentifiers.ValueProperty*')
$invokeCount = Count-Of @('*InvokePatternIdentifiers.InvokedEvent*')
$structureCount = Count-Of @('StructureChanged:*')
$selectionCount = Count-Of @('*TextPatternIdentifiers.TextSelectionChangedEvent*')

if ($textCount -gt 0) { Pass "uia-events TextChanged/ValueProperty count=$textCount" } else { Fail 'uia-events no TextChanged/ValueProperty event' }
if ($rangeCount -gt 0) { Pass "uia-events RangeValue.ValueProperty count=$rangeCount" } else { Fail 'uia-events no RangeValue.ValueProperty event' }
if ($invokeCount -gt 0) { Pass "uia-events Invoke.Invoked count=$invokeCount" } else { Fail 'uia-events no Invoke.Invoked event' }
if ($toggleCount -gt 0) { Pass "uia-events ToggleStateProperty count=$toggleCount" } else { Fail 'uia-events no ToggleStateProperty event' }
if ($structureCount -gt 0) { Pass "uia-events StructureChanged count=$structureCount" } else { Fail 'uia-events no StructureChanged event' }
if ($selectionCount -gt 0) { Pass "uia-events TextSelectionChanged count=$selectionCount" } else { Fail 'uia-events no TextSelectionChanged event' }

if ($launched -and -not $launched.HasExited) { try { $launched.Kill() } catch {} }
Finish $(if ($script:failures.Count -gt 0) { 1 } else { 0 })
