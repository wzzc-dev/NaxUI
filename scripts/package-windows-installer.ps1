<#
.SYNOPSIS
    Build and verify a per-user NSIS installer for the Windows native runtime.

.DESCRIPTION
    Reuses scripts/package-native.ps1 so the installer contains exactly the
    native binary and BUILD_INFO that the zip path produced, including its
    real signtool signing state. The installer itself is signed when
    NAXUI_WINDOWS_SIGNING_CERT is configured; otherwise it is labeled
    unsigned. Silent installation is supported with /S and /D=<dir>.
#>
param(
    [string]$ArtifactDir = 'dist',
    [switch]$SkipNativePackage
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $Root
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$versionMatch = Select-String -LiteralPath (Join-Path $Root 'package.toml') -Pattern '^version = "([^"]+)"$'
if (-not $versionMatch) { throw 'could not read version from package.toml' }
$Version = $versionMatch.Matches[0].Groups[1].Value
$Version4 = if ($Version -match '^\d+\.\d+\.\d+$') { "$Version.0" } else { '0.0.0.0' }

$requireSigningRaw = $env:NAXUI_REQUIRE_SIGNING
if ([string]::IsNullOrWhiteSpace($requireSigningRaw)) {
    $requireSigningRaw = '0'
} else {
    $requireSigningRaw = $requireSigningRaw.Trim().ToLowerInvariant()
}
switch ($requireSigningRaw) {
    { $_ -in @('0', 'false', 'no') } { $RequireSigning = $false }
    { $_ -in @('1', 'true', 'yes') } { $RequireSigning = $true }
    default { throw "NAXUI_REQUIRE_SIGNING must be 0 or 1; got '$requireSigningRaw'" }
}

$artifactRoot = [System.IO.Path]::GetFullPath((Join-Path $Root $ArtifactDir))
$InstallInfoPath = Join-Path $artifactRoot "naxui-$Version-windows-x86_64-setup.INFO"
$InstallerPath = Join-Path $artifactRoot "naxui-$Version-windows-x86_64-setup.exe"
$ChecksumPath = "$InstallerPath.sha256"
$IconPath = Join-Path $Root 'packaging/icons/naxui.ico'
$NsiPath = Join-Path $Root 'packaging/windows-installer.nsi'

function Write-Utf8([string]$Path, [string]$Text) {
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
}

function Resolve-MakeNsis([string]$Configured) {
    if ($Configured) {
        if (Test-Path -LiteralPath $Configured) {
            return (Resolve-Path -LiteralPath $Configured).Path
        }
        $command = Get-Command $Configured -ErrorAction SilentlyContinue
        if ($command) { return $command.Source }
        throw "configured makensis was not found: $Configured"
    }
    foreach ($name in @('makensis.exe', 'makensis')) {
        $command = Get-Command $name -ErrorAction SilentlyContinue
        if ($command) { return $command.Source }
    }
    $candidates = @()
    if ($env:ProgramFiles) {
        $candidates += Join-Path $env:ProgramFiles 'NSIS\makensis.exe'
    }
    $programFilesX86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if ($programFilesX86) {
        $candidates += Join-Path $programFilesX86 'NSIS\makensis.exe'
    }
    $candidates += 'C:\ProgramData\chocolatey\bin\makensis.exe'
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }
    throw 'makensis was not found. Install NSIS (for example: choco install nsis -y) or set NAXUI_MAKENSIS.'
}

function Resolve-SignTool([string]$Configured) {
    if ($Configured) {
        if (Test-Path -LiteralPath $Configured) {
            return (Resolve-Path -LiteralPath $Configured).Path
        }
        $command = Get-Command $Configured -ErrorAction SilentlyContinue
        if ($command) { return $command.Source }
        throw "configured signtool was not found: $Configured"
    }
    $command = Get-Command signtool.exe -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    $kitsRoots = @()
    if ($env:ProgramFiles) {
        $kitsRoots += Join-Path $env:ProgramFiles 'Windows Kits\10\bin'
    }
    $programFilesX86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if ($programFilesX86) {
        $kitsRoots += Join-Path $programFilesX86 'Windows Kits\10\bin'
    }
    foreach ($kitsRoot in $kitsRoots) {
        if (-not (Test-Path -LiteralPath $kitsRoot)) { continue }
        $found = Get-ChildItem -LiteralPath $kitsRoot -Recurse -Filter signtool.exe |
            Where-Object { $_.FullName -match '\\x64\\' } |
            Sort-Object FullName -Descending |
            Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    throw 'signtool.exe was not found; set NAXUI_WINDOWS_SIGNTOOL to its path.'
}

function Sign-Installer([string]$Installer) {
    $certificate = $env:NAXUI_WINDOWS_SIGNING_CERT
    if (-not $certificate) {
        if ($RequireSigning) {
            throw 'NAXUI_REQUIRE_SIGNING=1 but NAXUI_WINDOWS_SIGNING_CERT is not set for the NSIS installer.'
        }
        return 'skipped (NAXUI_WINDOWS_SIGNING_CERT not configured)'
    }
    if (-not (Test-Path -LiteralPath $certificate)) {
        throw "NAXUI_WINDOWS_SIGNING_CERT does not exist: $certificate"
    }
    $certificate = (Resolve-Path -LiteralPath $certificate).Path
    $signTool = Resolve-SignTool $env:NAXUI_WINDOWS_SIGNTOOL
    $timestampUrl = $env:NAXUI_WINDOWS_SIGNING_TIMESTAMP_URL
    if ([string]::IsNullOrWhiteSpace($timestampUrl)) {
        $timestampUrl = 'http://timestamp.digicert.com'
    }
    $arguments = @('sign', '/fd', 'SHA256', '/f', $certificate)
    if ($env:NAXUI_WINDOWS_SIGNING_PASSWORD) {
        $arguments += @('/p', $env:NAXUI_WINDOWS_SIGNING_PASSWORD)
    }
    $arguments += @('/tr', $timestampUrl, '/td', 'SHA256', $Installer)
    & $signTool @arguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'signtool sign failed for the NSIS installer' }
    & $signTool verify /pa /v /tw $Installer | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'signtool verify failed for the NSIS installer' }
    return "signed (signtool verify passed; RFC3161 timestamped via $timestampUrl)"
}

if (Test-Path -LiteralPath $InstallerPath) { Remove-Item -LiteralPath $InstallerPath -Force }
if (Test-Path -LiteralPath $ChecksumPath) { Remove-Item -LiteralPath $ChecksumPath -Force }
if (Test-Path -LiteralPath $InstallInfoPath) { Remove-Item -LiteralPath $InstallInfoPath -Force }

$zipPath = Join-Path $artifactRoot "naxui-native-$Version-windows-x86_64.zip"
if ($SkipNativePackage) {
    if (-not (Test-Path -LiteralPath $zipPath)) {
        throw "SkipNativePackage was requested but $zipPath is missing"
    }
} else {
    & (Join-Path $PSScriptRoot 'package-native.ps1') -ArtifactDir $ArtifactDir
}
if (-not (Test-Path -LiteralPath $zipPath)) {
    throw "native Windows package is missing: $zipPath"
}

$extractRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("naxui-installer-payload-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $extractRoot | Out-Null
try {
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extractRoot)
    $top = Get-ChildItem -LiteralPath $extractRoot -Directory | Select-Object -First 1
    if (-not $top) { throw 'native zip has no top-level directory' }
    Copy-Item -LiteralPath (Join-Path $Root 'LICENSE') -Destination (Join-Path $top.FullName 'LICENSE') -Force
    foreach ($required in @('naxui-native.exe', 'BUILD_INFO', 'README.md', 'DESIGN.md', 'package.toml', 'LICENSE')) {
        $requiredPath = Join-Path $top.FullName $required
        if (-not (Test-Path -LiteralPath $requiredPath)) {
            throw "native zip payload is missing $required"
        }
    }
    $buildInfo = Get-Content -LiteralPath (Join-Path $top.FullName 'BUILD_INFO') -Raw
    $nativeSigning = (($buildInfo -split "`n") | Where-Object { $_ -like 'signing: *' } | Select-Object -First 1)
    if ($nativeSigning -notmatch '^signing: ') {
        throw 'native BUILD_INFO is missing its signing state'
    }
    $nativeSigningState = $nativeSigning.Substring('signing: '.Length)
    if ($env:NAXUI_REQUIRE_SIGNING -in @('1', 'true', 'yes') -and
        $nativeSigningState -notlike 'signed (*') {
        throw "NAXUI_REQUIRE_SIGNING=1 but native zip is not signed: $nativeSigningState"
    }

    $makeNsis = Resolve-MakeNsis $env:NAXUI_MAKENSIS
    if (-not (Test-Path -LiteralPath $IconPath)) { throw "missing installer icon: $IconPath" }
    if (-not (Test-Path -LiteralPath $NsiPath)) { throw "missing NSIS template: $NsiPath" }
    New-Item -ItemType Directory -Force -Path $artifactRoot | Out-Null

    Write-Host "building NSIS installer with $makeNsis"
    & $makeNsis /V2 `
        "/DAPP_VERSION=$Version" `
        "/DAPP_VERSION_4=$Version4" `
        "/DSOURCE_DIR=$($top.FullName)" `
        "/DOUT_FILE=$InstallerPath" `
        "/DICON_FILE=$IconPath" `
        $NsiPath | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'makensis failed' }
    if (-not (Test-Path -LiteralPath $InstallerPath)) {
        throw "makensis completed without producing $InstallerPath"
    }

    $installerSigning = Sign-Installer $InstallerPath
    $hash = (Get-FileHash -LiteralPath $InstallerPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Utf8 $ChecksumPath "$hash  $(Split-Path -Leaf $InstallerPath)`n"
    $info = @(
        'format: 1',
        "version: $Version",
        'platform: windows-x86_64',
        'architecture: x86_64',
        'packaging: nsis-per-user',
        "native_signing: $nativeSigningState",
        "installer_signing: $installerSigning",
        'silent_install: /S with optional /D=<directory>',
        'uninstaller: <install-dir>\Uninstall.exe /S'
    ) -join "`n"
    Write-Utf8 $InstallInfoPath ($info + "`n")

    $checksumParts = ((Get-Content -LiteralPath $ChecksumPath -Raw).Trim() -split '\s+')
    if ($checksumParts.Count -ne 2 -or $checksumParts[0] -ne $hash -or
        $checksumParts[1] -ne (Split-Path -Leaf $InstallerPath)) {
        throw 'installer checksum file is malformed'
    }
    $actualHash = (Get-FileHash -LiteralPath $InstallerPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualHash -ne $checksumParts[0]) { throw 'installer checksum verification failed' }

    Write-Host "wrote $InstallerPath"
    Write-Host "wrote $ChecksumPath"
    Write-Host "wrote $InstallInfoPath"
    Write-Host "native signing: $nativeSigningState"
    Write-Host "installer signing: $installerSigning"
} finally {
    if (Test-Path -LiteralPath $extractRoot) {
        Remove-Item -LiteralPath $extractRoot -Recurse -Force
    }
}
