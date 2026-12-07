<#
.SYNOPSIS
    Windows Web HTTP smoke test against a real local Nax server.

.DESCRIPTION
    Builds the shared web_scroll fixture with the Windows Nax target, starts the
    real HTTP server, then verifies the rendered document, single charset
    Content-Type, scroll listener, and CSRF-authenticated POST /event round
    trips.  This is the deterministic smoke that can run in a CI service
    session; the real-browser interaction and a11y checks live in
    web_browser_smoke.ps1.
#>
param(
    [string]$BinDir,
    [int]$Port = 8090,
    [string]$OutDir
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $Root
if (-not $BinDir) { $BinDir = Join-Path $Root 'build-win\web' }
if (-not $OutDir) { $OutDir = Join-Path $Root 'build-win\smoke\web' }
New-Item -ItemType Directory -Force -Path $BinDir, $OutDir | Out-Null

$curl = (Get-Command curl.exe -ErrorAction SilentlyContinue).Source
if (-not $curl) { throw 'curl.exe is required for the Windows Web smoke (included with Windows 10/11).' }

$exe = Join-Path $BinDir 'web_scroll.exe'
if (-not (Test-Path -LiteralPath $exe)) {
    & (Join-Path $Root 'scripts\build-web.ps1') -Source 'tests/web_scroll/web_scroll.n' -Output $exe
    if ($LASTEXITCODE -ne 0) { throw 'failed to build web_scroll.exe' }
}

$serverOut = Join-Path $OutDir 'server.out.txt'
$serverErr = Join-Path $OutDir 'server.err.txt'
$server = Start-Process -FilePath $exe -ArgumentList $Port -PassThru -WindowStyle Hidden `
    -RedirectStandardOutput $serverOut -RedirectStandardError $serverErr
$failures = @()
function Fail([string]$message) {
    Write-Host "FAIL $message"
    $script:failures += $message
}
function Pass([string]$message) { Write-Host "PASS $message" }

try {
    $healthy = $false
    for ($i = 0; $i -lt 100; $i++) {
        Start-Sleep -Milliseconds 100
        $code = & $curl -s -o NUL -w '%{http_code}' "http://127.0.0.1:$Port/health"
        if ($code -eq '200') { $healthy = $true; break }
        if ($server.HasExited) { break }
    }
    if (-not $healthy) {
        Fail 'server did not become healthy'
        if (Test-Path -LiteralPath $serverOut) { Get-Content -LiteralPath $serverOut -Raw }
        if (Test-Path -LiteralPath $serverErr) { Get-Content -LiteralPath $serverErr -Raw }
        exit 1
    }
    Pass "health 200 on http://127.0.0.1:$Port"

    $headers = Join-Path $OutDir 'headers.txt'
    $page = Join-Path $OutDir 'page.html'
    $cookies = Join-Path $OutDir 'cookies.txt'
    & $curl -s -D $headers -o $page -c $cookies "http://127.0.0.1:$Port/"
    if ($LASTEXITCODE -ne 0) { Fail 'GET / failed' }
    $contentTypes = @()
    $setCookie = @()
    foreach ($line in Get-Content -LiteralPath $headers) {
        if ($line -match '^Content-Type:') {
            $contentTypes += (($line -replace '^Content-Type:\s*', '') -replace '\r$', '').Trim()
        }
        if ($line -match '^Set-Cookie:\s*naxui_session=') {
            $setCookie += (($line -replace '^Set-Cookie:\s*', '') -replace '\r$', '').Trim()
        }
    }
    if ($contentTypes.Count -ne 1 -or $contentTypes[0] -ne 'text/html; charset=utf-8') {
        Fail "expected one text/html; charset=utf-8 Content-Type, got count=$($contentTypes.Count) value=$($contentTypes -join ',')"
    } else {
        Pass "Content-Type count=1 value=$($contentTypes[0])"
    }
    if ($setCookie.Count -eq 1 -and $setCookie[0] -match 'HttpOnly; SameSite=Lax') {
        Pass "session cookie issued ($($setCookie[0].Split(';')[0]))"
    } else {
        Fail "expected one HttpOnly SameSite=Lax naxui_session cookie, got count=$($setCookie.Count)"
    }

    $html = [System.IO.File]::ReadAllText($page, [System.Text.Encoding]::UTF8)
    if ($html.Contains('data-scroll="1"')) { Pass 'scroll container rendered' } else { Fail 'data-scroll marker missing' }
    if ($html.Contains('addEventListener("scroll"')) { Pass 'scroll listener present' } else { Fail 'scroll listener missing' }
    if ($html.Contains('scroll-total 0')) { Pass 'initial scroll-total 0' } else { Fail 'initial scroll-total marker missing' }

    $mobileMarkers = @(
        'viewport-fit=cover',
        '<link rel="manifest" href="/manifest.webmanifest">',
        '<meta name="theme-color" content="#101828">',
        'href="/asset?path=packaging/icons/naxui-180.png"',
        'navigator.serviceWorker.register("/service-worker.js")'
    )
    foreach ($marker in $mobileMarkers) {
        if ($html.Contains($marker)) { Pass "mobile marker present: $marker" } else { Fail "mobile marker missing: $marker" }
    }

    $manifestHeaders = Join-Path $OutDir 'manifest.headers'
    $manifestBody = Join-Path $OutDir 'manifest.json'
    $manifestCode = & $curl -s -D $manifestHeaders -o $manifestBody -w '%{http_code}' `
        "http://127.0.0.1:$Port/manifest.webmanifest"
    if ($manifestCode -eq '200') { Pass 'manifest route 200' } else { Fail "manifest route returned $manifestCode" }
    $manifestHeaderLines = Get-Content -LiteralPath $manifestHeaders
    $manifestType = (($manifestHeaderLines | Where-Object { $_ -match '^Content-Type:' } | Select-Object -First 1) -replace '^Content-Type:\s*', '').Trim()
    if ($manifestType -eq 'application/manifest+json; charset=utf-8') {
        Pass 'manifest Content-Type'
    } else {
        Fail "manifest Content-Type was $manifestType"
    }
    if ($manifestHeaderLines | Where-Object { $_ -match '^Cache-Control:\s*public, max-age=3600' }) {
        Pass 'manifest cache policy'
    } else {
        Fail 'manifest cache policy missing'
    }
    if ($manifestHeaderLines | Where-Object { $_ -match '^Set-Cookie:' }) {
        Fail 'manifest route must not set a session cookie'
    } else {
        Pass 'manifest route is session-neutral'
    }
    $manifest = [System.IO.File]::ReadAllText($manifestBody, [System.Text.Encoding]::UTF8)
    foreach ($marker in @('"display": "standalone"', '"theme_color": "#101828"', 'naxui-192.png', 'naxui-512.png')) {
        if ($manifest.Contains($marker)) { Pass "manifest marker present: $marker" } else { Fail "manifest marker missing: $marker" }
    }

    $workerHeaders = Join-Path $OutDir 'service-worker.headers'
    $workerBody = Join-Path $OutDir 'service-worker.js'
    $workerCode = & $curl -s -D $workerHeaders -o $workerBody -w '%{http_code}' `
        "http://127.0.0.1:$Port/service-worker.js"
    if ($workerCode -eq '200') { Pass 'service-worker route 200' } else { Fail "service-worker route returned $workerCode" }
    $workerHeaderLines = Get-Content -LiteralPath $workerHeaders
    $workerType = (($workerHeaderLines | Where-Object { $_ -match '^Content-Type:' } | Select-Object -First 1) -replace '^Content-Type:\s*', '').Trim()
    if ($workerType -eq 'application/javascript; charset=utf-8') {
        Pass 'service-worker Content-Type'
    } else {
        Fail "service-worker Content-Type was $workerType"
    }
    foreach ($header in @('^Cache-Control:\s*no-cache', '^Service-Worker-Allowed:\s*/', '^X-Content-Type-Options:\s*nosniff')) {
        if ($workerHeaderLines | Where-Object { $_ -match $header }) {
            Pass "service-worker header present: $header"
        } else {
            Fail "service-worker header missing: $header"
        }
    }
    if ($workerHeaderLines | Where-Object { $_ -match '^Set-Cookie:' }) {
        Fail 'service-worker route must not set a session cookie'
    } else {
        Pass 'service-worker route is session-neutral'
    }
    $worker = [System.IO.File]::ReadAllText($workerBody, [System.Text.Encoding]::UTF8)
    if ($worker -match 'caches|respondWith|cache\.put') {
        Fail 'service worker must remain cache-free and pass requests through'
    } else {
        Pass 'service worker is cache-free'
    }

    foreach ($iconPath in @('packaging/icons/naxui-192.png', 'packaging/icons/naxui-180.png', 'packaging/icons/naxui-512.png')) {
        $iconName = $iconPath.Replace('/', '-')
        $iconHeaders = Join-Path $OutDir "$iconName.headers"
        $iconFile = Join-Path $OutDir "$iconName.png"
        $iconCode = & $curl -s -D $iconHeaders -o $iconFile -w '%{http_code}' `
            "http://127.0.0.1:$Port/asset?path=$iconPath"
        if ($iconCode -ne '200') { Fail "icon route $iconPath returned $iconCode" ; continue }
        $iconType = ((Get-Content -LiteralPath $iconHeaders | Where-Object { $_ -match '^Content-Type:' } | Select-Object -First 1) -replace '^Content-Type:\s*', '').Trim()
        if ($iconType -match '^image/png') { Pass "icon Content-Type: $iconPath" } else { Fail "icon $iconPath Content-Type was $iconType" }
        $bytes = [System.IO.File]::ReadAllBytes($iconFile)
        $pngMagic = @(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a)
        $magicOk = $bytes.Length -ge 8
        if ($magicOk) {
            for ($i = 0; $i -lt 8; $i++) {
                if ($bytes[$i] -ne $pngMagic[$i]) { $magicOk = $false; break }
            }
        }
        if ($magicOk) { Pass "icon PNG magic: $iconPath" } else { Fail "icon $iconPath did not return a PNG" }
    }

    $csrfMatch = [regex]::Match($html, '<meta name="naxui-csrf-token" content="([0-9a-f]{64})">')
    if (-not $csrfMatch.Success) { Fail 'session CSRF meta tag missing' }
    $csrfToken = $csrfMatch.Groups[1].Value
    $origin = "http://127.0.0.1:$Port"

    $after40 = Join-Path $OutDir 'after40.html'
    & $curl -s -b $cookies -X POST -H "Origin: $origin" -H "X-CSRF-Token: $csrfToken" `
        --data 'path=0.1&event=scroll&value=40' "http://127.0.0.1:$Port/event" -o $after40
    $html40 = [System.IO.File]::ReadAllText($after40, [System.Text.Encoding]::UTF8)
    if ($html40.Contains('scroll-total 40')) { Pass 'scroll event 0 -> 40' } else { Fail 'scroll 40 did not reach on_scroll' }

    $after50 = Join-Path $OutDir 'after50.html'
    & $curl -s -b $cookies -X POST -H "Origin: $origin" -H "X-CSRF-Token: $csrfToken" `
        --data 'path=0.1&event=scroll&value=-10' "http://127.0.0.1:$Port/event" -o $after50
    $html50 = [System.IO.File]::ReadAllText($after50, [System.Text.Encoding]::UTF8)
    if ($html50.Contains('scroll-total 50')) { Pass 'negative scroll delta 40 -> 50' } else { Fail 'negative scroll delta did not reach on_scroll' }
} finally {
    if ($server -and -not $server.HasExited) {
        Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
    }
}

if ($failures.Count -gt 0) {
    Write-Host "SUMMARY FAIL ($($failures -join '; '))"
    exit 1
}
Write-Host 'SUMMARY PASS'
exit 0
