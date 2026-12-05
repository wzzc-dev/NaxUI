<#
.SYNOPSIS
    Run a PowerShell script on the active console desktop as the logged-in user.

.DESCRIPTION
    The Orca worker shell runs in Windows Session 0, where GUI processes cannot
    create a visible top-level window.  WTSQueryUserToken requires SeTcbPrivilege,
    so this script must itself be started as SYSTEM (for example by a one-shot
    scheduled task).  It duplicates the console session's user token and calls
    CreateProcessAsUserW with lpDesktop = "winsta0\default", which places the
    child on the real Session 1 desktop.

    This is test infrastructure only; no product code depends on it.
#>
param(
    [Parameter(Mandatory = $true)][string]$Script,
    [string]$OutLog,
    [string]$WorkingDirectory,
    [string]$ScriptArgs,
    [string]$ScriptArgsFile,
    [int]$SessionId = 0,
    [switch]$Elevate
)

$ErrorActionPreference = 'Stop'
$OriginalLocation = (Get-Location).Path

function Resolve-PathOrThrow([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { throw "missing path: $path" }
    return (Resolve-Path -LiteralPath $path).Path
}

$Script = Resolve-PathOrThrow $Script
if (-not $WorkingDirectory) { $WorkingDirectory = Split-Path -Parent $Script }
if (-not [System.IO.Path]::IsPathRooted($WorkingDirectory)) {
    $WorkingDirectory = Join-Path $OriginalLocation $WorkingDirectory
}
$WorkingDirectory = Resolve-PathOrThrow $WorkingDirectory
if (-not $OutLog) {
    $OutLog = Join-Path $WorkingDirectory 'session1_exec.log'
} elseif (-not [System.IO.Path]::IsPathRooted($OutLog)) {
    $OutLog = Join-Path $OriginalLocation $OutLog
}
$outLogDir = Split-Path -Parent $OutLog
if ($outLogDir) { New-Item -ItemType Directory -Force -Path $outLogDir | Out-Null }

function Test-IsSystem {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    return $identity.User.Value -eq 'S-1-5-18'
}

# When not running as SYSTEM, elevate through a one-shot scheduled task.  The
# task launches this same script with -Elevate so the token-duplication branch
# runs with SeTcbPrivilege available.
if (-not $Elevate) {
    if (-not (Test-IsSystem)) {
        $taskName = 'NaxUISession1Exec_' + [Guid]::NewGuid().ToString('N')
        $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        # schtasks limits /tr to 261 characters.  Put the full arguments in a
        # short SYSTEM-readable wrapper and point the task at that wrapper.
        $taskScript = Join-Path (Join-Path $env:SystemRoot 'Temp') ('naxui-session1-' + [Guid]::NewGuid().ToString('N') + '.ps1')
        $inner = "& `"$PSCommandPath`" -Elevate -Script `"$Script`" -OutLog `"$OutLog`" -WorkingDirectory `"$WorkingDirectory`""
        $argsFile = $null
        if ($PSBoundParameters.ContainsKey('ScriptArgs')) {
            $argsFile = Join-Path (Join-Path $env:SystemRoot 'Temp') ('naxui-session1-args-' + [Guid]::NewGuid().ToString('N') + '.txt')
            Set-Content -LiteralPath $argsFile -Value $ScriptArgs -NoNewline
            $inner += " -ScriptArgsFile `"$argsFile`""
        }
        if ($SessionId -gt 0) { $inner += " -SessionId $SessionId" }
        Set-Content -LiteralPath $taskScript -Value $inner -Encoding UTF8
        $taskCommand = "`"$powershell`" -NoProfile -ExecutionPolicy Bypass -File `"$taskScript`""
        Write-Host "scheduling SYSTEM task $taskName"
        & schtasks.exe /create /tn $taskName /tr $taskCommand /sc once /st 23:59 /ru SYSTEM /rl HIGHEST /f | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'schtasks /create failed' }
        try {
            & schtasks.exe /run /tn $taskName | Out-Host
            if ($LASTEXITCODE -ne 0) { throw 'schtasks /run failed' }
            $deadline = [DateTime]::UtcNow.AddMinutes(10)
            $started = $false
            while ([DateTime]::UtcNow -lt $deadline) {
                Start-Sleep -Milliseconds 500
                $csv = & schtasks.exe /query /tn $taskName /fo CSV /v 2>$null
                if ($LASTEXITCODE -ne 0) { continue }
                $row = $csv | ConvertFrom-Csv | Select-Object -First 1
                $status = [string]$row.Status
                if ($status -eq 'Running') { $started = $true }
                if ($started -and $status -ne 'Running') { break }
            }
        } finally {
            & schtasks.exe /delete /tn $taskName /f 2>$null | Out-Null
            Remove-Item -LiteralPath $taskScript -Force -ErrorAction SilentlyContinue
            if ($argsFile) { Remove-Item -LiteralPath $argsFile -Force -ErrorAction SilentlyContinue }
        }
        if (-not (Test-Path -LiteralPath $OutLog)) {
            throw "scheduled task finished without writing $OutLog"
        }
        Get-Content -LiteralPath $OutLog -Raw
        $text = Get-Content -LiteralPath $OutLog -Raw
        $match = [regex]::Match($text, 'exit=(\d+)')
        if (-not $match.Success) { throw 'child exit code was not recorded' }
        exit [int]$match.Groups[1].Value
    }
}

$systemLog = $OutLog + '.system.txt'
Start-Transcript -Path $systemLog -Force | Out-Null
Write-Host "system launcher log: $systemLog"

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class Session1Exec {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    public struct STARTUPINFO {
        public int cb;
        public string lpReserved;
        public string lpDesktop;
        public string lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput, hStdOutput, hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_INFORMATION {
        public IntPtr hProcess, hThread;
        public int dwProcessId, dwThreadId;
    }
    [DllImport("kernel32.dll")] public static extern uint WTSGetActiveConsoleSessionId();
    [DllImport("wtsapi32.dll", SetLastError=true)] public static extern bool WTSQueryUserToken(uint sessionId, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError=true)] public static extern bool DuplicateTokenEx(IntPtr token, uint access, IntPtr attrs, int impersonationLevel, int tokenType, out IntPtr primary);
    [DllImport("userenv.dll", SetLastError=true)] public static extern bool CreateEnvironmentBlock(out IntPtr env, IntPtr token, bool inherit);
    [DllImport("userenv.dll")] public static extern bool DestroyEnvironmentBlock(IntPtr env);
    [DllImport("advapi32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
    public static extern bool CreateProcessAsUserW(IntPtr token, string app, string cmd, IntPtr pa, IntPtr ta, bool inherit, uint flags, IntPtr env, string cwd, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
    [DllImport("kernel32.dll", SetLastError=true)] public static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError=true)] public static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32.dll", SetLastError=true)] public static extern bool GetExitCodeProcess(IntPtr h, out uint code);
}
"@

if (-not (Test-IsSystem)) {
    throw 'WTSQueryUserToken needs SeTcbPrivilege; run this script as SYSTEM'
}

if ($SessionId -le 0) {
    $SessionId = [int][Session1Exec]::WTSGetActiveConsoleSessionId()
}
if ($SessionId -le 0) { throw 'no active console session found' }

$userToken = [IntPtr]::Zero
if (-not [Session1Exec]::WTSQueryUserToken($SessionId, [ref]$userToken)) {
    throw "WTSQueryUserToken failed for session $SessionId (Win32 $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
}

$primary = [IntPtr]::Zero
$envBlock = [IntPtr]::Zero
$pi = New-Object Session1Exec+PROCESS_INFORMATION
try {
    if (-not [Session1Exec]::DuplicateTokenEx($userToken, 0x02000000, [IntPtr]::Zero, 2, 1, [ref]$primary)) {
        throw "DuplicateTokenEx failed (Win32 $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
    }
    if (-not [Session1Exec]::CreateEnvironmentBlock([ref]$envBlock, $primary, $false)) {
        throw "CreateEnvironmentBlock failed (Win32 $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
    }
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $si = New-Object Session1Exec+STARTUPINFO
    $si.cb = [Runtime.InteropServices.Marshal]::SizeOf([type][Session1Exec+STARTUPINFO])
    $si.lpDesktop = 'winsta0\default'
    $si.dwFlags = 1
    $si.wShowWindow = 5
    $cmdline = "-NoProfile -ExecutionPolicy Bypass -File `"$Script`""
    if ($ScriptArgsFile -and (Test-Path -LiteralPath $ScriptArgsFile)) {
        $extraArgs = (Get-Content -LiteralPath $ScriptArgsFile -Raw).Trim()
        if ($extraArgs) { $cmdline += ' ' + $extraArgs }
    }
    Write-Host "application: $powershell"
    Write-Host "command line: $cmdline"
    Write-Host "working directory: $WorkingDirectory"
    if (-not [Session1Exec]::CreateProcessAsUserW($primary, $powershell, $cmdline, [IntPtr]::Zero, [IntPtr]::Zero, $false, 0x00000400, $envBlock, $WorkingDirectory, [ref]$si, [ref]$pi)) {
        throw "CreateProcessAsUserW failed (Win32 $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
    }
    [void][Session1Exec]::WaitForSingleObject($pi.hProcess, [uint32]::MaxValue)
    $code = [uint32]0
    [void][Session1Exec]::GetExitCodeProcess($pi.hProcess, [ref]$code)
    $line = "exit=$code pid=$($pi.dwProcessId) session=$SessionId"
    Write-Host $line
    Set-Content -LiteralPath $OutLog -Value $line -Encoding ASCII
} finally {
    if ($pi.hProcess -ne [IntPtr]::Zero) { [void][Session1Exec]::CloseHandle($pi.hProcess) }
    if ($pi.hThread -ne [IntPtr]::Zero) { [void][Session1Exec]::CloseHandle($pi.hThread) }
    if ($envBlock -ne [IntPtr]::Zero) { [void][Session1Exec]::DestroyEnvironmentBlock($envBlock) }
    if ($primary -ne [IntPtr]::Zero) { [void][Session1Exec]::CloseHandle($primary) }
    if ($userToken -ne [IntPtr]::Zero) { [void][Session1Exec]::CloseHandle($userToken) }
    if ($ScriptArgsFile) { Remove-Item -LiteralPath $ScriptArgsFile -Force -ErrorAction SilentlyContinue }
}
try { Stop-Transcript | Out-Null } catch {}
