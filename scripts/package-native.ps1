<#
.SYNOPSIS
    Build and package the native Windows backend as a zip artifact.

.DESCRIPTION
    Produces dist/naxui-native-<version>-windows-x86_64.zip and its
    .sha256 file. The signing step is optional; when configured it uses
    signtool with RFC 3161 timestamping and fails if signing or verification
    does not succeed. BUILD_INFO never labels an unsigned binary as signed.
#>
param(
    [string]$ArtifactDir = 'dist',
    [string]$Configuration = 'Release'
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $Root

$Platform = 'windows-x86_64'
$Backend = 'windows-win32-gdi'
$BinaryName = 'naxui-native.exe'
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

$skipBuildRaw = $env:NAXUI_PACKAGE_SKIP_BUILD
if ([string]::IsNullOrWhiteSpace($skipBuildRaw)) {
    $skipBuildRaw = '0'
} else {
    $skipBuildRaw = $skipBuildRaw.Trim().ToLowerInvariant()
}
switch ($skipBuildRaw) {
    { $_ -in @('0', 'false', 'no') } { $SkipBuild = $false }
    { $_ -in @('1', 'true', 'yes') } { $SkipBuild = $true }
    default { throw "NAXUI_PACKAGE_SKIP_BUILD must be 0 or 1; got '$skipBuildRaw'" }
}

if ($env:NAXUI_PLATFORM -and $env:NAXUI_PLATFORM -ne $Platform) {
    throw "this host produces $Platform artifacts; got NAXUI_PLATFORM=$($env:NAXUI_PLATFORM)"
}

$versionMatch = Select-String -LiteralPath (Join-Path $Root 'package.toml') -Pattern '^version = "([^"]+)"$'
if (-not $versionMatch) { throw 'could not read version from package.toml' }
$Version = $versionMatch.Matches[0].Groups[1].Value

$artifactRoot = [System.IO.Path]::GetFullPath((Join-Path $Root $ArtifactDir))
$Name = "naxui-native-$Version-$Platform"
$Stage = Join-Path $artifactRoot $Name
$ZipPath = Join-Path $artifactRoot "$Name.zip"
$ChecksumPath = "$ZipPath.sha256"

function Write-Utf8([string]$Path, [string]$Text) {
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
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

function Sign-WindowsBinary([string]$Binary) {
    $certificate = $env:NAXUI_WINDOWS_SIGNING_CERT
    if (-not $certificate) {
        if ($RequireSigning) {
            throw 'NAXUI_REQUIRE_SIGNING=1 but NAXUI_WINDOWS_SIGNING_CERT is not set.'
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
    $signArguments = @('sign', '/fd', 'SHA256', '/f', $certificate)
    if ($env:NAXUI_WINDOWS_SIGNING_PASSWORD) {
        $signArguments += @('/p', $env:NAXUI_WINDOWS_SIGNING_PASSWORD)
    }
    $signArguments += @('/tr', $timestampUrl, '/td', 'SHA256')
    $signArguments += $Binary

    & $signTool @signArguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'signtool sign failed' }
    & $signTool verify /pa /v /tw $Binary | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'signtool verify failed' }

    return "signed (signtool verify passed; RFC3161 timestamped via $timestampUrl)"
}

function New-DeterministicZip([string]$SourceDir, [string]$Destination, [string]$RootDirectory) {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if (Test-Path -LiteralPath $Destination) {
        Remove-Item -LiteralPath $Destination -Force
    }
    $files = Get-ChildItem -LiteralPath $SourceDir -Recurse -File | Sort-Object FullName
    $stream = [System.IO.File]::Open($Destination, [System.IO.FileMode]::CreateNew)
    try {
        $archive = [System.IO.Compression.ZipArchive]::new(
            $stream,
            [System.IO.Compression.ZipArchiveMode]::Create,
            $false
        )
        try {
            foreach ($file in $files) {
                $relative = $file.FullName.Substring($SourceDir.Length).TrimStart([char[]]@('\', '/'))
                $entryName = "$RootDirectory/" + $relative.Replace('\', '/')
                $entry = $archive.CreateEntry(
                    $entryName,
                    [System.IO.Compression.CompressionLevel]::Optimal
                )
                $entry.LastWriteTime = [DateTimeOffset]::Parse('2000-01-01T00:00:00Z')
                $sourceStream = $file.OpenRead()
                try {
                    $entryStream = $entry.Open()
                    try {
                        $sourceStream.CopyTo($entryStream)
                    } finally {
                        $entryStream.Dispose()
                    }
                } finally {
                    $sourceStream.Dispose()
                }
            }
        } finally {
            $archive.Dispose()
        }
    } finally {
        $stream.Dispose()
    }
}

function Assert-ZipContents([string]$ZipPath, [string]$RootDirectory) {
    $archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $entries = @{}
        foreach ($entry in $archive.Entries) {
            $entries[$entry.FullName] = $true
        }
        foreach ($fileName in @('BUILD_INFO', 'DESIGN.md', 'README.md', 'package.toml', $BinaryName)) {
            $expected = "$RootDirectory/$fileName"
            if (-not $entries.ContainsKey($expected)) {
                throw "archive is missing $expected"
            }
        }
    } finally {
        $archive.Dispose()
    }
}

if (Test-Path -LiteralPath $Stage) {
    Remove-Item -LiteralPath $Stage -Recurse -Force
}
Remove-Item -LiteralPath $ZipPath -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $ChecksumPath -Force -ErrorAction SilentlyContinue

$builtBinary = Join-Path $Root 'build-win/native_counter.exe'
if ($SkipBuild) {
    if (-not (Test-Path -LiteralPath $builtBinary)) {
        throw "NAXUI_PACKAGE_SKIP_BUILD=1 but built binary is missing: $builtBinary"
    }
    Write-Host "using existing native binary $builtBinary"
} else {
    & (Join-Path $Root 'scripts/build-native.ps1') -OutDir 'build-win' -Configuration $Configuration
    if ($LASTEXITCODE -ne 0) { throw 'native Windows build failed' }
}

New-Item -ItemType Directory -Force -Path $Stage | Out-Null

if (-not (Test-Path -LiteralPath $builtBinary)) {
    throw "missing native Windows binary: $builtBinary"
}
$stagedBinary = Join-Path $Stage $BinaryName
Copy-Item -LiteralPath $builtBinary -Destination $stagedBinary -Force
Copy-Item -LiteralPath (Join-Path $Root 'README.md') -Destination $Stage -Force
Copy-Item -LiteralPath (Join-Path $Root 'DESIGN.md') -Destination $Stage -Force
Copy-Item -LiteralPath (Join-Path $Root 'package.toml') -Destination $Stage -Force

$binaryText = [System.Text.Encoding]::ASCII.GetString(
    [System.IO.File]::ReadAllBytes($stagedBinary)
)
if (-not $binaryText.Contains($Backend)) {
    throw "packaged binary does not contain backend marker $Backend"
}

$signingState = Sign-WindowsBinary $stagedBinary
$buildInfo = @(
    'format: 1',
    "version: $Version",
    "platform: $Platform",
    "backend: $Backend",
    "binary: $BinaryName",
    "signing: $signingState"
) -join "`n"
Write-Utf8 (Join-Path $Stage 'BUILD_INFO') ($buildInfo + "`n")

New-DeterministicZip $Stage $ZipPath $Name
Assert-ZipContents $ZipPath $Name

$hash = (Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Utf8 $ChecksumPath "$hash  $Name.zip`n"

$checksumParts = ((Get-Content -LiteralPath $ChecksumPath -Raw).Trim() -split '\s+')
if ($checksumParts.Count -ne 2 -or $checksumParts[0] -ne $hash -or $checksumParts[1] -ne "$Name.zip") {
    throw 'checksum file is malformed'
}
$actualHash = (Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actualHash -ne $checksumParts[0]) {
    throw 'checksum verification failed'
}

Remove-Item -LiteralPath $Stage -Recurse -Force

Write-Host "wrote $ZipPath"
Write-Host "wrote $ChecksumPath"
Write-Host "signing: $signingState"
