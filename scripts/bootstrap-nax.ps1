<#
.SYNOPSIS
    Build the pinned Nax compiler and Windows runtime from source.

.DESCRIPTION
    Reproduces the Windows half of the Nax toolchain:

      1. reuse a checkout at the pinned commit, a checksum-verified tarball,
         or a shallow clone of the weekly tag;
      2. build lib/windows_amd64/libruntime.a with Zig's clang driver;
      3. build build-release/nax.exe with the MSYS2 UCRT64 GCC toolchain.

    The compiler is a native Windows PE binary; MSYS2 is only the build shell
    and the providers of the runtime DLLs nax.exe itself links against. No
    WSL, Linux runner, or Linux cross-compiled artifact is used.
#>
param(
    [string]$NaxSrc,
    [string]$ToolchainDir,
    [switch]$InstallZig,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $Root

$NaxTag = 'weekly.2026.49'
$NaxCommit = 'ec02d4607d78cb9099b9c92d40aa69c2ace251dc'
$NaxTarballSha256 = '14b10b92f134ef87df7f8e6fc03fee5f10a62ea046e17186e4a37350b1a56787'
$NaxTarballUrl = "https://codeload.github.com/naxlang/nax/tar.gz/refs/tags/$NaxTag"
$NaxGitUrl = 'https://github.com/naxlang/nax.git'
$ZigVersion = '0.14.1'
$ZigWindowsSha256 = '554f5378228923ffd558eac35e21af020c73789d87afeabf4bfd16f2e6feed2c'
$ZigWindowsUrl = "https://ziglang.org/download/$ZigVersion/zig-x86_64-windows-$ZigVersion.zip"

if (-not $ToolchainDir) {
    $ToolchainDir = if ($env:NAX_TOOLCHAIN_DIR) { $env:NAX_TOOLCHAIN_DIR } else { Join-Path $Root '.toolchain' }
}
New-Item -ItemType Directory -Force -Path $ToolchainDir | Out-Null
if (-not $NaxSrc) { $NaxSrc = Join-Path $ToolchainDir 'nax-src' }
$NaxSrc = [System.IO.Path]::GetFullPath($NaxSrc)
$ToolchainDir = [System.IO.Path]::GetFullPath($ToolchainDir)

function Download([string]$Url, [string]$Out) {
    Write-Host "downloading $Url"
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        & $curl.Source -fL --ssl-no-revoke --retry 5 --retry-delay 3 --connect-timeout 25 -o $Out $Url
        if ($LASTEXITCODE -ne 0) { throw "curl failed for $Url" }
    } else {
        Invoke-WebRequest -Uri $Url -OutFile $Out -UseBasicParsing
    }
}

function Assert-Sha256([string]$Path, [string]$Expected) {
    $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $Expected.ToLowerInvariant()) {
        throw "SHA-256 mismatch for $Path`: expected $Expected, got $actual"
    }
    Write-Host "verified SHA-256 $actual"
}

function Get-NaxSource {
    if (-not $Force -and (Test-Path (Join-Path $NaxSrc '.git'))) {
        $head = (& git -C $NaxSrc rev-parse HEAD 2>$null)
        if ($LASTEXITCODE -eq 0 -and $head.Trim() -eq $NaxCommit) {
            Write-Host "reusing Nax source at $NaxSrc ($NaxCommit)"
            return $NaxSrc
        }
    }

    $tarball = Join-Path $ToolchainDir "nax-$NaxTag.tar.gz"
    if (-not $Force -and (Test-Path $tarball)) {
        $actual = (Get-FileHash -LiteralPath $tarball -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -eq $NaxTarballSha256) {
            Write-Host "reusing checksum-verified tarball $tarball"
            return (Reset-ExtractedSource $tarball)
        }
        Write-Host "ignoring tarball with unexpected SHA-256 $actual"
    }

    if ($Force -and (Test-Path $NaxSrc)) {
        Remove-Item -LiteralPath $NaxSrc -Recurse -Force
    }
    if (-not (Test-Path $NaxSrc)) {
        Write-Host "cloning Nax $NaxTag ($NaxCommit) into $NaxSrc"
        & git clone --depth 1 --branch $NaxTag $NaxGitUrl $NaxSrc
        if ($LASTEXITCODE -ne 0) { throw "git clone failed for $NaxGitUrl" }
    }
    $head = (& git -C $NaxSrc rev-parse HEAD).Trim()
    if ($head -ne $NaxCommit) {
        throw "Nax checkout is $head but the pin is $NaxCommit"
    }
    Write-Host "Nax source pinned at $head"
    return $NaxSrc
}

function Reset-ExtractedSource([string]$Tarball) {
    $staging = Join-Path $ToolchainDir 'nax-extract'
    if (Test-Path $staging) { Remove-Item -LiteralPath $staging -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $staging | Out-Null
    & tar.exe -xzf $Tarball -C $staging
    if ($LASTEXITCODE -ne 0) { throw "tar failed for $Tarball" }
    $inner = Get-ChildItem -Path $staging -Directory | Select-Object -First 1
    if (-not $inner) { throw "tarball did not contain a source directory" }
    if (Test-Path $NaxSrc) { Remove-Item -LiteralPath $NaxSrc -Recurse -Force }
    Move-Item -LiteralPath $inner.FullName -Destination $NaxSrc
    Write-Host "extracted $Tarball to $NaxSrc"
    return $NaxSrc
}

function Repair-NaxGcBitsSize {
    # Mirrors scripts/patches/nax-gc-bits-size.patch. Fresh tarball checkouts
    # do not include git metadata, so Windows applies the one-line fix here.
    $typeC = Join-Path $NaxSrc 'utils\type.c'
    $source = [System.IO.File]::ReadAllText($typeC, [System.Text.Encoding]::UTF8)
    $fixed = '    gc_bits_size = align_up(gc_bits_size, 8) / 8;'
    if ($source.Contains($fixed)) {
        Write-Host 'Nax GC bitmap sizing fix already applied'
        return
    }

    $broken = '    gc_bits_size = align_up(gc_bits_size, ptr_size);'
    if (([regex]::Matches($source, [regex]::Escape($broken))).Count -ne 1) {
        throw "could not apply the Nax GC bitmap sizing fix to $typeC"
    }

    $source = $source.Replace($broken, $fixed)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($typeC, $source, $utf8)
    Write-Host 'patched Nax GC bitmap sizing'
}

function Resolve-Zig {
    $candidates = @($env:ZIG, (Join-Path $ToolchainDir 'zigwheel\ziglang\zig.exe'), (Join-Path $ToolchainDir 'zig\zig.exe'))
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path $candidate)) { return (Resolve-Path $candidate).Path }
    }
    $command = Get-Command zig -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    if (-not $InstallZig) {
        throw 'Zig 0.14.1 was not found. Re-run with -InstallZig or install it separately.'
    }
    $zip = Join-Path $ToolchainDir "zig-$ZigVersion-windows.zip"
    if (-not (Test-Path $zip)) { Download $ZigWindowsUrl $zip }
    Assert-Sha256 $zip $ZigWindowsSha256
    $dest = Join-Path $ToolchainDir 'zig'
    if (Test-Path $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    Expand-Archive -LiteralPath $zip -DestinationPath $dest -Force
    $inner = Get-ChildItem -Path $dest -Directory | Select-Object -First 1
    if (-not $inner) { throw 'Zig archive did not contain a directory' }
    $found = Get-ChildItem -Path $inner.FullName -Recurse -Filter zig.exe | Select-Object -First 1
    if (-not $found) { throw 'zig.exe was not found in the archive' }
    return $found.FullName
}

$NaxSrc = Get-NaxSource
Repair-NaxGcBitsSize

$zig = Resolve-Zig
$gcc = Get-Command gcc -ErrorAction SilentlyContinue
$msys = if ($gcc) { Split-Path $gcc.Source } elseif (Test-Path 'C:\msys64\ucrt64\bin') { 'C:\msys64\ucrt64\bin' } else { $null }
if (-not $msys) {
    throw 'MSYS2 UCRT64 was not found at C:\msys64\ucrt64\bin. Install it with: winget install MSYS2.MSYS2'
}
$env:PATH = "$(Split-Path $zig);$msys;$env:PATH"
$env:ZIG_GLOBAL_CACHE_DIR = Join-Path $ToolchainDir 'zig-cache-global'
$env:ZIG_LOCAL_CACHE_DIR = Join-Path $ToolchainDir 'zig-cache-local'
$env:NAX_ROOT = $NaxSrc

Write-Host "== toolchain =="
& $zig version
& gcc --version | Select-Object -First 1
& cmake --version | Select-Object -First 1
& ninja --version

$toolchainFile = Join-Path $NaxSrc 'cmake\windows-amd64-toolchain.cmake'
if (-not (Test-Path $toolchainFile)) { throw "missing $toolchainFile" }
Push-Location $NaxSrc
try {
    Write-Host '== configure runtime =='
    & cmake -S runtime -B build-runtime -G Ninja `
        -DCMAKE_BUILD_TYPE=Release `
        -DCMAKE_TOOLCHAIN_FILE="$($toolchainFile -replace '\\', '/')" `
        -DCMAKE_SYSTEM_PROCESSOR=amd64
    if ($LASTEXITCODE -ne 0) { throw 'cmake configure failed for the runtime' }

    Write-Host '== build runtime =='
    & cmake --build build-runtime --target runtime --parallel 2
    if ($LASTEXITCODE -ne 0) { throw 'runtime build failed' }
    $runtime = Join-Path $NaxSrc 'lib\windows_amd64\libruntime.a'
    if (-not (Test-Path $runtime)) { throw "runtime artifact missing: $runtime" }

    Write-Host '== configure compiler =='
    & cmake -S . -B build-release -G Ninja `
        -DCMAKE_BUILD_TYPE=Release `
        -DCMAKE_SYSTEM_PROCESSOR=amd64 `
        -DBUILD_TESTING=OFF `
        -DNAX_BUILD_NLS=OFF `
        -DNAX_BUILD_NPKG=OFF
    if ($LASTEXITCODE -ne 0) { throw 'cmake configure failed for the compiler' }

    Write-Host '== build compiler =='
    & cmake --build build-release --target nax --parallel 2
    if ($LASTEXITCODE -ne 0) { throw 'compiler build failed' }
} finally {
    Pop-Location
}

$nax = Join-Path $NaxSrc 'build-release\nax.exe'
if (-not (Test-Path $nax)) { throw "nax.exe was not produced at $nax" }
Write-Host '== nax version =='
& $nax --version
if ($LASTEXITCODE -ne 0) { throw 'nax.exe did not start; check that C:\msys64\ucrt64\bin is on PATH' }
Write-Host "pinned Nax $NaxTag is ready at $nax"
