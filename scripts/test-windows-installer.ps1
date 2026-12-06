<#
.SYNOPSIS
    Silent-install the Windows NSIS package, verify it, run the native smoke,
    and uninstall it.
#>
param(
    [string]$Installer,
    [string]$ArtifactDir = 'dist'
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $Root
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$versionMatch = Select-String -LiteralPath (Join-Path $Root 'package.toml') -Pattern '^version = "([^"]+)"$'
if (-not $versionMatch) { throw 'could not read version from package.toml' }
$Version = $versionMatch.Matches[0].Groups[1].Value

$artifactRoot = [System.IO.Path]::GetFullPath((Join-Path $Root $ArtifactDir))
if (-not $Installer) {
    $Installer = Join-Path $artifactRoot "naxui-$Version-windows-x86_64-setup.exe"
}
if (-not (Test-Path -LiteralPath $Installer)) {
    throw "installer not found: $Installer; run scripts/package-windows-installer.ps1 first"
}
$Installer = (Resolve-Path -LiteralPath $Installer).Path

$zipPath = Join-Path $artifactRoot "naxui-native-$Version-windows-x86_64.zip"
if (-not (Test-Path -LiteralPath $zipPath)) {
    throw "native zip not found: $zipPath"
}

$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("naxui-installer-test-" + [Guid]::NewGuid().ToString('N'))
$testRoot = [System.IO.Path]::GetFullPath($testRoot)
$installDir = Join-Path $testRoot 'installed'
$smokeDir = Join-Path $testRoot 'smoke'
$extractRoot = Join-Path $testRoot 'native-zip'
New-Item -ItemType Directory -Force -Path $installDir, $smokeDir, $extractRoot | Out-Null

$uninstaller = Join-Path $installDir 'Uninstall.exe'
$startMenuShortcut = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\NaxUI\NaxUI.lnk'
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\NaxUI'

function Remove-TestInstall() {
    if (Test-Path -LiteralPath $uninstaller) {
        try {
            $process = Start-Process -FilePath $uninstaller -ArgumentList '/S' -Wait -PassThru
            Write-Host "uninstaller exit=$($process.ExitCode)"
        } catch {
            Write-Host "uninstaller cleanup failed: $($_.Exception.Message)"
        }
    }
    if (Test-Path -LiteralPath $installDir) {
        Remove-Item -LiteralPath $installDir -Recurse -Force
    }
    if (Test-Path -LiteralPath $startMenuShortcut) {
        Remove-Item -LiteralPath $startMenuShortcut -Force
    }
    $shortcutDir = Split-Path -Parent $startMenuShortcut
    if (Test-Path -LiteralPath $shortcutDir) {
        Remove-Item -LiteralPath $shortcutDir -Recurse -Force
    }
    if (Test-Path -LiteralPath $uninstallKey) {
        Remove-Item -LiteralPath $uninstallKey -Recurse -Force
    }
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
trap {
    Remove-TestInstall
}

[System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extractRoot)
$top = Get-ChildItem -LiteralPath $extractRoot -Directory | Select-Object -First 1
if (-not $top) { throw 'native zip has no top-level directory' }
$expectedBinary = Join-Path $top.FullName 'naxui-native.exe'
if (-not (Test-Path -LiteralPath $expectedBinary)) { throw 'native zip is missing naxui-native.exe' }
$expectedHash = (Get-FileHash -LiteralPath $expectedBinary -Algorithm SHA256).Hash.ToLowerInvariant()

Write-Host "silent-installing $Installer into $installDir"
$installerProcess = Start-Process -FilePath $Installer -ArgumentList @('/S', "/D=$installDir") -Wait -PassThru
if ($installerProcess.ExitCode -ne 0) {
    throw "installer exited with $($installerProcess.ExitCode)"
}

$installedBinary = Join-Path $installDir 'naxui-native.exe'
if (-not (Test-Path -LiteralPath $installedBinary)) {
    throw "silent install did not create $installedBinary"
}
$installedHash = (Get-FileHash -LiteralPath $installedBinary -Algorithm SHA256).Hash.ToLowerInvariant()
if ($installedHash -ne $expectedHash) {
    throw "installed binary hash $installedHash does not match packaged native binary $expectedHash"
}
$buildInfoPath = Join-Path $installDir 'BUILD_INFO'
if (-not (Test-Path -LiteralPath $buildInfoPath)) { throw 'installed BUILD_INFO is missing' }
$buildInfo = Get-Content -LiteralPath $buildInfoPath -Raw
if ($buildInfo -notmatch "(?m)^version: $([regex]::Escape($Version))\r?$") {
    throw 'installed BUILD_INFO version does not match package.toml'
}
$packageToml = Get-Content -LiteralPath (Join-Path $installDir 'docs\package.toml') -Raw
if ($packageToml -notmatch "(?m)^version = `"$([regex]::Escape($Version))`"\r?$") {
    throw 'installed docs/package.toml version does not match package.toml'
}
foreach ($doc in @('docs\README.md', 'docs\DESIGN.md', 'docs\LICENSE', 'Uninstall.exe')) {
    if (-not (Test-Path -LiteralPath (Join-Path $installDir $doc))) {
        throw "silent install is missing $doc"
    }
}
if (-not (Test-Path -LiteralPath $startMenuShortcut)) {
    throw "silent install is missing Start menu shortcut $startMenuShortcut"
}
if (-not (Test-Path -LiteralPath $uninstallKey)) {
    throw 'silent install is missing the per-user uninstall registry key'
}

& pwsh -NoProfile -File (Join-Path $PSScriptRoot '..\tests\smoke\native_smoke.ps1') `
    -Exe $installedBinary `
    -OutDir $smokeDir
if ($LASTEXITCODE -ne 0) {
    throw "native smoke failed for the installed binary (exit $LASTEXITCODE)"
}

Write-Host 'silent install, binary hash/version checks, and native smoke passed'

$uninstallProcess = Start-Process -FilePath $uninstaller -ArgumentList '/S' -Wait -PassThru
if ($uninstallProcess.ExitCode -ne 0) {
    throw "uninstaller exited with $($uninstallProcess.ExitCode)"
}
$deadline = [DateTime]::UtcNow.AddSeconds(10)
while ((Test-Path -LiteralPath $installedBinary) -and [DateTime]::UtcNow -lt $deadline) {
    Start-Sleep -Milliseconds 200
}
if (Test-Path -LiteralPath $installedBinary) {
    throw "uninstaller left $installedBinary behind"
}
if (Test-Path -LiteralPath $startMenuShortcut) {
    throw 'uninstaller left the Start menu shortcut behind'
}
if (Test-Path -LiteralPath $uninstallKey) {
    throw 'uninstaller left the per-user uninstall registry key behind'
}

Write-Host 'silent uninstall removed the binary, Start menu shortcut, and registry key'
Remove-TestInstall
Write-Host 'windows-installer-test: PASS'
