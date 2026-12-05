#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Exercise the Windows signtool hook with a reproducible self-signed certificate.

.DESCRIPTION
    Creates a temporary code-signing certificate, trusts its public certificate
    in CurrentUser\TrustedPublisher, signs a packaged Windows artifact with RFC
    3161 timestamping, verifies the Authenticode signature and timestamp, and
    checks that a missing-certificate, NAXUI_REQUIRE_SIGNING=1 run produces no
    zip.

    The test requires Windows, signtool.exe, access to an RFC 3161 timestamp
    service, and an existing build-win/native_counter.exe when -SkipBuild is
    used.
#>
param(
    [switch]$SkipBuild,
    [string]$TimestampUrl = 'http://timestamp.digicert.com'
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$PackageScript = Join-Path $PSScriptRoot 'package-native.ps1'
Set-Location $Root

if ($env:OS -ne 'Windows_NT' -and -not $IsWindows) {
    throw "this self-signed signtool test requires Windows; current host is '$(hostname)'"
}

$signtool = Get-Command signtool.exe -ErrorAction SilentlyContinue
if (-not $signtool) {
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
        $signtool = Get-ChildItem -LiteralPath $kitsRoot -Recurse -Filter signtool.exe |
            Where-Object { $_.FullName -match '\\x64\\' } |
            Sort-Object FullName -Descending |
            Select-Object -First 1
        if ($signtool) { break }
    }
}
if (-not $signtool) {
    throw 'signtool.exe was not found; install the Windows SDK or set NAXUI_WINDOWS_SIGNTOOL.'
}
$signtoolPath = if ($signtool -is [System.Management.Automation.ApplicationInfo]) {
    $signtool.Source
} else {
    $signtool.FullName
}

$builtBinary = Join-Path $Root 'build-win/native_counter.exe'
if ($SkipBuild -and -not (Test-Path -LiteralPath $builtBinary)) {
    throw "-SkipBuild was requested but $builtBinary is missing."
}

$envNames = @(
    'NAXUI_REQUIRE_SIGNING',
    'NAXUI_WINDOWS_SIGNING_CERT',
    'NAXUI_WINDOWS_SIGNING_PASSWORD',
    'NAXUI_WINDOWS_SIGNING_TIMESTAMP_URL',
    'NAXUI_WINDOWS_SIGNTOOL',
    'NAXUI_PACKAGE_SKIP_BUILD'
)
$savedEnv = @{}
foreach ($name in $envNames) {
    $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}

$testId = [Guid]::NewGuid().ToString('N')
$testRoot = Join-Path $Root "dist/signing-test/$testId"
$signedArtifactDir = "dist/signing-test/$testId/signed"
$failureArtifactDir = "dist/signing-test/$testId/missing-cert"
$signedArtifactRoot = Join-Path $Root $signedArtifactDir
$failureArtifactRoot = Join-Path $Root $failureArtifactDir
$certificate = $null
$thumbprint = $null

function Assert-NoZip([string]$Directory, [string]$Label) {
    if (-not (Test-Path -LiteralPath $Directory)) { return }
    $zips = @(Get-ChildItem -LiteralPath $Directory -Recurse -File -Filter '*.zip' -ErrorAction SilentlyContinue)
    if ($zips.Count -ne 0) {
        throw "$Label left a zip artifact behind: $($zips.FullName -join ', ')"
    }
}

try {
    New-Item -ItemType Directory -Force -Path $testRoot | Out-Null

    Write-Host 'windows-signing-self-test: creating temporary self-signed certificate'
    [byte[]]$passwordBytes = 1..32 | ForEach-Object { Get-Random -Minimum 0 -Maximum 256 }
    $pfxPassword = [Convert]::ToBase64String($passwordBytes)
    $securePassword = ConvertTo-SecureString -String $pfxPassword -AsPlainText -Force
    $pfxPath = Join-Path $testRoot 'naxui-self-signed.pfx'
    $cerPath = Join-Path $testRoot 'naxui-self-signed.cer'

    $certificate = New-SelfSignedCertificate `
        -Subject 'CN=NaxUI Packaging Test' `
        -Type CodeSigningCert `
        -CertStoreLocation 'Cert:\CurrentUser\My' `
        -KeyExportPolicy Exportable `
        -KeyAlgorithm RSA `
        -KeyLength 2048 `
        -HashAlgorithm SHA256 `
        -NotAfter (Get-Date).AddDays(2)
    $thumbprint = $certificate.Thumbprint

    Export-PfxCertificate -Cert $certificate -FilePath $pfxPath -Password $securePassword | Out-Null
    Export-Certificate -Cert $certificate -FilePath $cerPath | Out-Null
    Write-Host 'windows-signing-self-test: trusting certificate in CurrentUser\TrustedPublisher'
    $publisherStore = [System.Security.Cryptography.X509Certificates.X509Store]::new('TrustedPublisher', 'CurrentUser')
    try {
        $publisherStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        $publisherStore.Add(
            [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($cerPath)
        )
    } finally {
        $publisherStore.Close()
    }

    $env:NAXUI_REQUIRE_SIGNING = '1'
    $env:NAXUI_WINDOWS_SIGNING_CERT = $pfxPath
    $env:NAXUI_WINDOWS_SIGNING_PASSWORD = $pfxPassword
    $env:NAXUI_WINDOWS_SIGNING_TIMESTAMP_URL = $TimestampUrl
    $env:NAXUI_WINDOWS_SIGNTOOL = $signtoolPath
    $env:NAXUI_PACKAGE_SKIP_BUILD = if ($SkipBuild) { '1' } else { '0' }

    Write-Host 'windows-signing-self-test: packaging with signtool and RFC3161 timestamping'
    & $PackageScript -ArtifactDir $signedArtifactDir -Configuration Release
    Write-Host 'windows-signing-self-test: package completed'

    $zips = @(Get-ChildItem -LiteralPath $signedArtifactRoot -File -Filter 'naxui-native-*-windows-x86_64.zip')
    if ($zips.Count -ne 1) {
        throw "expected one signed zip, found $($zips.Count) in $signedArtifactRoot"
    }
    $zip = $zips[0]
    $checksumPath = "$($zip.FullName).sha256"
    if (-not (Test-Path -LiteralPath $checksumPath)) {
        throw "missing checksum file $checksumPath"
    }

    $checksumParts = ((Get-Content -LiteralPath $checksumPath -Raw).Trim() -split '\s+')
    $actualHash = (Get-FileHash -LiteralPath $zip.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($checksumParts.Count -ne 2 -or $checksumParts[0] -ne $actualHash) {
        throw 'signed zip checksum verification failed'
    }

    $extractRoot = Join-Path $testRoot 'extract'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zip.FullName, $extractRoot)
    $top = Get-ChildItem -LiteralPath $extractRoot -Directory | Select-Object -First 1
    if (-not $top) { throw 'signed zip has no top-level directory' }
    $extractedBinary = Join-Path $top.FullName 'naxui-native.exe'
    $buildInfo = Get-Content -LiteralPath (Join-Path $top.FullName 'BUILD_INFO') -Raw
    if (-not $buildInfo.Contains('signing: signed (signtool verify passed; RFC3161 timestamped via ')) {
        throw "BUILD_INFO does not record a timestamped signtool signature: $buildInfo"
    }

    $signature = Get-AuthenticodeSignature -LiteralPath $extractedBinary
    if ($signature.Status -ne 'Valid') {
        throw "Authenticode status is $($signature.Status), expected Valid"
    }
    if ($null -eq $signature.TimeStamperCertificate) {
        throw 'Authenticode signature has no timestamp countersignature'
    }
    if ($signature.SignerCertificate.Subject -notlike '*NaxUI Packaging Test*') {
        throw "unexpected signer certificate: $($signature.SignerCertificate.Subject)"
    }

    Remove-Item Env:\NAXUI_WINDOWS_SIGNING_CERT -ErrorAction SilentlyContinue
    Remove-Item Env:\NAXUI_WINDOWS_SIGNING_PASSWORD -ErrorAction SilentlyContinue
    $env:NAXUI_PACKAGE_SKIP_BUILD = '1'

    $failedAsExpected = $false
    $failureMessage = ''
    try {
        & $PackageScript -ArtifactDir $failureArtifactDir -Configuration Release
    } catch {
        $failedAsExpected = $true
        $failureMessage = $_.Exception.Message
    }
    if (-not $failedAsExpected) {
        throw 'NAXUI_REQUIRE_SIGNING=1 without NAXUI_WINDOWS_SIGNING_CERT unexpectedly succeeded'
    }
    if ($failureMessage -notmatch 'NAXUI_WINDOWS_SIGNING_CERT') {
        throw "missing-certificate failure did not name NAXUI_WINDOWS_SIGNING_CERT: $failureMessage"
    }
    Assert-NoZip $failureArtifactRoot 'missing-certificate run'

    Write-Host "windows-signing-self-test: signed $($zip.Name)"
    Write-Host "windows-signing-self-test: Authenticode Valid with timestamp $($signature.TimeStamperCertificate.Subject)"
    Write-Host 'windows-signing-self-test: missing certificate failed closed and produced no zip'
} finally {
    foreach ($name in $envNames) {
        if ([string]::IsNullOrEmpty($savedEnv[$name])) {
            Remove-Item -LiteralPath "Env:\$name" -ErrorAction SilentlyContinue
        } else {
            Set-Item -LiteralPath "Env:\$name" -Value $savedEnv[$name]
        }
    }
    if ($thumbprint) {
        foreach ($store in @('Cert:\CurrentUser\My', 'Cert:\CurrentUser\TrustedPublisher', 'Cert:\CurrentUser\Root')) {
            Get-ChildItem -LiteralPath $store -ErrorAction SilentlyContinue |
                Where-Object { $_.Thumbprint -eq $thumbprint } |
                ForEach-Object { Remove-Item -LiteralPath $_.PSPath -Force -ErrorAction SilentlyContinue }
        }
    }
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
