# Route-presence probe for the pinned kernel (v1.19.35).
#
# Why this exists: `hub/route/server.go:41` declares `embedMode = false` and only
# `hub/route/patch_android.go` (`//go:build android && cmfa`) ever sets it to true.
# Our artefact is built with `GOOS=linux` and `-tags with_gvisor`, so that file is not
# compiled and **embed mode stays off**. That means `/restart`, `/upgrade*`,
# `PUT|PATCH /configs`, `POST /configs/geo` and `PATCH /rules/disable` are all mounted in
# our `.so` — the opposite of what "disallow ... in embed mode" comments suggest at a
# glance.
#
# This script proves the mounting without side effects: chi answers 405 for a path that is
# mounted but not for that method, and 404 for a path that is not mounted at all. So a
# `GET` against a POST/PUT/PATCH-only route distinguishes the two cases and never executes
# the handler. Nothing here mutates kernel state.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools/probe_routes.ps1
param(
    [int]$Port = 9191,
    [string]$Secret = 'probe-secret',
    [int]$MixedPort = 17890
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
$exe = Join-Path $repoRoot 'build\host\mihomo.exe'
if (-not (Test-Path $exe)) { throw "host kernel missing at $exe; run tools/host_rest_check.ps1 first" }

$probeDir = Join-Path $repoRoot 'build\route-probe'
$homeDir = Join-Path $probeDir 'home'
if (Test-Path $homeDir) { Remove-Item -Recurse -Force $homeDir }
New-Item -ItemType Directory -Force $homeDir | Out-Null

# The probe writes its own config instead of copying config.host.yaml: the shared file pins
# the controller secret and mixed-port that tools/host_rest_check.ps1 needs, and reusing it
# would make the probe fail whenever that check left a kernel listening on the same ports.
$probeConfig = @"
mixed-port: $MixedPort
allow-lan: false
bind-address: 127.0.0.1
mode: rule
log-level: info
ipv6: false

external-controller: 127.0.0.1:$Port
secret: "$Secret"

proxies: []

proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - DIRECT

rules:
  - MATCH,DIRECT
"@
[System.IO.File]::WriteAllText((Join-Path $homeDir 'config.yaml'), $probeConfig, (New-Object System.Text.UTF8Encoding($false)))

$stdout = Join-Path $probeDir 'kernel-stdout.log'
$stderr = Join-Path $probeDir 'kernel-stderr.log'
$proc = Start-Process -FilePath $exe -ArgumentList @('-d', $homeDir) -PassThru -NoNewWindow `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr
$base = "http://127.0.0.1:$Port"
$auth = @{ Authorization = "Bearer $Secret" }

$ready = $false
for ($i = 0; $i -lt 200; $i++) {
    Start-Sleep -Milliseconds 50
    try { $null = Invoke-WebRequest -Uri "$base/version" -Headers $auth -TimeoutSec 1 -UseBasicParsing; $ready = $true; break }
    catch { if ($proc.HasExited) { break } }
}
if (-not $ready) {
    Write-Host 'PROBE_FAILED: kernel did not answer'
    Get-Content $stderr -Tail 20 -ErrorAction SilentlyContinue
    if (-not $proc.HasExited) { $proc.Kill() }
    exit 1
}

# Status of one request. The body is ignored; only the code matters. A thrown
# WebException carries the HTTP status, a transport failure carries none.
function Get-Status([string]$Method, [string]$Path) {
    try {
        $resp = Invoke-WebRequest -Uri ($base + $Path) -Method $Method -Headers $auth -TimeoutSec 5 -UseBasicParsing
        return [int]$resp.StatusCode
    } catch {
        if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode.value__ }
        return -1
    }
}

# Each row: [path, method that is registered, meaning we expect]. The probe sends GET,
# which is deliberately the wrong method for the mutating routes.
$cases = @(
    @{ Path = '/version';           Expect = 200; Note = 'read-only, always mounted' }
    @{ Path = '/configs';           Expect = 200; Note = 'read-only, always mounted' }
    @{ Path = '/proxies';           Expect = 200; Note = 'read-only, always mounted' }
    @{ Path = '/restart';           Expect = 405; Note = 'POST only; 405 proves it is mounted' }
    @{ Path = '/upgrade';           Expect = 405; Note = 'POST only; 405 proves it is mounted' }
    @{ Path = '/upgrade/geo';       Expect = 405; Note = 'POST only; 405 proves it is mounted' }
    @{ Path = '/upgrade/ui';        Expect = 405; Note = 'POST only, outside the embed gate' }
    @{ Path = '/configs/geo';       Expect = 405; Note = 'POST only; mounted when embed mode is off' }
    @{ Path = '/rules/disable';     Expect = 405; Note = 'PATCH only; mounted when embed mode is off' }
    @{ Path = '/debug/gc';          Expect = 404; Note = 'only mounted when isDebug, i.e. log-level debug' }
    @{ Path = '/ui';                Expect = 404; Note = 'only mounted when external-ui is set' }
    @{ Path = '/';                  Expect = 200; Note = 'hello, not in the plan document' }
    @{ Path = '/providers/rules';   Expect = 200; Note = 'list endpoint, not in the plan document' }
)

$rows = New-Object System.Collections.Generic.List[object]
$failures = 0
foreach ($case in $cases) {
    $status = Get-Status 'GET' $case.Path
    $ok = ($status -eq $case.Expect)
    if (-not $ok) { $failures++ }
    $rows.Add([pscustomobject]@{ path = $case.Path; method = 'GET'; status = $status; expected = $case.Expect; ok = $ok; note = $case.Note })
    $mark = if ($ok) { 'ok  ' } else { 'FAIL' }
    Write-Host ("{0} GET {1,-18} status={2,-4} expected={3,-4} {4}" -f $mark, $case.Path, $status, $case.Expect, $case.Note)
}

$report = [pscustomobject]@{
    generatedAt = (Get-Date).ToString('o')
    kernel      = 'v1.19.35'
    buildTags   = 'GOOS=linux GOARCH=arm64 -tags with_gvisor (embed mode NOT compiled in)'
    embedMode   = 'false'
    source      = 'hub/route/server.go:41, hub/route/patch_android.go:1-7'
    results     = $rows
    failures    = $failures
}
$reportPath = Join-Path $probeDir 'route-probe.json'
[System.IO.File]::WriteAllText($reportPath, ($report | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))

if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit(5000) | Out-Null }

if ($failures -gt 0) {
    Write-Host "ROUTE_PROBE_FAILED mismatches=$failures report=$reportPath"
    exit 1
}
Write-Host "ROUTE_PROBE_OK cases=$($cases.Count) report=$reportPath"
exit 0
