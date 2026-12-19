# Host verification of the optional upstream chain (Config.Upstream) of the MITM
# proxy core (mihomo/mitm).
#
# A local double hop proves where the egress goes: a TLS origin under a name only
# the relay can resolve (origin.test), an HTTP CONNECT relay in front of it, and
# the proxy in front of the relay. Four runs, all on loopback, no outbound network:
#
#   via     upstream = relay               200 decrypted; the relay and the origin both logged it
#   refuse  relay answers 403              502; the record names the chain; the origin is untouched
#   direct  no upstream                    502 dial failure: only the relay can resolve origin.test,
#                                          so the success of `via` cannot have been a direct dial
#   loop    relay chains back to the proxy 502; two records (routed-back handshake, failed chain); no recursion
#
# Exit code: 0 = MITM_UPSTREAM_OK, 1 = MITM_UPSTREAM_FAIL with the problems listed.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\verify-mitm-upstream-host.ps1

param(
    [int]$OriginPort = 18971,
    [int]$RelayPort = 18972,
    [int]$Port = 18973
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location $root

$go = Join-Path $root 'mihomo\.tools\go\bin\go.exe'
if (-not (Test-Path $go)) { Write-Host 'MITM_UPSTREAM_FAIL no go toolchain'; exit 1 }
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

$work = Join-Path $root 'build\tmp\mitm-chain'
$caDir = Join-Path $work 'ca'
$bodyDir = Join-Path $work 'bodies'
$originCert = Join-Path $work 'origin.crt'
$originLog = Join-Path $work 'origin.log'
$relayLog = Join-Path $work 'relay.log'
$stopFile = Join-Path $work 'stop'
$exe = Join-Path $root 'build\tmp\mitm-host.exe'
if (Test-Path $work) { Remove-Item -Recurse -Force $work }
New-Item -ItemType Directory -Force $bodyDir | Out-Null

Push-Location (Join-Path $root 'mihomo\mitm')
try {
    & $go build -o $exe . 2>&1 | Out-Host
} finally { Pop-Location }
if (-not (Test-Path $exe)) { Write-Host 'MITM_UPSTREAM_FAIL build failed'; exit 1 }

function Start-Harness([string[]]$HarnessArguments, [string]$OutFile) {
    $process = Start-Process -FilePath $exe -ArgumentList $HarnessArguments -RedirectStandardOutput $OutFile -PassThru -WindowStyle Hidden
    for ($i = 0; $i -lt 100; $i++) {
        if ((Test-Path $OutFile) -and (Select-String -Path $OutFile -Pattern 'READY' -Quiet)) { break }
        if ($process.HasExited) { break }
        Start-Sleep -Milliseconds 100
    }
    return $process
}

function Stop-Harness($Process) {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue }
}

function Get-LogLines([string]$Path) {
    if (Test-Path $Path) { return @(Get-Content $Path | Where-Object { $_.Trim() }) }
    return @()
}

$originProcess = Start-Harness @('-origin', '-origin-listen', "127.0.0.1:$OriginPort", '-cert-out', $originCert, '-log', $originLog) (Join-Path $work 'origin.out')
$relayProcess = $null
$problems = New-Object System.Collections.Generic.List[string]

try {
    foreach ($run in @('via', 'refuse', 'direct', 'loop')) {
        $originBefore = (Get-LogLines $originLog).Count
        $relayBefore = (Get-LogLines $relayLog).Count
        if ($run -ne 'direct') {
            $relayArguments = @('-relay', '-relay-listen', "127.0.0.1:$RelayPort", '-map', "origin.test=127.0.0.1:$OriginPort", '-log', $relayLog)
            if ($run -eq 'refuse') { $relayArguments += '-refuse' }
            if ($run -eq 'loop') { $relayArguments += @('-redirect', "127.0.0.1:$Port") }
            $script:relayProcess = Start-Harness $relayArguments (Join-Path $work "$run-relay.out")
        }
        Remove-Item -Force $stopFile -ErrorAction SilentlyContinue

        $proxyArguments = @('-listen', "127.0.0.1:$Port", '-ca', $caDir, '-capture', $bodyDir, '-upstream-ca', $originCert, '-for', '60s', '-stop-file', $stopFile)
        if ($run -eq 'via' -or $run -eq 'refuse' -or $run -eq 'loop') { $proxyArguments += @('-upstream', "http://127.0.0.1:$RelayPort") }
        $proxyOut = Join-Path $work "$run-proxy.out"
        $proxyProcess = Start-Harness $proxyArguments $proxyOut

        $bodyFile = Join-Path $work "$run.body"
        # curl hands the name to the proxy (CONNECT origin.test:...); it does not
        # resolve it, only the relay can.
        $ErrorActionPreference = 'Continue'
        $code = & curl.exe -s --http1.1 -x "http://127.0.0.1:$Port" --ssl-no-revoke --cacert (Join-Path $caDir 'ca.crt') `
            "https://origin.test:$OriginPort/$run" -o $bodyFile -w '%{http_code}' --max-time 30
        $ErrorActionPreference = 'Stop'
        # The record of a 200 is stored once the body has been written.
        Start-Sleep -Milliseconds 800
        New-Item -ItemType File -Force -Path $stopFile | Out-Null
        for ($i = 0; $i -lt 100 -and -not $proxyProcess.HasExited; $i++) { Start-Sleep -Milliseconds 100 }
        Stop-Harness $proxyProcess
        Stop-Harness $script:relayProcess

        $body = ''
        if (Test-Path $bodyFile) { $body = Get-Content $bodyFile -Raw }
        $records = @()
        if (Test-Path $proxyOut) {
            $records = @(Get-Content $proxyOut | Select-Object -Skip 1 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
        }
        # A proxy process loads the documents of earlier runs from the capture
        # directory, so each run reads its own exchange by path (and, for the
        # loop, the routed-back handshake it caused).
        $runRecords = @($records | Where-Object { $_.path -eq "/$run" -or ($run -eq 'loop' -and $_.method -eq 'CONNECT') })
        $last = $runRecords | Where-Object { $_.path -eq "/$run" } | Select-Object -Last 1
        $relayLines = @((Get-LogLines $relayLog) | Select-Object -Skip $relayBefore)
        $originLines = @((Get-LogLines $originLog) | Select-Object -Skip $originBefore)
        Write-Host ("{0,-7} curl={1} records={2} relay={3} origin={4} error={5}" -f $run, $code, $runRecords.Count, $relayLines.Count, $originLines.Count, $last.error)

        switch ($run) {
            'via' {
                if ($code -ne '200') { $problems.Add("via: curl=$code, want 200") }
                if (-not $body.StartsWith('UPSTREAM-ORIGIN-OK /via')) { $problems.Add("via: body is not the origin's: $body") }
                if (-not $last -or $last.status -ne 200 -or $last.tunneled -or $last.error) { $problems.Add("via: record is not a clean decrypted exchange: $($last | ConvertTo-Json -Compress)") }
                if (-not ($relayLines | Where-Object { $_ -eq "CONNECT origin.test:$OriginPort -> 127.0.0.1:$OriginPort" })) { $problems.Add("via: the relay was not asked for origin.test: $($relayLines -join ' | ')") }
                if (-not ($originLines | Where-Object { $_ -like 'GET /via *' })) { $problems.Add('via: the origin did not receive the request') }
            }
            'refuse' {
                if ($code -ne '502') { $problems.Add("refuse: curl=$code, want 502") }
                if (-not $last -or $last.error -notlike 'proxy chain *') { $problems.Add("refuse: the record does not name the chain: $($last.error)") }
                if ($originLines.Count -ne 0) { $problems.Add("refuse: the origin was reached $($originLines.Count) time(s) although the upstream refused") }
            }
            'direct' {
                if ($code -ne '502') { $problems.Add("direct: curl=$code, want 502 (nothing but the relay can resolve origin.test)") }
                if (-not $last -or $last.error -notlike 'dial:*') { $problems.Add("direct: expected a plain dial failure, got: $($last.error)") }
                if ($originLines.Count -ne 0) { $problems.Add('direct: the origin was reached without an upstream') }
                if ($relayLines.Count -ne 0) { $problems.Add('direct: a run without upstream consulted the relay') }
            }
            'loop' {
                if ($code -ne '502') { $problems.Add("loop: curl=$code, want 502") }
                if ($runRecords.Count -ne 2) { $problems.Add("loop: records=$($runRecords.Count), want exactly 2 (routed-back handshake, failed chain)") }
                if (@($runRecords | Where-Object { $_.error -like 'client tls handshake:*' }).Count -ne 1) { $problems.Add('loop: the routed-back connection did not fail its handshake') }
                if (@($runRecords | Where-Object { $_.error -like 'proxy chain tls handshake:*' }).Count -ne 1) { $problems.Add("loop: the chain failure is not recorded: $(($runRecords | ForEach-Object { $_.error }) -join ' | ')") }
                if ($originLines.Count -ne 0) { $problems.Add('loop: the origin was reached although the chain leads back to the proxy') }
            }
        }
    }
} finally {
    Stop-Harness $relayProcess
    Stop-Harness $originProcess
}

if ($problems.Count -gt 0) {
    Write-Host ('MITM_UPSTREAM_FAIL ' + ($problems -join '; '))
    exit 1
}
$docCount = @(Get-ChildItem $bodyDir -Filter '*.json' -ErrorAction SilentlyContinue).Count
Write-Host "MITM_UPSTREAM_OK via=200 refuse=502 direct=502 loop=502 relay=$((Get-LogLines $relayLog).Count) origin=$((Get-LogLines $originLog).Count) documents=$docCount evidence=$work"
exit 0
