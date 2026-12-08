#!/usr/bin/env pwsh
#
# Windows smoke test for scripts/naxui-cli.ps1.
#
# Hosted Windows CI can prove init, doctor, test discovery/execution, and a
# real native PE build. It cannot prove an interactive window, snapshot, or
# watch restart in a service session; those remain explicit local-only gaps.

param(
    [string]$EvidenceDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$Cli = Join-Path $Root 'scripts\naxui-cli.ps1'
$RunId = "{0}-{1}-pwsh" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $PID

if (-not $EvidenceDir) {
    $EvidenceDir = Join-Path $Root "test-results\cli\$RunId"
}
New-Item -ItemType Directory -Force -Path $EvidenceDir | Out-Null
$EvidenceDir = (Resolve-Path -LiteralPath $EvidenceDir).Path
$Temp = Join-Path ([IO.Path]::GetTempPath()) ("naxui-cli-pwsh-smoke-{0}" -f [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $Temp | Out-Null

$script:Checks = 0
$script:Failures = 0

function Write-Evidence {
    param([string]$Message)
    Write-Host $Message
    Add-Content -LiteralPath (Join-Path $EvidenceDir 'run.log') -Value $Message
}

function Record-Pass {
    param([string]$Message)
    $script:Checks += 1
    Write-Host "PASS: $Message"
    Add-Content -LiteralPath (Join-Path $EvidenceDir 'assertions.log') -Value "PASS: $Message"
}

function Record-Fail {
    param([string]$Message)
    $script:Checks += 1
    $script:Failures += 1
    Write-Host "FAIL: $Message"
    Add-Content -LiteralPath (Join-Path $EvidenceDir 'assertions.log') -Value "FAIL: $Message"
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        Record-Pass $Message
    } else {
        Record-Fail $Message
    }
}

function Restore-Environment {
    param(
        [hashtable]$Saved,
        [string[]]$Names
    )
    foreach ($name in $Names) {
        [Environment]::SetEnvironmentVariable($name, $Saved[$name], 'Process')
    }
}

function Invoke-Cli {
    param(
        [string]$Name,
        [string[]]$CliArgs,
        [hashtable]$EnvOverrides = @{}
    )
    $logFile = Join-Path $EvidenceDir "$Name.log"
    $saved = @{}
    $names = @($EnvOverrides.Keys)
    foreach ($name in $names) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
    try {
        foreach ($name in $names) {
            [Environment]::SetEnvironmentVariable($name, $EnvOverrides[$name], 'Process')
        }
        Add-Content -LiteralPath (Join-Path $EvidenceDir 'commands.log') `
            -Value ("$Name`: {0} {1}" -f $Cli, ($CliArgs -join ' '))
        & $script:Pwsh -NoProfile -File $Cli @CliArgs *> $logFile
        $exitCode = $LASTEXITCODE
    } finally {
        Restore-Environment $saved $names
    }
    $line = "{0,-34} exit={1}" -f $Name, $exitCode
    Write-Host $line
    Add-Content -LiteralPath (Join-Path $EvidenceDir 'summary.txt') -Value $line
    return $exitCode
}

function Assert-Contains {
    param(
        [string]$Name,
        [string]$Needle,
        [string]$Label
    )
    $path = Join-Path $EvidenceDir "$Name.log"
    $text = if (Test-Path -LiteralPath $path) { Get-Content -LiteralPath $path -Raw } else { '' }
    Assert-True ($text.Contains($Needle)) "$Label contains: $Needle"
}

function Assert-NotContains {
    param(
        [string]$Name,
        [string]$Needle,
        [string]$Label
    )
    $path = Join-Path $EvidenceDir "$Name.log"
    $text = if (Test-Path -LiteralPath $path) { Get-Content -LiteralPath $path -Raw } else { '' }
    Assert-True (-not $text.Contains($Needle)) "$Label does not contain: $Needle"
}

function Assert-Exit {
    param(
        [int]$ExitCode,
        [int]$Expected,
        [string]$Label
    )
    if ($Expected -eq 0) {
        Assert-True ($ExitCode -eq 0) "$Label exited 0"
    } else {
        Assert-True ($ExitCode -ne 0) "$Label failed closed (exit $ExitCode)"
    }
}

function Assert-File {
    param([string]$Path, [string]$Label)
    Assert-True (Test-Path -LiteralPath $Path -PathType Leaf) "$Label exists: $Path"
}

function Assert-Executable {
    param([string]$Path, [string]$Label)
    Assert-True (Test-Path -LiteralPath $Path -PathType Leaf) "$Label exists: $Path"
}

try {
    Write-Evidence "naxui-cli PowerShell smoke host=$([Environment]::OSVersion.Platform) workspace=$Temp evidence=$EvidenceDir"
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        Write-Evidence 'SKIP: this smoke requires a real Windows host; POSIX hosts use tests/cli/naxui_cli_smoke.sh.'
        exit 2
    }
    $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    if ($arch -ne 'AMD64') {
        Write-Evidence "SKIP: supported Windows smoke architecture is x86_64, got $arch"
        exit 2
    }

    $script:Pwsh = Join-Path $PSHome 'pwsh.exe'
    if (-not (Test-Path -LiteralPath $script:Pwsh)) {
        $command = Get-Command pwsh.exe -ErrorAction SilentlyContinue
        if (-not $command) { throw 'pwsh.exe was not found for the Windows smoke test' }
        $script:Pwsh = $command.Source
    }
    $script:Pwsh = (Resolve-Path -LiteralPath $script:Pwsh).Path

    if (-not $env:NAX_ROOT) {
        $env:NAX_ROOT = Join-Path $Root '.toolchain\nax-src'
    }
    $env:NAX_ROOT = (Resolve-Path -LiteralPath $env:NAX_ROOT).Path
    if (-not $env:NAX_BIN) {
        $candidates = @(
            (Join-Path $env:NAX_ROOT 'build-release\nax.exe'),
            (Join-Path $env:NAX_ROOT 'build\nax.exe')
        )
        foreach ($candidate in $candidates) {
            if (Test-Path -LiteralPath $candidate) {
                $env:NAX_BIN = $candidate
                break
            }
        }
    }
    if (-not $env:NAX_BIN -or -not (Test-Path -LiteralPath $env:NAX_BIN)) {
        throw "nax.exe not found. Run scripts/bootstrap-nax.ps1, or set NAX_ROOT/NAX_BIN. NAX_ROOT=$env:NAX_ROOT"
    }
    $env:NAX_BIN = (Resolve-Path -LiteralPath $env:NAX_BIN).Path
    Write-Evidence "nax_root=$env:NAX_ROOT nax_bin=$env:NAX_BIN"

    $rc = Invoke-Cli 'version' @('version')
    Assert-Exit $rc 0 'version'
    Assert-Contains 'version' 'naxui-cli ' 'version'
    $rc = Invoke-Cli 'help' @('help')
    Assert-Exit $rc 0 'help'
    Assert-Contains 'help' 'init' 'help'
    Assert-Contains 'help' 'doctor' 'help'
    $rc = Invoke-Cli 'unknown-command' @('no-such-command')
    Assert-Exit $rc 1 'unknown command'
    Assert-Contains 'unknown-command' 'unknown command' 'unknown command'

    $projects = Join-Path $Temp 'projects'
    New-Item -ItemType Directory -Force -Path $projects | Out-Null
    foreach ($template in @('counter', 'todo', 'desktop')) {
        $project = Join-Path $projects $template
        $rc = Invoke-Cli "init-$template" @('init', $project, '--template', $template, '--naxui-root', $Root)
        Assert-Exit $rc 0 "init-$template"
        Assert-File (Join-Path $project 'package.toml') "init-$template package.toml"
        Assert-File (Join-Path $project 'main.n') "init-$template main.n"
        Assert-File (Join-Path $project 'tests\main_test.n') "init-$template tests/main_test.n"
        Assert-File (Join-Path $project '.gitignore') "init-$template .gitignore"
        Assert-File (Join-Path $project 'README.md') "init-$template README.md"
        Assert-File (Join-Path $project 'web.n') "init-$template web.n"
        $manifest = Get-Content -LiteralPath (Join-Path $project 'package.toml') -Raw
        Assert-True ($manifest.Contains("name = `"$template`"")) "init-$template package name"
        Assert-True ($manifest.Contains('[dependencies.naxui]')) "init-$template local dependency"
        Assert-True ($manifest.Contains('type = "local"')) "init-$template dependency type"
        Assert-True ($manifest.Contains('version = "')) "init-$template dependency version"
        Assert-True ($manifest.Contains("path = `"$($Root.Replace('\', '/'))`"")) `
            "init-$template dependency path value"

        $rc = Invoke-Cli "doctor-$template" @('doctor', '--project', $project)
        Assert-Exit $rc 0 "doctor-$template"
        Assert-Contains "doctor-$template" '0 FAIL' "doctor-$template"

        $rc = Invoke-Cli "test-list-$template" @('test', '--project', $project, '--list')
        Assert-Exit $rc 0 "test-list-$template"
        Assert-Contains "test-list-$template" 'tests/main_test.n' "test-list-$template"
        Assert-Contains "test-list-$template" 'not executed' "test-list-$template"
    }

    $counter = Join-Path $projects 'counter'
    $rc = Invoke-Cli 'doctor-json' @('doctor', '--project', $counter, '--json')
    Assert-Exit $rc 0 'doctor --json'
    $doctorPath = Join-Path $EvidenceDir 'doctor-json.log'
    $doctorJson = Get-Content -LiteralPath $doctorPath -Raw | ConvertFrom-Json
    Assert-True ($doctorJson.ok -eq $true) 'doctor JSON ok=true'
    Assert-True ($doctorJson.checks.Count -gt 0) 'doctor JSON checks[] is populated'
    Assert-True ($doctorJson.blockers.Count -eq 0) 'doctor JSON blockers[] is empty'

    $rc = Invoke-Cli 'test-counter' @('test', '--project', $counter)
    Assert-Exit $rc 0 'test counter'
    Assert-Contains 'test-counter' 'All 2 tests passed.' 'test counter'
    $rc = Invoke-Cli 'test-counter-json' @('test', '--project', $counter, '--json')
    Assert-Exit $rc 0 'test counter --json'
    $testJson = Get-Content -LiteralPath (Join-Path $EvidenceDir 'test-counter-json.log') -Raw | ConvertFrom-Json
    Assert-True ($testJson.ok -eq $true) 'test JSON ok=true'
    Assert-True ($testJson.summary.tests_passed -eq 2) 'test JSON counts two passed tests'
    Assert-True (@($testJson.blockers).Count -eq 0) 'test JSON blockers[] is empty'

    $rc = Invoke-Cli 'build-counter' @('dev', '--project', $counter, '--build-only')
    Assert-Exit $rc 0 'dev --build-only counter'
    $exe = Join-Path $counter '.naxui\build\counter.exe'
    Assert-Executable $exe 'native counter build'
    if (Test-Path -LiteralPath $exe) {
        $bytes = [IO.File]::ReadAllBytes($exe)
        Assert-True ($bytes.Length -gt 2 -and $bytes[0] -eq 0x4d -and $bytes[1] -eq 0x5a) `
            'native counter build is an MZ/PE image'
    }

    $rc = Invoke-Cli 'build-counter-web' @('dev', '--project', $counter, '--web', '--build-only')
    Assert-Exit $rc 0 'dev --web --build-only counter'
    $webExe = Join-Path $counter '.naxui\build\counter-web.exe'
    Assert-Executable $webExe 'web counter build'
    if (Test-Path -LiteralPath $webExe) {
        $webBytes = [IO.File]::ReadAllBytes($webExe)
        Assert-True ($webBytes.Length -gt 2 -and $webBytes[0] -eq 0x4d -and $webBytes[1] -eq 0x5a) `
            'web counter build is an MZ/PE image'
    }
    Assert-Contains 'build-counter-web' 'http://127.0.0.1:8080/' 'web build reports URL'

    $nonempty = Join-Path $Temp 'nonempty'
    New-Item -ItemType Directory -Force -Path $nonempty | Out-Null
    Set-Content -LiteralPath (Join-Path $nonempty 'user.txt') -Value 'preserve me'
    $rc = Invoke-Cli 'init-nonempty' @('init', $nonempty, '--template', 'counter', '--naxui-root', $Root)
    Assert-Exit $rc 1 'init nonempty directory'
    Assert-Contains 'init-nonempty' 'is not empty' 'init nonempty diagnostics'
    $preserved = Get-Content -LiteralPath (Join-Path $nonempty 'user.txt') -Raw
    Assert-True ($preserved.Contains('preserve me')) 'init nonempty preserves user file'

    $badDependency = Join-Path $projects 'bad-dependency'
    $rc = Invoke-Cli 'init-bad-dependency' @('init', $badDependency, '--template', 'counter', '--naxui-root', $Root)
    Assert-Exit $rc 0 'init bad-dependency fixture'
    $missingRoot = Join-Path $Temp 'missing-naxui-root'
    $manifestPath = Join-Path $badDependency 'package.toml'
    $manifest = Get-Content -LiteralPath $manifestPath -Raw
    $manifest = $manifest -replace '(?m)^path\s*=\s*".*"\r?$', ("path = `"$($missingRoot.Replace('\', '/'))`"")
    Set-Content -LiteralPath $manifestPath -Value $manifest
    $rc = Invoke-Cli 'doctor-bad-dependency' @('doctor', '--project', $badDependency)
    Assert-Exit $rc 1 'doctor unreachable local dependency'
    Assert-Contains 'doctor-bad-dependency' 'unreachable' 'doctor bad dependency'

    $missingNax = Join-Path $Temp 'missing-nax.exe'
    $rc = Invoke-Cli 'doctor-missing-nax' @('doctor', '--project', $counter) `
        -EnvOverrides @{ NAX_BIN = $missingNax }
    Assert-Exit $rc 1 'doctor missing NAX_BIN'
    Assert-Contains 'doctor-missing-nax' 'does not exist' 'doctor missing nax'

    $noPackage = Join-Path $Temp 'no-package'
    New-Item -ItemType Directory -Force -Path $noPackage | Out-Null
    $rc = Invoke-Cli 'test-no-package' @('test', '--project', $noPackage)
    Assert-Exit $rc 1 'test missing package.toml'
    Assert-Contains 'test-no-package' 'no package.toml' 'test missing package.toml'

    $rc = Invoke-Cli 'doctor-unsupported-host' @('doctor', '--project', $counter) `
        -EnvOverrides @{ NAXUI_CLI_TEST_HOST_OS = 'Plan9'; NAXUI_CLI_TEST_HOST_ARCH = 'sparc' }
    Assert-Exit $rc 1 'doctor unsupported host'
    Assert-Contains 'doctor-unsupported-host' 'unsupported host' 'doctor unsupported host'

    $rc = Invoke-Cli 'init-bad-root' @('init', (Join-Path $Temp 'bad-root-project'), '--template', 'counter', '--naxui-root', $noPackage)
    Assert-Exit $rc 1 'init bad NaxUI root'
    Assert-Contains 'init-bad-root' 'is not a NaxUI checkout' 'init bad NaxUI root'

    $badTest = Join-Path $projects 'bad-test'
    $rc = Invoke-Cli 'init-bad-test' @('init', $badTest, '--template', 'counter', '--naxui-root', $Root)
    Assert-Exit $rc 0 'init bad-test fixture'
    Add-Content -LiteralPath (Join-Path $badTest 'tests\main_test.n') -Value @(
        '',
        "test 'intentional PowerShell smoke failure' {",
        '    testing.assert(1 == 2)',
        '}'
    )
    $rc = Invoke-Cli 'test-bad-test' @('test', '--project', $badTest)
    Assert-Exit $rc 1 'test failing assertion'
    Assert-Contains 'test-bad-test' 'tests/main_test.n' 'test failing assertion names file'
    Assert-Contains 'test-bad-test' '1 failed' 'test failing assertion reports failure'

    Set-Content -LiteralPath (Join-Path $EvidenceDir 'windows-boundary.txt') -Value @(
        'Proven by this hosted Windows smoke: init, doctor, test --list, real test execution, native PE build, and Web PE build.',
        'Not proven here: interactive native window launch, snapshot capture, and watch-mode restart in a hosted service session.',
        'Run the CLI dev snapshot/watch steps from a real Windows desktop session before claiming GUI parity.'
    )
    Write-Evidence "naxui-cli PowerShell smoke complete: checks=$script:Checks failures=$script:Failures"
    Write-Evidence "evidence=$EvidenceDir"
    if ($script:Failures -ne 0) {
        exit 1
    }
    exit 0
} finally {
    if (Test-Path -LiteralPath $Temp) {
        Get-ChildItem -LiteralPath $Temp -Recurse -Force -ErrorAction SilentlyContinue |
            Where-Object { ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 } |
            Sort-Object { $_.FullName.Length } -Descending |
            ForEach-Object {
                try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue } catch {}
            }
        Remove-Item -LiteralPath $Temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
