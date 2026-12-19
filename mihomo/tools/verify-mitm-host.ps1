# Host verification for the Aquascope MITM proxy core (mihomo/mitm).
#
# It builds the host harness, runs it on loopback, sends real HTTPS/HTTP
# requests through it with curl (system curl is used because it supports
# --cacert + --ssl-no-revoke), then asserts captures are decrypted, masked,
# body files exist, scripts rewrote the exchange and `[URL Rewrite]` lines were
# applied (302 + forward). Requires outbound HTTPS; when it is unavailable the
# script prints MITM_HOST_SKIPPED (2) instead of failing.
#
# -Http2 runs the same exchanges over HTTP/2. Windows curl is built without
# HTTP/2, so the harness itself plays the client (-h2client): it offers only h2
# on the proxy leg, reports the protocol negotiated for every exchange and ends
# with a burst of concurrent requests. Every HTTPS exchange must come back as
# HTTP/2.0 and pass the assertions of the HTTP/1.1 run unchanged.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\verify-mitm-host.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\verify-mitm-host.ps1 -Http2

param(
    [int]$Port = 8919,
    [int]$RunForSec = 20,
    [int]$SoakSec = 0,
    [string]$UpstreamCa = '',
    [switch]$Http2,
    [int]$Streams = 12
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location $root

$go = Join-Path $root 'mihomo\.tools\go\bin\go.exe'
if (-not (Test-Path $go)) { Write-Host 'MITM_HOST_FAIL no go toolchain'; exit 1 }
$env:GOCACHE = Join-Path $root 'build\tmp\gocache-mitm'
$env:GOTMPDIR = Join-Path $root 'build\tmp\gotmp-mitm'
$env:TEMP = Join-Path $root 'build\tmp\temp'
$env:TMP = $env:TEMP
$env:GOPATH = Join-Path $root 'mihomo\.tools\gopath'
$env:GOMODCACHE = Join-Path $env:GOPATH 'pkg\mod'
$env:GOPROXY = 'https://goproxy.cn,direct'
$env:GOTOOLCHAIN = 'local'
$env:GOFLAGS = ''
New-Item -ItemType Directory -Force $env:GOCACHE, $env:GOTMPDIR, $env:TEMP | Out-Null

$caDir = Join-Path $root 'build\tmp\mitm-ca'
$bodyDir = Join-Path $root 'build\tmp\mitm-bodies'
$exe = Join-Path $root 'build\tmp\mitm-host.exe'
$outFile = Join-Path $root 'build\tmp\mitm-host.out'
$scenario = 'mitm'
if ($Http2) { $scenario = 'mitm-h2' }
$exampleHtml = Join-Path $root "build\tmp\$scenario-example.html"
$postJson = Join-Path $root "build\tmp\$scenario-post.json"
$fwdHtml = Join-Path $root "build\tmp\$scenario-fwd.html"
$rewrite302Headers = Join-Path $root "build\tmp\$scenario-302-headers.txt"
$scriptDir = Join-Path $root 'build\tmp\mitm-scripts'
$marker = 'AQUASCOPE-HOOK-MARKER'
$argumentMarker = 'AQUASCOPE-ARG'
Remove-Item -Recurse -Force $caDir, $bodyDir, $scriptDir -ErrorAction SilentlyContinue
Remove-Item -Force $outFile, $exampleHtml, $postJson, $fwdHtml, $rewrite302Headers -ErrorAction SilentlyContinue

# Hook snapshot: a request script adds a header, a response script appends a
# marker to the body. Both must be visible in the captured record / response.
# The request script also carries a module `[Argument]` map, so the header it
# adds proves `$argument` reached the engine through the manifest.
New-Item -ItemType Directory -Force $scriptDir | Out-Null
$manifest = @{
    scripts = @(
        @{
            name = 'add-header'; phase = 'request'
            code = '$request.headers["X-Hook"] = "yes"; $request.headers["X-Arg"] = $argument.marker + ":" + $argument.count; $done($request);'
            argument = @{ marker = $argumentMarker; count = '7' }
        },
        @{ name = 'rewrite-body'; phase = 'request'; requiresBody = $true; code = '$request.body = $request.body + ''&extra=1''; $done($request);' },
        @{ name = 'append-marker'; phase = 'response'; requiresBody = $true; code = ('$done({ body: $response.body + "\n<!-- ' + $marker + ' -->" });') }
    )
    rewrites = @(
        '^http://rewrite302\.example/(.*)$ https://example.com/$1 302',
        '^https://rewritefwd\.example/(.*)$ https://example.com/$1'
    )
} | ConvertTo-Json -Depth 5
# PowerShell 5.1's -Encoding UTF8 writes a BOM, which the Go JSON reader
# rejects; write UTF-8 without BOM instead.
[System.IO.File]::WriteAllText((Join-Path $scriptDir 'manifest.json'), $manifest, (New-Object System.Text.UTF8Encoding($false)))

Push-Location (Join-Path $root 'mihomo\mitm')
try {
    & $go build -o $exe . 2>&1 | Out-Host
} finally { Pop-Location }
if (-not (Test-Path $exe)) { Write-Host 'MITM_HOST_FAIL build failed'; exit 1 }

# The origin leg verifies certificates with the Go system pool plus explicit
# anchors. In sandboxed hosts Go's SystemCertPool can come back empty, so
# export the Windows root stores to a PEM bundle and pass it explicitly.
$upstreamCaFile = $UpstreamCa
if (-not $upstreamCaFile) {
    $upstreamCaFile = Join-Path $root 'build\tmp\mitm-windows-roots.pem'
    $sb = New-Object System.Text.StringBuilder
    foreach ($store in @('LocalMachine', 'CurrentUser')) {
        $certs = @(Get-ChildItem "Cert:\$store\Root" -ErrorAction SilentlyContinue)
        foreach ($cert in $certs) {
            [void]$sb.AppendLine('-----BEGIN CERTIFICATE-----')
            [void]$sb.AppendLine([Convert]::ToBase64String($cert.RawData, 'InsertLineBreaks'))
            [void]$sb.AppendLine('-----END CERTIFICATE-----')
        }
    }
    [System.IO.File]::WriteAllText($upstreamCaFile, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
}
if (-not (Test-Path $upstreamCaFile)) { Write-Host 'MITM_HOST_FAIL upstream CA bundle missing'; exit 1 }

$windowSec = $RunForSec + $SoakSec + 15
$proc = Start-Process -FilePath $exe `
    -ArgumentList '-listen', "127.0.0.1:$Port", '-ca', $caDir, '-capture', $bodyDir, '-scripts', $scriptDir, '-for', "${windowSec}s", '-upstream-ca', $upstreamCaFile `
    -RedirectStandardOutput $outFile -PassThru -WindowStyle Hidden

for ($i = 0; $i -lt 60; $i++) {
    if ((Test-Path $outFile) -and (Select-String -Path $outFile -Pattern 'READY' -Quiet)) { break }
    Start-Sleep -Milliseconds 250
}

$probe = & curl.exe -s -o NUL -w '%{http_code}' --max-time 10 https://example.com
if ($probe -ne '200') {
    Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    Write-Host "MITM_HOST_SKIPPED external https unavailable (probe=$probe)"
    exit 2
}

$h2Results = @()
if ($Http2) {
    # The harness client speaks HTTP/2 only on the proxy leg. Its stderr must
    # not abort the script, so it is read like ordinary output here.
    $ErrorActionPreference = 'Continue'
    $h2Out = @(& $exe -h2client -proxy "127.0.0.1:$Port" -cafile (Join-Path $caDir 'ca.crt') -outdir (Join-Path $root 'build\tmp') -parallel $Streams 2>&1)
    $ErrorActionPreference = 'Stop'
    foreach ($line in $h2Out) {
        $text = "$line"
        if ($text.StartsWith('H2RESULT ')) { $h2Results += ($text.Substring(9) | ConvertFrom-Json) }
    }
    $code1 = $code2 = $code3 = $code4 = ''
    foreach ($result in $h2Results) {
        switch ($result.name) {
            'example' { $code1 = "$($result.status)" }
            'post' { $code2 = "$($result.status)" }
            '302' { $code3 = "$($result.status)" }
            'fwd' { $code4 = "$($result.status)" }
        }
    }
} else {
    # --http1.1 pins the protocol of this run; the HTTP/2 run is -Http2.
    $code1 = & curl.exe -s --http1.1 -x "http://127.0.0.1:$Port" --ssl-no-revoke --cacert (Join-Path $caDir 'ca.crt') `
        -H 'Authorization: Bearer mitm-secret-token' https://example.com -o $exampleHtml -w '%{http_code}' --max-time 20
    $code2 = & curl.exe -s --http1.1 -x "http://127.0.0.1:$Port" --ssl-no-revoke --cacert (Join-Path $caDir 'ca.crt') `
        -d 'name=alice&token=abc' https://postman-echo.com/post -o $postJson -w '%{http_code}' --max-time 20
    $code3 = & curl.exe -s --http1.1 -x "http://127.0.0.1:$Port" `
        -D $rewrite302Headers http://rewrite302.example/abc -o NUL -w '%{http_code}' --max-time 20
    $code4 = & curl.exe -s --http1.1 -x "http://127.0.0.1:$Port" --ssl-no-revoke --cacert (Join-Path $caDir 'ca.crt') `
        https://rewritefwd.example/ -o $fwdHtml -w '%{http_code}' --max-time 20
}

$soakRequests = 0
$soakFailures = 0
if ($SoakSec -gt 0) {
    $deadline = (Get-Date).AddSeconds($SoakSec)
    while ((Get-Date) -lt $deadline) {
        $soakCode = & curl.exe -s --http1.1 -x "http://127.0.0.1:$Port" --ssl-no-revoke --cacert (Join-Path $caDir 'ca.crt') `
            -o NUL -w '%{http_code}' --max-time 15 https://example.com
        $soakRequests++
        if ($soakCode -ne '200') { $soakFailures++ }
        Start-Sleep -Seconds 2
    }
    Write-Host ("soak: requests={0} failures={1}" -f $soakRequests, $soakFailures)
}

# Wait for the harness to flush records at the end of its window.
for ($i = 0; $i -lt 600; $i++) {
    if (-not (Get-Process -Id $proc.Id -ErrorAction SilentlyContinue)) { break }
    Start-Sleep -Milliseconds 500
}

$records = @(Get-Content $outFile | Select-Object -Skip 1 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
$problems = New-Object System.Collections.Generic.List[string]
if ($code1 -ne '200') { $problems.Add("curl example.com=$code1") }
if ($code2 -ne '200') { $problems.Add("curl postman-echo=$code2") }
if ($code3 -ne '302') { $problems.Add("curl rewrite302=$code3") }
if ($code4 -ne '200') { $problems.Add("curl rewritefwd=$code4") }
if ($soakFailures -gt 0) { $problems.Add("soak failures=$soakFailures/$soakRequests") }
if (-not (Test-Path $exampleHtml) -or -not (Select-String -Path $exampleHtml -Pattern 'Example Domain' -Quiet)) { $problems.Add('example body not decrypted') }
if (-not (Test-Path $postJson) -or -not (Select-String -Path $postJson -Pattern 'alice' -Quiet)) { $problems.Add('post body not decrypted') }
if (-not (Test-Path $postJson) -or -not (Select-String -Path $postJson -Pattern '"extra":"1"' -Quiet)) { $problems.Add('request body rewrite not applied') }
if (-not (Test-Path $fwdHtml) -or -not (Select-String -Path $fwdHtml -Pattern 'Example Domain' -Quiet)) { $problems.Add('rewritten forward body missing') }
if (-not (Test-Path $rewrite302Headers) -or -not (Select-String -Path $rewrite302Headers -Pattern 'Location: https://example.com/abc' -Quiet)) { $problems.Add('rewrite302 Location wrong') }
if ($records.Count -lt 4) { $problems.Add("records=$($records.Count) < 4") }
else {
    $example = $records | Where-Object { $_.host -eq 'example.com' -and $_.reqHeaders.Authorization } | Select-Object -First 1
    $post = $records | Where-Object { $_.host -eq 'postman-echo.com' } | Select-Object -First 1
    if (-not $example -or $example.status -ne 200 -or $example.tunneled) { $problems.Add('example record not intercepted') }
    if ($example -and $example.reqHeaders.Authorization -ne '***') { $problems.Add('Authorization not masked') }
    $rewrite302 = $records | Where-Object { $_.status -eq 302 } | Select-Object -First 1
    if (-not $rewrite302) { $problems.Add('302 rewrite not captured') }
    $exampleAll = @($records | Where-Object { $_.host -eq 'example.com' })
    if ($exampleAll.Count -lt 2) { $problems.Add("forward rewrite record missing (example.com=$($exampleAll.Count))") }
    if (-not $post -or $post.method -ne 'POST' -or $post.reqBodyFile -eq '') { $problems.Add('POST request body not captured') }
    elseif (-not (Test-Path $post.reqBodyFile) -or -not (Select-String -Path $post.reqBodyFile -Pattern 'extra=1' -Quiet)) { $problems.Add('captured POST body missing rewrite') }
    if (-not $example -or $example.reqHeaders.'X-Hook' -ne 'yes') { $problems.Add('request hook header not applied') }
    if (-not $example -or $example.reqHeaders.'X-Arg' -ne ($argumentMarker + ':7')) { $problems.Add('module [Argument] values did not reach the hook') }
    if (-not (Test-Path $exampleHtml) -or -not (Select-String -Path $exampleHtml -Pattern $marker -Quiet)) { $problems.Add('response hook body not applied') }
    if ($records | Where-Object { $_.hookErrors -and $_.hookErrors.Count -gt 0 }) { $problems.Add('hook reported errors') }
    if ($records | Where-Object { $_.respHeaders.'Set-Cookie' -and $_.respHeaders.'Set-Cookie'[0] -ne '***' }) { $problems.Add('Set-Cookie not masked') }
    foreach ($rec in $records) {
        foreach ($file in @($rec.reqBodyFile, $rec.respBodyFile)) {
            if ($file -and -not (Test-Path $file)) { $problems.Add("missing body $file") }
        }
    }
    if ($Http2) {
        $byName = @{}
        foreach ($result in $h2Results) { $byName[$result.name] = $result }
        # Every HTTPS exchange must have been negotiated as HTTP/2 by the proxy;
        # a proxy that only speaks HTTP/1.1 reports "HTTP/1.1" here.
        foreach ($name in @('example', 'post', 'fwd')) {
            $result = $byName[$name]
            if (-not $result) { $problems.Add("h2 $name produced no result") }
            elseif ($result.proto -ne 'HTTP/2.0') { $problems.Add("h2 $name negotiated $($result.proto), want HTTP/2.0") }
            elseif ($result.err) { $problems.Add("h2 $name error: $($result.err)") }
        }
        if ($byName['302'] -and $byName['302'].proto -ne 'HTTP/1.1') { $problems.Add('plain http rewrite302 is not HTTP/1.1') }
        $burst = $byName['parallel']
        if (-not $burst) { $problems.Add('h2 burst produced no result') }
        else {
            # A failed count of zero is omitted from the JSON, not reported as 0.
            $failedStreams = 0
            if ($burst.PSObject.Properties.Name -contains 'failed') { $failedStreams = [int]$burst.failed }
            if ([int]$burst.ok -ne $Streams -or $failedStreams -ne 0) { $problems.Add("h2 streams=$($burst.ok)/$Streams failed=$failedStreams $($burst.err)") }
            if (@($burst.protos | Where-Object { $_ -ne 'HTTP/2.0' }).Count -gt 0) { $problems.Add("h2 burst protocols: $($burst.protos -join ',')") }
        }
        # One decrypted record per stream of the burst, on top of the two
        # example.com exchanges (direct and rewritten forward).
        if ($exampleAll.Count -lt $Streams + 2) { $problems.Add("h2 stream records missing (example.com=$($exampleAll.Count), want $($Streams + 2))") }
        else {
            # Not $streams: that would overwrite the int parameter $Streams.
            $streamRecords = @($exampleAll | Where-Object { $_.path -like '/?stream=*' })
            if ($streamRecords.Count -ne $Streams) { $problems.Add("h2 stream records=$($streamRecords.Count), want $Streams") }
            if (@($streamRecords | Where-Object { $_.status -ne 200 -or $_.tunneled -or $_.reqHeaders.'X-Hook' -ne 'yes' }).Count -gt 0) { $problems.Add('an h2 stream was not decrypted and hooked like HTTP/1.1') }
        }
    }
    # Every finished exchange is also persisted as `<id>.json` next to the body
    # files: the proxy runs in whichever process started it (VPN extension or UI
    # page) and the two hold separate library instances, so the session detail
    # page reads records from disk. Assert the documents exist, parse, and only
    # reference body files that are still on disk.
    $docs = @(Get-ChildItem $bodyDir -Filter '*.json' -ErrorAction SilentlyContinue)
    if ($docs.Count -lt 1) {
        $problems.Add('no persisted record documents')
    } else {
        $recordIds = @($records | ForEach-Object { $_.id })
        foreach ($doc in $docs) {
            try {
                $parsed = Get-Content $doc.FullName -Raw | ConvertFrom-Json
            } catch {
                $problems.Add("persisted document unreadable: $($doc.Name)")
                continue
            }
            if (-not $parsed.id -or -not $parsed.host) {
                $problems.Add("persisted document without id/host: $($doc.Name)")
                continue
            }
            if ($recordIds -notcontains $parsed.id) { $problems.Add("persisted document $($parsed.id) not among emitted records") }
            foreach ($file in @($parsed.reqBodyFile, $parsed.respBodyFile)) {
                if ($file -and -not (Test-Path $file)) { $problems.Add("persisted document references missing body $file") }
            }
            if ($parsed.reqHeaders -and ($parsed.reqHeaders.PSObject.Properties.Name -contains 'Authorization') -and $parsed.reqHeaders.Authorization -ne '***') {
                $problems.Add("persisted document $($parsed.id) has an unmasked Authorization header")
            }
        }
    }
}

if ($problems.Count -gt 0) {
    Write-Host ('MITM_HOST_FAIL ' + ($problems -join '; '))
    exit 1
}
$docCount = @(Get-ChildItem $bodyDir -Filter '*.json' -ErrorAction SilentlyContinue).Count
$h2Note = ''
if ($Http2) {
    $burst = $h2Results | Where-Object { $_.name -eq 'parallel' } | Select-Object -First 1
    $h2Note = " http2=1 streams=$($burst.ok)/$Streams"
}
Write-Host "MITM_HOST_OK$h2Note records=$($records.Count) documents=$docCount bodies=$((Get-ChildItem $bodyDir -ErrorAction SilentlyContinue).Count) soak=$soakRequests/$soakFailures evidence=$outFile"
exit 0
