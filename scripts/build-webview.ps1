<#
.SYNOPSIS
    Build the Windows WebView2 backend and its smoke example.

.DESCRIPTION
    WebView2Loader.dll is loaded at runtime, so the backend does not need an
    import library at build time.  This script fetches the pinned
    Microsoft.Web.WebView2 NuGet package when it is absent, compiles
    webview/win32.c with Zig's clang driver, links it through Nax's internal
    COFF/PE linker, and copies the loader DLL next to the executable.

    If the pinned package or a required Windows SDK import library cannot be
    obtained, the script fails closed with an actionable diagnostic.  It never
    claims that the runtime tested successfully.
#>
param(
    [string]$NaxSrc,
    [string]$OutDir = 'build-win',
    [string]$WebView2Version = '1.0.4370.26'
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $Root

if (-not $NaxSrc) {
    $NaxSrc = if ($env:NAX_SRC) { $env:NAX_SRC } else { Join-Path $Root '.toolchain\nax-src' }
}
$nax = Join-Path $NaxSrc 'build-release\nax.exe'
if (-not (Test-Path -LiteralPath $nax)) {
    throw "Nax compiler not found at $nax. Run scripts/bootstrap-nax.ps1 first."
}
$runtime = Join-Path $NaxSrc 'lib\windows_amd64\libruntime.a'
if (-not (Test-Path -LiteralPath $runtime)) {
    throw "Nax Windows runtime not found at $runtime. Run scripts/bootstrap-nax.ps1 first."
}

function Resolve-Zig {
    if ($env:ZIG -and (Test-Path -LiteralPath $env:ZIG)) { return (Resolve-Path -LiteralPath $env:ZIG).Path }
    $candidates = @(
        (Join-Path $Root '.toolchain\zigwheel\zig-x86_64-windows-0.14.1\zig.exe'),
        (Join-Path $Root '.toolchain\zigwheel\ziglang\zig.exe'),
        (Join-Path $Root '.toolchain\zig\zig.exe')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) { return (Resolve-Path -LiteralPath $candidate).Path }
    }
    $zigRoot = Join-Path $Root '.toolchain\zig'
    if (Test-Path -LiteralPath $zigRoot) {
        $found = Get-ChildItem -Path $zigRoot -Recurse -Filter zig.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    $command = Get-Command zig -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    throw 'Zig was not found. Run scripts/bootstrap-nax.ps1 or set ZIG to zig.exe.'
}

function Find-SdkUmLib([string]$name) {
    $roots = @()
    if ($env:ProgramFiles) { $roots += Join-Path $env:ProgramFiles 'Windows Kits\10\Lib' }
    $x86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if ($x86) { $roots += Join-Path $x86 'Windows Kits\10\Lib' }
    $found = @()
    foreach ($root in $roots) {
        if (Test-Path -LiteralPath $root) {
            $found += Get-ChildItem -Path $root -Directory |
                ForEach-Object { Join-Path $_.FullName "um\x64\$name" } |
                Where-Object { Test-Path -LiteralPath $_ }
        }
    }
    if ($found.Count -eq 0) { return $null }
    return ($found | Sort-Object -Descending | Select-Object -First 1)
}

$zig = Resolve-Zig
$env:NAX_ROOT = (Resolve-Path -LiteralPath $NaxSrc).Path
$msys = 'C:\msys64\ucrt64\bin'
if (Test-Path -LiteralPath $msys) { $env:PATH = "$msys;$env:PATH" }
$env:PATH = "$(Split-Path $zig);$env:PATH"

# ---- Pinned WebView2 SDK from NuGet -------------------------------------
$pinnedHash = '1C0DACAC84B70109B3FD42F90C53A0BA942ABC3A87590D7A4E0CCD86E4A06CF4'
$pkgRoot = Join-Path $Root '.toolchain\webview2'
$pkgDir = Join-Path $pkgRoot 'pkg4370'
$nupkg = Join-Path $pkgRoot "Microsoft.Web.WebView2.$WebView2Version.nupkg"
$header = Join-Path $pkgDir 'build\native\include\WebView2.h'
New-Item -ItemType Directory -Force -Path $pkgRoot | Out-Null
if (-not (Test-Path -LiteralPath $header)) {
    if (-not (Test-Path -LiteralPath $nupkg)) {
        $url = "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/$WebView2Version"
        Write-Host "== downloading $url =="
        try {
            Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $nupkg -TimeoutSec 120
        } catch {
            throw "could not download Microsoft.Web.WebView2 $WebView2Version from NuGet: $($_.Exception.Message)"
        }
    }
    $actualHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $nupkg).Hash
    if ($actualHash -ne $pinnedHash) {
        throw "WebView2 NuGet SHA-256 mismatch: expected $pinnedHash, got $actualHash"
    }
    $zip = Join-Path $pkgRoot "Microsoft.Web.WebView2.$WebView2Version.zip"
    Copy-Item -LiteralPath $nupkg -Destination $zip -Force
    New-Item -ItemType Directory -Force -Path $pkgDir | Out-Null
    Expand-Archive -LiteralPath $zip -DestinationPath $pkgDir -Force
}
$include = Join-Path $pkgDir 'build\native\include'
$loader = Join-Path $pkgDir 'build\native\x64\WebView2Loader.dll'
if (-not (Test-Path -LiteralPath (Join-Path $include 'WebView2.h'))) {
    throw "WebView2 SDK header is missing under $include"
}
if (-not (Test-Path -LiteralPath $loader)) {
    throw "WebView2Loader.dll is missing under $pkgDir\build\native\x64"
}

# The SDK header includes EventToken.h, which the pinned Zig/MinGW header set
# does not ship.  Reuse MSYS2 UCRT64's copy through a narrow shim directory so
# the rest of the MinGW headers stay untouched.
$shimDir = Join-Path $pkgRoot 'include-shim'
New-Item -ItemType Directory -Force -Path $shimDir | Out-Null
$eventToken = $null
$candidates = @()
if ($env:NAXUI_EVENTTOKEN_H) { $candidates += $env:NAXUI_EVENTTOKEN_H }
$candidates += @(
    'C:\msys64\ucrt64\include\eventtoken.h',
    'C:\msys64\mingw64\include\eventtoken.h'
)
foreach ($candidate in $candidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate)) { $eventToken = $candidate; break }
}
if (-not $eventToken) {
    throw 'EventToken.h was not found. Install MSYS2 UCRT64 headers or set NAXUI_EVENTTOKEN_H to a Windows SDK EventToken.h.'
}
Copy-Item -LiteralPath $eventToken -Destination (Join-Path $shimDir 'EventToken.h') -Force

# ---- Windows SDK x64 import library for CoInitializeEx/CoTaskMemFree -----
$sdkDir = Join-Path $Root '.toolchain\sdk'
New-Item -ItemType Directory -Force -Path $sdkDir | Out-Null
$ole32 = Find-SdkUmLib 'Ole32.Lib'
if (-not $ole32) {
    throw 'Ole32.Lib was not found in the installed Windows SDK x64 um libraries. Install the Windows 10/11 SDK.'
}
Copy-Item -LiteralPath $ole32 -Destination (Join-Path $sdkDir 'ole32.lib') -Force

# ---- Compile and link ----------------------------------------------------
$objDir = Join-Path $Root 'webview\lib'
New-Item -ItemType Directory -Force -Path $objDir | Out-Null
$obj = Join-Path $objDir 'win32.obj'
Write-Host "== zig cc webview/win32.c =="
& $zig cc -target x86_64-windows-gnu -O2 -c `
    -I $shimDir -I $include webview/win32.c -o $obj
if ($LASTEXITCODE -ne 0) { throw 'zig failed to compile webview/win32.c' }

New-Item -ItemType Directory -Force -Path (Join-Path $Root $OutDir) | Out-Null
$exe = Join-Path (Join-Path $Root $OutDir) 'webview_smoke.exe'
$ldflags = 'webview/lib/win32.obj .toolchain/sdk/ole32.lib'
Write-Host '== link webview_smoke =='
& $nax build --target windows_amd64 -o $exe --ldflags $ldflags examples/webview_smoke/webview_smoke.n
if ($LASTEXITCODE -ne 0) { throw 'nax build failed for examples/webview_smoke/webview_smoke.n' }
if (-not (Test-Path -LiteralPath $exe)) { throw "nax build did not produce $exe" }

Copy-Item -LiteralPath $loader -Destination (Join-Path (Join-Path $Root $OutDir) 'WebView2Loader.dll') -Force
Write-Host "built $exe ($((Get-Item -LiteralPath $exe).Length) bytes)"
Write-Host "copied WebView2Loader.dll next to $exe"
