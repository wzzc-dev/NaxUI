#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Exercise the Windows signtool hook with a reproducible self-signed certificate.

.DESCRIPTION
    Creates a temporary code-signing certificate, attempts to trust its public
    certificate in LocalMachine\Root via a bounded certutil invocation, and then
    signs a copy of the built binary with signtool using RFC 3161 timestamping.
    When the machine Root import works and signtool verification succeeds, the
    test also packages and verifies the zip end to end. When the runner cannot
    establish noninteractive Root trust, the test records that exact blocker,
    verifies the direct signature structure and timestamp, and confirms that
    package-native.ps1 remains fail-closed and produces no zip.

    In both cases a missing-certificate, NAXUI_REQUIRE_SIGNING=1 run must fail
    closed and leave no zip. The test requires Windows, signtool.exe, access to
    an RFC 3161 timestamp service, and an existing build-win/native_counter.exe
    when -SkipBuild is used. certutil.exe is used only for a bounded Root-trust
    attempt when available.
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

$certutil = Get-Command certutil.exe -ErrorAction SilentlyContinue
$certutilPath = if ($certutil -is [System.Management.Automation.ApplicationInfo]) {
    $certutil.Source
} elseif ($certutil) {
    $certutil.FullName
} else {
    $null
}

$builtBinary = Join-Path $Root 'build-win/native_counter.exe'
if (-not $SkipBuild -and -not (Test-Path -LiteralPath $builtBinary)) {
    & (Join-Path $PSScriptRoot 'build-native.ps1') -OutDir 'build-win' -Configuration Release
    if ($LASTEXITCODE -ne 0) { throw 'native Windows build failed' }
}
if (-not (Test-Path -LiteralPath $builtBinary)) {
    throw "missing native Windows binary: $builtBinary"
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
$untrustedArtifactDir = "dist/signing-test/$testId/untrusted-cert"
$failureArtifactDir = "dist/signing-test/$testId/missing-cert"
$signedArtifactRoot = Join-Path $Root $signedArtifactDir
$untrustedArtifactRoot = Join-Path $Root $untrustedArtifactDir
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

function Try-TrustMachineRoot([string]$CertificatePath, [string]$LogRoot) {
    if (-not $certutilPath) {
        return [pscustomobject]@{
            Attempted = $false
            Succeeded = $false
            Detail = 'certutil.exe not found; machine Root import skipped'
        }
    }

    $stdoutPath = Join-Path $LogRoot 'certutil-root.stdout.txt'
    $stderrPath = Join-Path $LogRoot 'certutil-root.stderr.txt'
    Write-Host 'windows-signing-self-test: attempting machine Root trust via certutil (20s bound)'
    try {
        $process = Start-Process -FilePath $certutilPath `
            -ArgumentList @('-f', '-addstore', 'Root', $CertificatePath) `
            -NoNewWindow -PassThru `
            -RedirectStandardOutput $stdoutPath `
            -RedirectStandardError $stderrPath
    } catch {
        return [pscustomobject]@{
            Attempted = $true
            Succeeded = $false
            Detail = "certutil failed to start: $($_.Exception.Message)"
        }
    }

    $timedOut = $false
    if (-not $process.HasExited) {
        try {
            Wait-Process -Id $process.Id -Timeout 20 -ErrorAction Stop
        } catch {
            $timedOut = $true
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            try {
                Wait-Process -Id $process.Id -Timeout 5 -ErrorAction Stop
            } catch {
            }
        }
    }

    $process.Refresh()
    $stdout = if (Test-Path -LiteralPath $stdoutPath) {
        Get-Content -LiteralPath $stdoutPath -Raw
    } else {
        ''
    }
    $stderr = if (Test-Path -LiteralPath $stderrPath) {
        Get-Content -LiteralPath $stderrPath -Raw
    } else {
        ''
    }
    $output = (($stdout + "`n" + $stderr).Trim())
    if ($timedOut) {
        $detail = "certutil blocked for 20s (noninteractive Root trust prompt suspected); process terminated. $output"
        return [pscustomobject]@{ Attempted = $true; Succeeded = $false; Detail = $detail.Trim() }
    }

    $exitCode = $process.ExitCode
    if ($exitCode -eq 0) {
        $detail = "certutil added the temporary certificate to LocalMachine\Root. $output"
        return [pscustomobject]@{ Attempted = $true; Succeeded = $true; Detail = $detail.Trim() }
    }
    $detail = "certutil exited $exitCode. $output"
    return [pscustomobject]@{ Attempted = $true; Succeeded = $false; Detail = $detail.Trim() }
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

    $rootTrust = Try-TrustMachineRoot -CertificatePath $cerPath -LogRoot $testRoot
    Write-Host "windows-signing-self-test: machine Root trust: $($rootTrust.Detail)"

    $directSignedBinary = Join-Path $testRoot 'naxui-self-signed-signed.exe'
    Copy-Item -LiteralPath $builtBinary -Destination $directSignedBinary -Force
    $directSignArguments = @('sign', '/fd', 'SHA256', '/f', $pfxPath)
    if (-not [string]::IsNullOrEmpty($pfxPassword)) {
        $directSignArguments += @('/p', $pfxPassword)
    }
    $directSignArguments += @('/tr', $TimestampUrl, '/td', 'SHA256', $directSignedBinary)

    Write-Host 'windows-signing-self-test: signing and RFC3161 timestamping a self-signed test binary'
    & $signtoolPath @directSignArguments | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw 'signtool sign failed for the self-signed test binary'
    }

    $directVerifyOutput = @(& $signtoolPath verify /pa /v /tw $directSignedBinary 2>&1)
    $directVerifyExit = $LASTEXITCODE
    $directSignature = Get-AuthenticodeSignature -LiteralPath $directSignedBinary
    $directStatus = $directSignature.Status.ToString()

    if ($null -eq $directSignature.TimeStamperCertificate) {
        throw 'self-signed signature has no RFC3161 timestamp countersignature'
    }
    if ($directSignature.SignerCertificate.Subject -notlike '*NaxUI Packaging Test*') {
        throw "unexpected self-signed signer certificate: $($directSignature.SignerCertificate.Subject)"
    }
    if ($directStatus -notin @('Valid', 'NotTrusted')) {
        throw "self-signed signature is not structurally valid: status=$directStatus"
    }

    $trustedSignature = ($directVerifyExit -eq 0 -and $directStatus -eq 'Valid')
    Write-Host "windows-signing-self-test: direct signtool verify exit=$directVerifyExit status=$directStatus"

    if ($trustedSignature) {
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

        Write-Host "windows-signing-self-test: signed $($zip.Name)"
        Write-Host "windows-signing-self-test: Authenticode Valid with timestamp $($signature.TimeStamperCertificate.Subject)"
    } else {
        Write-Host "windows-signing-self-test: BLOCKER: self-signed Root trust unavailable; strict signtool verify failed (exit=$directVerifyExit)."
        Write-Host "windows-signing-self-test: direct signature status=$directStatus; timestamp=$($directSignature.TimeStamperCertificate.Subject)"
        $verifyTail = @($directVerifyOutput | Select-Object -Last 24) -join "`n"
        if ($verifyTail) {
            Write-Host "windows-signing-self-test: signtool verify evidence:`n$verifyTail"
        }

        $env:NAXUI_REQUIRE_SIGNING = '1'
        $env:NAXUI_WINDOWS_SIGNING_CERT = $pfxPath
        $env:NAXUI_WINDOWS_SIGNING_PASSWORD = $pfxPassword
        $env:NAXUI_WINDOWS_SIGNING_TIMESTAMP_URL = $TimestampUrl
        $env:NAXUI_WINDOWS_SIGNTOOL = $signtoolPath
        $env:NAXUI_PACKAGE_SKIP_BUILD = if ($SkipBuild) { '1' } else { '0' }

        $untrustedFailed = $false
        $untrustedFailure = ''
        try {
            & $PackageScript -ArtifactDir $untrustedArtifactDir -Configuration Release
        } catch {
            $untrustedFailed = $true
            $untrustedFailure = $_.Exception.Message
        }
        if (-not $untrustedFailed) {
            throw 'package-native.ps1 unexpectedly accepted the untrusted self-signed certificate'
        }
        if ($untrustedFailure -notmatch 'signtool verify failed') {
            throw "untrusted-certificate failure did not report signtool verify failed: $untrustedFailure"
        }
        Assert-NoZip $untrustedArtifactRoot 'untrusted-certificate run'
        Write-Host 'windows-signing-self-test: strict package path rejected the untrusted certificate and produced no zip'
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
        foreach ($store in @('Cert:\CurrentUser\My', 'Cert:\LocalMachine\Root')) {
            try {
                Get-ChildItem -LiteralPath $store -ErrorAction SilentlyContinue |
                    Where-Object { $_.Thumbprint -eq $thumbprint } |
                    ForEach-Object {
                        try {
                            Remove-Item -LiteralPath $_.PSPath -Force -ErrorAction Stop
                        } catch {
                            Write-Warning "could not remove the temporary test certificate from ${store}: $($_.Exception.Message)"
                        }
                    }
            } catch {
                Write-Warning "could not enumerate $store for test certificate cleanup: $($_.Exception.Message)"
            }
        }
    }
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
