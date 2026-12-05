<#
.SYNOPSIS
    Real UI Automation client probe for the NaxUI native Win32 backend.

.DESCRIPTION
    Loads the in-box UI Automation client (UIAutomationClient/UIAutomationTypes,
    no third-party dependency), finds a live NaxUIWin32 window, walks the UIA
    tree exposed by the custom provider in native/win32.c, and verifies:

      * the root reports FrameworkId NaxUI (i.e. our provider, not the default
        HWND provider),
      * at least 8 direct children, each with a ControlType and Name,
      * a textbox Edit and a ProgressBar element with non-empty bounds,
      * the textbox ValuePattern reads back the IME-committed value,
      * the textbox TextPattern exposes a document range whose GetText matches
        the ValuePattern and supports document/character movement,
      * the checkbox TogglePattern reports Off and flips to On,
      * the ProgressBar RangeValuePattern reports 0..100 and drives SetValue,
      * the +1 button's InvokePattern advances the counter by exactly one.

    Exit codes:
      0  all UIA assertions passed
      1  a real UIA assertion failed (also used for missing preconditions when
         -RequireUIA is set: the probe must never silently skip there)
      3  a precondition was unavailable (no UIA client assembly / no window /
         no provider root) and -RequireUIA was not set; caller may skip

    This must run on a real interactive desktop (Windows Session 1). A CI
    service session has no visible desktop and cannot exercise this path.
#>
param(
    [string]$Hwnd = '',
    [int]$ProcessId = 0,
    [string]$Exe,
    [string]$ExeStderr,
    [switch]$RequireUIA,
    [switch]$DriveInput,
    [switch]$ExpectCommitted,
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

# A missing precondition is a skip by default, but -RequireUIA must turn it
# into a hard failure so a green run can never hide a missing UIA tree.
function PreconditionMissing([string]$m) {
    if ($RequireUIA) {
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
} catch {
    PreconditionMissing ("UIAutomationClient unavailable: " + $_.Exception.Message)
}
Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue

$helloText = ([string][char]0x4F60) + ([string][char]0x597D)  # U+4F60 U+597D
$expectedInput = 'NaxUI' + $helloText

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class UiaWin {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  [StructLayout(LayoutKind.Sequential)] public struct COPYDATASTRUCT { public IntPtr dwData; public int cbData; public IntPtr lpData; }
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr w, ref COPYDATASTRUCT l);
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
        if ($DriveInput) { $env:NAXUI_TEST_HOOKS = '1' }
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

$title = WindowTitle $hw
Write-Host ("uia hwnd=0x{0:X} title=<{1}>" -f $hw.ToInt64(), $title)

$ae = $null
try {
    $ae = [System.Windows.Automation.AutomationElement]::FromHandle($hw)
} catch {
    $ae = $null
}
if ($null -eq $ae) {
    if ($launched -and -not $launched.HasExited) { try { $launched.Kill() } catch {} }
    PreconditionMissing 'AutomationElement.FromHandle returned null'
}

function Prop($element, $property) {
    try { return $element.GetCurrentPropertyValue($property) } catch { return $null }
}
function ElName($element) { return [string](Prop $element ([System.Windows.Automation.AutomationElement]::NameProperty)) }
function ElType($element) { return (Prop $element ([System.Windows.Automation.AutomationElement]::ControlTypeProperty)) }
function ElRect($element) {
    try { return [System.Windows.Rect](Prop $element ([System.Windows.Automation.AutomationElement]::BoundingRectangleProperty)) } catch { return [System.Windows.Rect]::Empty }
}

$frameworkId = [string](Prop $ae ([System.Windows.Automation.AutomationElement]::FrameworkIdProperty))
$className = [string](Prop $ae ([System.Windows.Automation.AutomationElement]::ClassNameProperty))
$rootName = ElName $ae
$rootType = ElType $ae
Write-Host ("uia root framework=<{0}> class=<{1}> name=<{2}> controlType=<{3}>" -f `
    $frameworkId, $className, $rootName, ($(if ($rootType) { $rootType.ProgrammaticName } else { '' })))
if ($frameworkId -ne 'NaxUI') {
    Fail "UIA root FrameworkId is <$frameworkId>, expected NaxUI (custom provider not used)"
}
if ($rootType -ne [System.Windows.Automation.ControlType]::Window) {
    Fail "UIA root ControlType is <$(if ($rootType) { $rootType.ProgrammaticName } else { '' })>, expected Window"
}
if ($rootName -notmatch 'NaxUI') {
    Fail "UIA root Name <$rootName> does not contain NaxUI"
}

# ---- Direct children -------------------------------------------------------
$children = $ae.FindAll([System.Windows.Automation.TreeScope]::Children,
    [System.Windows.Automation.Condition]::TrueCondition)
$childCount = $children.Count
Write-Host "uia root children=$childCount"
if ($childCount -ge 8) {
    Pass "uia root children=$childCount (>=8)"
} else {
    Fail "uia root children=$childCount (expected >=8)"
}
$report = @()
for ($i = 0; $i -lt $childCount; $i++) {
    $c = $children[$i]
    $ct = ElType $c
    $cn = ElName $c
    $rc = ElRect $c
    $ctn = if ($ct) { $ct.ProgrammaticName } else { '' }
    $report += ("  [{0}] type=<{1}> name=<{2}> rect={3},{4} {5}x{6}" -f $i, $ctn, $cn, [int]$rc.X, [int]$rc.Y, [int]$rc.Width, [int]$rc.Height)
    if (-not $ctn) { Fail "child[$i] has empty ControlType" }
    if ([string]::IsNullOrEmpty($cn)) { Fail "child[$i] has empty Name" }
}
$report | ForEach-Object { Write-Host $_ }

# ---- Drive deterministic textbox input + IME commit (standalone mode) -----
if ($DriveInput) {
    [void][UiaWin]::ShowWindow($hw, 5)
    [void][UiaWin]::SetForegroundWindow($hw)
    Start-Sleep -Milliseconds 400
    $all0 = $ae.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        [System.Windows.Automation.Condition]::TrueCondition)
    $edit0 = $null
    for ($i = 0; $i -lt $all0.Count; $i++) {
        if ((ElType $all0[$i]) -eq [System.Windows.Automation.ControlType]::Edit) { $edit0 = $all0[$i]; break }
    }
    if ($null -eq $edit0) {
        Fail 'uia DriveInput could not find a textbox Edit'
    } else {
        $rr = ElRect $edit0
        $pt = New-Object UiaWin+POINT
        $pt.X = [int]($rr.X + $rr.Width / 2)
        $pt.Y = [int]($rr.Y + $rr.Height / 2)
        [void][UiaWin]::ScreenToClient($hw, [ref]$pt)
        $lp = [IntPtr]([int]((($pt.Y -shl 16) -bor ($pt.X -band 0xFFFF))))
        [void][UiaWin]::SendMessageW($hw, 0x0201, [IntPtr]1, $lp)
        [void][UiaWin]::SendMessageW($hw, 0x0202, [IntPtr]0, $lp)
        Start-Sleep -Milliseconds 300
        foreach ($ch in 'NaxUI'.ToCharArray()) {
            [void][UiaWin]::SendMessageW($hw, 0x0102, [IntPtr][int]$ch, [IntPtr]1)
        }
        Start-Sleep -Milliseconds 400
        $utf8 = [byte[]](0xE4, 0xBD, 0xA0, 0xE5, 0xA5, 0xBD) # UTF-8 for U+4F60 U+597D
        $h = [Runtime.InteropServices.Marshal]::AllocHGlobal($utf8.Length)
        try {
            [Runtime.InteropServices.Marshal]::Copy($utf8, 0, $h, $utf8.Length)
            $cds = New-Object UiaWin+COPYDATASTRUCT
            $cds.dwData = [IntPtr]0x4e415843
            $cds.cbData = $utf8.Length
            $cds.lpData = $h
            [void][UiaWin]::SendMessageW($hw, 0x004A, [IntPtr]0, [ref]$cds)
        } finally {
            [Runtime.InteropServices.Marshal]::FreeHGlobal($h)
        }
        Write-Host 'uia DriveInput clicked textbox, typed NaxUI, sent IME commit hook'
        Start-Sleep -Milliseconds 600
    }
}

# ---- Descendants: Edit, ProgressBar, Button + bounding rects --------------
$all = $ae.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    [System.Windows.Automation.Condition]::TrueCondition)
$descCount = $all.Count
Write-Host "uia descendants=$descCount"

$edits = @()
$progress = @()
$plusButton = $null
$numericTexts = @()
for ($i = 0; $i -lt $descCount; $i++) {
    $e = $all[$i]
    $ct = ElType $e
    if ($null -eq $ct) { continue }
    if ($ct -eq [System.Windows.Automation.ControlType]::Edit) { $edits += $e }
    elseif ($ct -eq [System.Windows.Automation.ControlType]::ProgressBar) { $progress += $e }
    elseif ($ct -eq [System.Windows.Automation.ControlType]::Button) {
        if ((ElName $e) -eq '+1') { $plusButton = $e }
    }
    if ($ct -eq [System.Windows.Automation.ControlType]::Text) {
        $nm = ElName $e
        if ($nm -match '^\d+$') { $numericTexts += $e }
    }
}

if ($edits.Count -ge 1) { Pass "uia textbox Edit present count=$($edits.Count)" } else { Fail 'uia textbox Edit missing' }
if ($progress.Count -ge 1) { Pass "uia ProgressBar present count=$($progress.Count)" } else { Fail 'uia ProgressBar missing' }
if ($null -ne $plusButton) {
    $rb = ElRect $plusButton
    if ($rb.Width -gt 0 -and $rb.Height -gt 0) {
        Pass ("uia +1 button present rect={0},{1} {2}x{3}" -f [int]$rb.X, [int]$rb.Y, [int]$rb.Width, [int]$rb.Height)
    } else {
        Fail 'uia +1 button bounding rectangle is empty'
    }
} else {
    Fail 'uia +1 button missing'
}

foreach ($e in $edits) {
    $rc = ElRect $e
    if ($rc.Width -le 0 -or $rc.Height -le 0) { Fail ("uia Edit <{0}> has empty bounds" -f (ElName $e)) }
}
foreach ($e in $progress) {
    $rc = ElRect $e
    if ($rc.Width -le 0 -or $rc.Height -le 0) { Fail 'uia ProgressBar has empty bounds' }
}

# ---- ValuePattern on the IME-committed textbox ----------------------------
$committed = $null
$values = @()
foreach ($e in $edits) {
    try {
        $vp = $e.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
        $v = [string]$vp.Current.Value
        $values += ("<{0}>" -f $v)
        if ($v.EndsWith($expectedInput)) { $committed = $v }
    } catch {
        $values += ("<error: {0}>" -f $_.Exception.Message)
    }
}
$codepoints = ''
if ($null -ne $committed) {
    $codepoints = -join ($committed.ToCharArray() | ForEach-Object { '{0:X4}' -f [int]$_ })
    Pass ("uia textbox ValuePattern=<{0}> codepoints={1}" -f $committed, $codepoints)
} elseif ($DriveInput -or $ExpectCommitted) {
    Fail ("uia textbox ValuePattern did not end with NaxUI+U+4F60U+597D; values=" + ($values -join ' '))
} else {
    Write-Host ("INFO uia textbox ValuePattern values=" + ($values -join ' ') + ' (no committed input asserted)')
}

# ---- TextPattern: document range, text, movement, selection ----------------
$targetEdit = $null
foreach ($e in $edits) {
    try {
        $v = [string]($e.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value)
        if (($DriveInput -or $ExpectCommitted) -and $v.EndsWith($expectedInput)) { $targetEdit = $e; break }
    } catch {}
}
if ($null -eq $targetEdit -and $edits.Count -gt 0) { $targetEdit = $edits[0] }
if ($null -eq $targetEdit) {
    Fail 'TextPattern target textbox missing'
} else {
    try {
        $tp = $targetEdit.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern)
        $valueNow = [string]($targetEdit.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value)
        $doc = $tp.DocumentRange
        $docText = [string]$doc.GetText(-1)
        if ($docText -eq $valueNow) {
            Pass ("uia TextPattern DocumentRange.GetText=<{0}> matches ValuePattern" -f $docText)
        } else {
            Fail ("uia TextPattern GetText=<{0}> != ValuePattern=<{1}>" -f $docText, $valueNow)
        }
        $selKind = $tp.SupportedTextSelection
        if ($selKind -eq [System.Windows.Automation.SupportedTextSelection]::Single) {
            Pass 'uia TextPattern SupportedTextSelection=Single'
        } else {
            Fail ("uia TextPattern SupportedTextSelection=<{0}>, expected Single" -f $selKind)
        }
        $movedEnd = $doc.Move([System.Windows.Automation.Text.TextUnit]::Document, 1)
        $endText = [string]$doc.GetText(-1)
        if ($endText -eq '') {
            Pass ("uia TextPattern Move(Document,+1) collapsed document range")
        } else {
            Fail ("uia TextPattern Move(Document,+1) left text=<{0}>" -f $endText)
        }
        $movedStart = $doc.Move([System.Windows.Automation.Text.TextUnit]::Document, -1)
        $doc.ExpandToEnclosingUnit([System.Windows.Automation.Text.TextUnit]::Document)
        $fullAgain = [string]$doc.GetText(-1)
        if ($fullAgain -eq $docText) {
            Pass 'uia TextPattern ExpandToEnclosingUnit(Document) restored full text'
        } else {
            Fail ("uia TextPattern ExpandToEnclosingUnit(Document) text=<{0}> != <{1}>" -f $fullAgain, $docText)
        }
        $sel = $tp.GetSelection()
        $selCount = if ($null -eq $sel) { 0 } else { @($sel).Count }
        Pass ("uia TextPattern GetSelection count={0}" -f $selCount)
    } catch {
        Fail ("uia TextPattern failed: " + $_.Exception.Message)
    }
}

# Drive the multiline notes box so character and line navigation can be checked
# against real newline-delimited text (WM_KEYDOWN VK_RETURN inserts "\n").
$multi = if ($edits.Count -ge 2) { $edits[1] } else { $null }
if ($null -ne $multi -and ($DriveInput -or $ExpectCommitted)) {
    try {
        $rr = ElRect $multi
        if ($rr.Width -gt 0 -and $rr.Height -gt 0) {
            $pt = New-Object UiaWin+POINT
            $pt.X = [int]($rr.X + $rr.Width / 2)
            $pt.Y = [int]($rr.Y + $rr.Height / 2)
            [void][UiaWin]::ScreenToClient($hw, [ref]$pt)
            $lp = [IntPtr]([int]((($pt.Y -shl 16) -bor ($pt.X -band 0xFFFF))))
            [void][UiaWin]::SendMessageW($hw, 0x0201, [IntPtr]1, $lp)
            [void][UiaWin]::SendMessageW($hw, 0x0202, [IntPtr]0, $lp)
            Start-Sleep -Milliseconds 200
            foreach ($ch in 'ab'.ToCharArray()) { [void][UiaWin]::SendMessageW($hw, 0x0102, [IntPtr][int]$ch, [IntPtr]1) }
            [void][UiaWin]::SendMessageW($hw, 0x0100, [IntPtr]13, [IntPtr]1)
            foreach ($ch in 'cd'.ToCharArray()) { [void][UiaWin]::SendMessageW($hw, 0x0102, [IntPtr][int]$ch, [IntPtr]1) }
            Start-Sleep -Milliseconds 400
        }
        $tp2 = $multi.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern)
        $doc2 = $tp2.DocumentRange
        $t2 = [string]$doc2.GetText(-1)
        if ($t2.Contains("`n") -and $t2.EndsWith('cd')) {
            Pass ("uia TextPattern multiline text=<{0}>" -f $t2.Replace("`n", '\n'))
        } else {
            Fail ("uia TextPattern multiline text=<{0}> did not contain newline+cd" -f $t2.Replace("`n", '\n'))
        }
        $doc2.Move([System.Windows.Automation.Text.TextUnit]::Document, -1) | Out-Null
        $doc2.MoveEndpointByUnit([System.Windows.Automation.Text.TextPatternRangeEndpoint]::End,
            [System.Windows.Automation.Text.TextUnit]::Line, 1) | Out-Null
        $firstLine = [string]$doc2.GetText(-1)
        if ($firstLine -eq "ab`n") {
            Pass 'uia TextPattern line endpoint navigation covered first line'
        } else {
            Fail ("uia TextPattern line endpoint text=<{0}>, expected ab<newline>" -f $firstLine.Replace("`n", '\n'))
        }
        $doc3 = $tp2.DocumentRange
        $doc3.MoveEndpointByUnit([System.Windows.Automation.Text.TextPatternRangeEndpoint]::Start,
            [System.Windows.Automation.Text.TextUnit]::Character, 3) | Out-Null
        $charText = [string]$doc3.GetText(-1)
        if ($charText -eq 'cd') {
            Pass 'uia TextPattern character endpoint navigation selected cd'
        } else {
            Fail ("uia TextPattern character endpoint text=<{0}>, expected cd" -f $charText)
        }
    } catch {
        Fail ("uia TextPattern multiline navigation failed: " + $_.Exception.Message)
    }
}

# ---- TogglePattern on the checkbox ------------------------------------------
$checkbox = $null
foreach ($e in $all) {
    if ((ElType $e) -eq [System.Windows.Automation.ControlType]::CheckBox) { $checkbox = $e; break }
}
if ($null -eq $checkbox) {
    Fail 'uia TogglePattern checkbox missing'
} else {
    try {
        $tg = $checkbox.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern)
        $state = $tg.Current.ToggleState
        Pass ("uia TogglePattern present state=<{0}>" -f $state)
        if ($state -eq [System.Windows.Automation.ToggleState]::Off) {
            $tg.Toggle()
            $deadline = [DateTime]::UtcNow.AddSeconds(6)
            $now = $state
            while ([DateTime]::UtcNow -lt $deadline) {
                Start-Sleep -Milliseconds 150
                $now = $tg.Current.ToggleState
                if ($now -ne $state) { break }
            }
            if ($now -eq [System.Windows.Automation.ToggleState]::On) {
                Pass 'uia TogglePattern Off -> On'
            } else {
                Fail ("uia TogglePattern state <{0}> -> <{1}>, expected On" -f $state, $now)
            }
        } elseif ($state -eq [System.Windows.Automation.ToggleState]::On) {
            Pass 'uia TogglePattern already On (toggle action available)'
        } else {
            Fail ("uia TogglePattern indeterminate state=<{0}>" -f $state)
        }
    } catch {
        Fail ("uia TogglePattern failed: " + $_.Exception.Message)
    }
}

# ---- RangeValuePattern on the progressbar -----------------------------------
if ($progress.Count -ge 1) {
    try {
        $rv = $progress[0].GetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern)
        $rmin = [double]$rv.Current.Minimum
        $rmax = [double]$rv.Current.Maximum
        $rval = [double]$rv.Current.Value
        if ($rmin -eq 0 -and $rmax -eq 100) {
            Pass ("uia RangeValuePattern min={0} max={1} value={2}" -f $rmin, $rmax, $rval)
        } else {
            Fail ("uia RangeValuePattern min={0} max={1}, expected 0..100" -f $rmin, $rmax)
        }
        $rv.SetValue(70)
        $deadline = [DateTime]::UtcNow.AddSeconds(6)
        $afterRv = $rval
        while ([DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 150
            $afterRv = [double]$rv.Current.Value
            if ([Math]::Abs($afterRv - 70.0) -lt 0.01) { break }
        }
        if ([Math]::Abs($afterRv - 70.0) -lt 0.01) {
            Pass ("uia RangeValuePattern SetValue(70) applied value={0}" -f $afterRv)
        } else {
            Fail ("uia RangeValuePattern SetValue(70) left value={0}" -f $afterRv)
        }
        try {
            $pv = [string]($progress[0].GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value)
            if ($pv -eq '70') { Pass ("uia ProgressBar ValuePattern follows SetValue=<{0}>" -f $pv) }
            else { Fail ("uia ProgressBar ValuePattern=<{0}> after SetValue, expected 70 (documented overlap)" -f $pv) }
        } catch {
            Fail ("uia ProgressBar ValuePattern missing: " + $_.Exception.Message)
        }
    } catch {
        Fail ("uia RangeValuePattern failed: " + $_.Exception.Message)
    }
} else {
    Fail 'uia RangeValuePattern ProgressBar missing'
}

# ---- InvokePattern advances the counter by one ----------------------------
if ($null -ne $plusButton) {
    $before = if ($numericTexts.Count -ge 1) { ElName $numericTexts[0] } else { '' }
    Write-Host "uia counter before=<${before}>"
    if ($before -match '^\d+$') {
        $beforeVal = [int]$before
        $invoked = $false
        try {
            $ip = $plusButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
            $ip.Invoke()
            $invoked = $true
            Pass 'uia +1 InvokePattern.Invoke returned'
        } catch {
            Fail ("uia InvokePattern failed: " + $_.Exception.Message)
        }
        if ($invoked) {
            $deadline = [DateTime]::UtcNow.AddSeconds(6)
            $after = ''
            while ([DateTime]::UtcNow -lt $deadline) {
                Start-Sleep -Milliseconds 250
                $snap = $ae.FindAll([System.Windows.Automation.TreeScope]::Descendants,
                    [System.Windows.Automation.Condition]::TrueCondition)
                foreach ($e in $snap) {
                    if ((ElType $e) -eq [System.Windows.Automation.ControlType]::Text) {
                        $nm = ElName $e
                        if ($nm -match '^\d+$') { $after = $nm; break }
                    }
                }
                if ($after -eq [string]($beforeVal + 1)) { break }
            }
            if ($after -eq [string]($beforeVal + 1)) {
                Pass "uia InvokePattern counter $before -> $after"
            } else {
                Fail "uia InvokePattern counter $before -> <$after> (expected $($beforeVal + 1))"
            }
        }
    } else {
        Fail "uia counter text not numeric: <$before>"
    }
}

if ($launched -and -not $launched.HasExited) { try { $launched.Kill() } catch {} }
Finish $(if ($script:failures.Count -gt 0) { 1 } else { 0 })
