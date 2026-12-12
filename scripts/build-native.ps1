<#
.SYNOPSIS
    Build the NaxUI native Windows backend and the native_counter example.

.DESCRIPTION
    Compiles the Win32 backend C sources with Zig's clang driver (GNU ABI
    objects, which the pinned Nax internal COFF linker ingests directly),
    locates a GDI import library, then links the shared Nax node tree
    example into a real x86_64 Windows executable.

    This script assumes scripts/bootstrap-nax.ps1 has already built the
    pinned Nax compiler and Windows runtime.
#>
param(
    [string]$NaxSrc,
    [string]$OutDir = 'build-win',
    [string]$Configuration = 'Release',
    [string]$ProjectDir,
    [string]$Source,
    [string]$Output,
    [switch]$SingleTarget
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not $NaxSrc) {
    $NaxSrc = if ($env:NAX_SRC) { $env:NAX_SRC } else { Join-Path $Root '.toolchain\nax-src' }
}
$NaxSrc = (Resolve-Path -LiteralPath $NaxSrc).Path
if ($ProjectDir) {
    $ProjectRoot = (Resolve-Path -LiteralPath $ProjectDir).Path
} else {
    $ProjectRoot = $Root
}
Set-Location $ProjectRoot

function Resolve-Zig {
    if ($env:ZIG -and (Test-Path $env:ZIG)) { return (Resolve-Path $env:ZIG).Path }
    $candidates = @(
        (Join-Path $Root '.toolchain\zigwheel\ziglang\zig.exe'),
        (Join-Path $Root '.toolchain\zig\zig.exe')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) { return (Resolve-Path $candidate).Path }
    }
    $zigRoot = Join-Path $Root '.toolchain\zig'
    if (Test-Path $zigRoot) {
        $found = Get-ChildItem -Path $zigRoot -Recurse -Filter zig.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    $command = Get-Command zig -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    throw 'Zig was not found. Run scripts/bootstrap-nax.ps1 or set ZIG to zig.exe.'
}

function Find-SdkLib([string]$Name) {
    $cached = Join-Path $Root (Join-Path '.toolchain\sdk' $Name.ToLowerInvariant())
    if (Test-Path $cached) { return (Resolve-Path $cached).Path }
    $roots = @()
    if ($env:ProgramFiles) { $roots += Join-Path $env:ProgramFiles 'Windows Kits\10\Lib' }
    $x86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if ($x86) { $roots += Join-Path $x86 'Windows Kits\10\Lib' }
    $found = @()
    foreach ($root in $roots) {
        if (Test-Path $root) {
            $found += Get-ChildItem -Path $root -Directory |
                ForEach-Object { Join-Path $_.FullName "um\x64\$Name" } |
                Where-Object { Test-Path $_ }
        }
    }
    if ($found.Count -eq 0) { throw "$Name was not found in the installed Windows SDK." }
    # Newest SDK version first.
    return ($found | Sort-Object -Descending | Select-Object -First 1)
}

$nax = Join-Path $NaxSrc 'build-release\nax.exe'
if (-not (Test-Path $nax)) {
    throw "Nax compiler not found at $nax. Run scripts/bootstrap-nax.ps1 first."
}
$runtime = Join-Path $NaxSrc 'lib\windows_amd64\libruntime.a'
if (-not (Test-Path $runtime)) {
    throw "Nax Windows runtime not found at $runtime. Run scripts/bootstrap-nax.ps1 first."
}

function Invoke-NaxBuild([string[]]$Arguments) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $nax @Arguments 2>&1
        return @{ ExitCode = $LASTEXITCODE; Output = $output }
    } finally {
        $ErrorActionPreference = $previous
    }
}

$zig = Resolve-Zig
$env:NAX_ROOT = (Resolve-Path $NaxSrc).Path
$msys = 'C:\msys64\ucrt64\bin'
if (Test-Path $msys) {
    $env:PATH = "$msys;$env:PATH"
}
$env:PATH = "$(Split-Path $zig);$env:PATH"

if ($SingleTarget -or $ProjectDir) {
    $objDir = Join-Path $ProjectRoot '.naxui\build\native\win32\gnu'
} else {
    $objDir = Join-Path $Root 'native\lib\win32\gnu'
}
New-Item -ItemType Directory -Force -Path $objDir | Out-Null
$sdkDir = Join-Path $Root '.toolchain\sdk'
New-Item -ItemType Directory -Force -Path $sdkDir | Out-Null
$gdi = Join-Path $sdkDir 'gdi32.lib'
$gdiSource = Find-SdkLib 'Gdi32.Lib'
if ([System.IO.Path]::GetFullPath($gdiSource) -ne [System.IO.Path]::GetFullPath($gdi)) {
    Copy-Item -LiteralPath $gdiSource -Destination $gdi -Force
}
$comdlg = Join-Path $sdkDir 'comdlg32.lib'
$comdlgSource = Find-SdkLib 'ComDlg32.Lib'
if ([System.IO.Path]::GetFullPath($comdlgSource) -ne [System.IO.Path]::GetFullPath($comdlg)) {
    Copy-Item -LiteralPath $comdlgSource -Destination $comdlg -Force
}
$shell32 = Join-Path $sdkDir 'shell32.lib'
$shell32Source = Find-SdkLib 'Shell32.Lib'
if ([System.IO.Path]::GetFullPath($shell32Source) -ne [System.IO.Path]::GetFullPath($shell32)) {
    Copy-Item -LiteralPath $shell32Source -Destination $shell32 -Force
}

$flags = @('-target', 'x86_64-windows-gnu', '-O2', '-c')
if ($Configuration -eq 'Debug') { $flags = @('-target', 'x86_64-windows-gnu', '-O0', '-g', '-c') }
$cxxFlags = $flags + @('-fno-exceptions', '-fno-rtti')

Write-Host "== zig =="
& $zig version
foreach ($shimSource in @('native\win32.c', 'native\image.c', 'native\platform.c',
                          'native\diagnostics.c')) {
    $name = [System.IO.Path]::GetFileNameWithoutExtension($shimSource)
    $obj = Join-Path $objDir "$name.obj"
    Write-Host "== compile $shimSource =="
    & $zig cc @flags (Join-Path $Root $shimSource) -o $obj
    if ($LASTEXITCODE -ne 0) { throw "zig failed to compile $shimSource" }
}
Write-Host "== compile native/windows_text.cpp =="
$windowsTextObj = Join-Path $objDir 'windows_text.obj'
& $zig c++ @cxxFlags (Join-Path $Root 'native\windows_text.cpp') -o $windowsTextObj
if ($LASTEXITCODE -ne 0) { throw 'zig failed to compile native/windows_text.cpp' }

if (-not $SingleTarget) {
    New-Item -ItemType Directory -Force -Path (Join-Path $Root $OutDir) | Out-Null
    $runDir = Join-Path $Root (Join-Path $OutDir 'run')
    New-Item -ItemType Directory -Force -Path $runDir | Out-Null
    $exe = Join-Path (Join-Path $Root $OutDir) 'native_counter.exe'
}

$ldflags = @(
    (Join-Path $objDir 'win32.obj'),
    (Join-Path $objDir 'image.obj'),
    (Join-Path $objDir 'platform.obj'),
    (Join-Path $objDir 'diagnostics.obj'),
    (Join-Path $objDir 'windows_text.obj'),
    (Join-Path $sdkDir 'gdi32.lib'),
    (Join-Path $sdkDir 'comdlg32.lib'),
    (Join-Path $sdkDir 'shell32.lib')
) -join ' '
$ldflags = $ldflags.Replace('\', '/')

if ($SingleTarget) {
    if (-not $Source) { throw '-SingleTarget requires -Source.' }
    if (-not $Output) {
        $stem = [System.IO.Path]::GetFileNameWithoutExtension($Source)
        $Output = Join-Path $ProjectRoot (Join-Path '.naxui\build' "$stem.exe")
    }
    if (-not [System.IO.Path]::IsPathRooted($Source)) {
        $Source = Join-Path $ProjectRoot $Source
    }
    if (-not [System.IO.Path]::IsPathRooted($Output)) {
        $Output = Join-Path $ProjectRoot $Output
    }
    if (-not $Output.EndsWith('.exe')) { $Output += '.exe' }
    $outDir = Split-Path -Parent $Output
    if ($outDir) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
    Write-Host "== link $([System.IO.Path]::GetFileName($Output)) =="
    $singleResult = Invoke-NaxBuild @(
        'build', '--target', 'windows_amd64', '-o', $Output, '--verbose',
        '--ldflags', $ldflags, $Source
    )
    if ($singleResult.ExitCode -ne 0) {
        $singleResult.Output | Write-Host
        throw "nax build failed for $Source"
    }
    if (-not (Test-Path -LiteralPath $Output)) { throw "nax build did not produce $Output" }
    Write-Host ("built {0} ({1} bytes)" -f $Output, (Get-Item -LiteralPath $Output).Length)
    return
}

Write-Host "== link native_counter =="
$nativeLog = Join-Path $runDir 'native_counter-build.log'
$nativeResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $exe, '--verbose',
    '--ldflags', $ldflags, 'examples/native_counter/native_counter.n'
)
$nativeOutput = $nativeResult.Output
$nativeExit = $nativeResult.ExitCode
$nativeOutput | Set-Content -LiteralPath $nativeLog
if ($nativeExit -ne 0) {
    Get-Content -LiteralPath $nativeLog | Write-Host
    $diagDir = Join-Path $Root 'build-win/smoke/web/diag'
    New-Item -ItemType Directory -Force -Path $diagDir | Out-Null
    Get-ChildItem -Path $env:TEMP -Directory -Filter 'nax-build.*' -ErrorAction SilentlyContinue |
        Copy-Item -Destination $diagDir -Recurse -Force
}
if ($nativeExit -ne 0) { throw 'nax build failed for examples/native_counter/native_counter.n' }

Copy-Item -LiteralPath $exe -Destination (Join-Path $runDir 'native_counter.exe') -Force
$size = (Get-Item $exe).Length
Write-Host "built $exe ($size bytes)"
Write-Host "run copy at $(Join-Path $runDir 'native_counter.exe')"

$desktopExe = Join-Path (Join-Path $Root $OutDir) 'desktop.exe'
Write-Host "== link desktop services example =="
$desktopResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $desktopExe, '--verbose',
    '--ldflags', $ldflags, 'examples/desktop/desktop.n'
)
if ($desktopResult.ExitCode -ne 0) {
    $desktopResult.Output | Write-Host
    throw 'nax build failed for examples/desktop/desktop.n'
}
Copy-Item -LiteralPath $desktopExe -Destination (Join-Path $runDir 'desktop.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $desktopExe, (Get-Item -LiteralPath $desktopExe).Length)

$multiwindowExe = Join-Path (Join-Path $Root $OutDir) 'multiwindow.exe'
Write-Host "== link multiwindow example =="
$multiwindowResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $multiwindowExe, '--verbose',
    '--ldflags', $ldflags, 'examples/multiwindow/multiwindow.n'
)
if ($multiwindowResult.ExitCode -ne 0) {
    $multiwindowResult.Output | Write-Host
    throw 'nax build failed for examples/multiwindow/multiwindow.n'
}
Copy-Item -LiteralPath $multiwindowExe -Destination (Join-Path $runDir 'multiwindow.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $multiwindowExe, (Get-Item -LiteralPath $multiwindowExe).Length)

$desktopShellExe = Join-Path (Join-Path $Root $OutDir) 'desktop_shell.exe'
Write-Host "== link desktop-shell example =="
$desktopShellResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $desktopShellExe, '--verbose',
    '--ldflags', $ldflags, 'examples/desktop_shell/desktop_shell.n'
)
if ($desktopShellResult.ExitCode -ne 0) {
    $desktopShellResult.Output | Write-Host
    throw 'nax build failed for examples/desktop_shell/desktop_shell.n'
}
Copy-Item -LiteralPath $desktopShellExe -Destination (Join-Path $runDir 'desktop_shell.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $desktopShellExe, (Get-Item -LiteralPath $desktopShellExe).Length)

$rtlTransformExe = Join-Path (Join-Path $Root $OutDir) 'rtl_transform.exe'
Write-Host "== link RTL/transform example =="
$rtlTransformResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $rtlTransformExe, '--verbose',
    '--ldflags', $ldflags, 'examples/rtl_transform/rtl_transform.n'
)
if ($rtlTransformResult.ExitCode -ne 0) {
    $rtlTransformResult.Output | Write-Host
    throw 'nax build failed for examples/rtl_transform/rtl_transform.n'
}
Copy-Item -LiteralPath $rtlTransformExe -Destination (Join-Path $runDir 'rtl_transform.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $rtlTransformExe, (Get-Item -LiteralPath $rtlTransformExe).Length)

$transformProbeExe = Join-Path (Join-Path $Root $OutDir) 'transform_probe.exe'
Write-Host "== link transform probe example =="
$transformProbeResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $transformProbeExe, '--verbose',
    '--ldflags', $ldflags, 'examples/transform_probe/transform_probe.n'
)
if ($transformProbeResult.ExitCode -ne 0) {
    $transformProbeResult.Output | Write-Host
    throw 'nax build failed for examples/transform_probe/transform_probe.n'
}
Copy-Item -LiteralPath $transformProbeExe -Destination (Join-Path $runDir 'transform_probe.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $transformProbeExe, (Get-Item -LiteralPath $transformProbeExe).Length)

$windowStateProbeExe = Join-Path (Join-Path $Root $OutDir) 'window_state_probe.exe'
Write-Host "== link window state probe example =="
$windowStateProbeResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $windowStateProbeExe, '--verbose',
    '--ldflags', $ldflags, 'examples/window_state_probe/window_state_probe.n'
)
if ($windowStateProbeResult.ExitCode -ne 0) {
    $windowStateProbeResult.Output | Write-Host
    throw 'nax build failed for examples/window_state_probe/window_state_probe.n'
}
Copy-Item -LiteralPath $windowStateProbeExe -Destination (Join-Path $runDir 'window_state_probe.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $windowStateProbeExe, (Get-Item -LiteralPath $windowStateProbeExe).Length)

$keyboardProbeExe = Join-Path (Join-Path $Root $OutDir) 'keyboard_probe.exe'
Write-Host "== link keyboard probe example =="
$keyboardProbeResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $keyboardProbeExe, '--verbose',
    '--ldflags', $ldflags, 'examples/keyboard_probe/keyboard_probe.n'
)
if ($keyboardProbeResult.ExitCode -ne 0) {
    $keyboardProbeResult.Output | Write-Host
    throw 'nax build failed for examples/keyboard_probe/keyboard_probe.n'
}
Copy-Item -LiteralPath $keyboardProbeExe -Destination (Join-Path $runDir 'keyboard_probe.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $keyboardProbeExe, (Get-Item -LiteralPath $keyboardProbeExe).Length)

$monitorProbeExe = Join-Path (Join-Path $Root $OutDir) 'monitor_probe.exe'
Write-Host "== link monitor probe example =="
$monitorProbeResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $monitorProbeExe, '--verbose',
    '--ldflags', $ldflags, 'examples/monitor_probe/monitor_probe.n'
)
if ($monitorProbeResult.ExitCode -ne 0) {
    $monitorProbeResult.Output | Write-Host
    throw 'nax build failed for examples/monitor_probe/monitor_probe.n'
}
Copy-Item -LiteralPath $monitorProbeExe -Destination (Join-Path $runDir 'monitor_probe.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $monitorProbeExe, (Get-Item -LiteralPath $monitorProbeExe).Length)

$richEditorExe = Join-Path (Join-Path $Root $OutDir) 'rich_editor.exe'
Write-Host "== link rich-editor example =="
$richEditorResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $richEditorExe, '--verbose',
    '--ldflags', $ldflags, 'examples/rich_editor/native.n'
)
if ($richEditorResult.ExitCode -ne 0) {
    $richEditorResult.Output | Write-Host
    throw 'nax build failed for examples/rich_editor/native.n'
}
Copy-Item -LiteralPath $richEditorExe -Destination (Join-Path $runDir 'rich_editor.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $richEditorExe, (Get-Item -LiteralPath $richEditorExe).Length)

$markdownExe = Join-Path (Join-Path $Root $OutDir) 'markdown.exe'
Write-Host "== link Markdown display example =="
$markdownResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $markdownExe, '--verbose',
    '--ldflags', $ldflags, 'examples/markdown/native.n'
)
if ($markdownResult.ExitCode -ne 0) {
    $markdownResult.Output | Write-Host
    throw 'nax build failed for examples/markdown/native.n'
}
Copy-Item -LiteralPath $markdownExe -Destination (Join-Path $runDir 'markdown.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $markdownExe, (Get-Item -LiteralPath $markdownExe).Length)

$lifecycleExe = Join-Path (Join-Path $Root $OutDir) 'desktop_lifecycle.exe'
Write-Host "== link desktop lifecycle example =="
$lifecycleResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $lifecycleExe, '--verbose',
    '--ldflags', $ldflags, 'examples/desktop_lifecycle/desktop_lifecycle.n'
)
if ($lifecycleResult.ExitCode -ne 0) {
    $lifecycleResult.Output | Write-Host
    throw 'nax build failed for examples/desktop_lifecycle/desktop_lifecycle.n'
}
Copy-Item -LiteralPath $lifecycleExe -Destination (Join-Path $runDir 'desktop_lifecycle.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $lifecycleExe, (Get-Item -LiteralPath $lifecycleExe).Length)

$colorEmojiExe = Join-Path (Join-Path $Root $OutDir) 'color_emoji_windows.exe'
Write-Host "== link Windows color-emoji snapshot example =="
$colorEmojiResult = Invoke-NaxBuild @(
    'build', '--target', 'windows_amd64', '-o', $colorEmojiExe, '--verbose',
    '--ldflags', $ldflags, 'examples/color_emoji_windows/color_emoji_windows.n'
)
if ($colorEmojiResult.ExitCode -ne 0) {
    $colorEmojiResult.Output | Write-Host
    throw 'nax build failed for examples/color_emoji_windows/color_emoji_windows.n'
}
Copy-Item -LiteralPath $colorEmojiExe -Destination (Join-Path $runDir 'color_emoji_windows.exe') -Force
Write-Host ("built {0} ({1} bytes)" -f $colorEmojiExe, (Get-Item -LiteralPath $colorEmojiExe).Length)
