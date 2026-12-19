# Host-equivalence check for the three P0 read-only endpoints.
#
# The arm64 .so cannot execute on the Windows development host, and at the time of
# the P0 build no HarmonyOS device was attached (`hdc list targets` printed
# [Empty]). This script therefore builds the *same pinned kernel version* as a
# host binary, starts it with core/config/config.host.yaml, and records the exact
# response shapes of /version, /configs and /proxies plus the authentication
# behaviour. Those recordings prove the API contract the ArkTS layer codes
# against; they are explicitly not a device acceptance record.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools/host_rest_check.ps1
#
param(
    [int]$Port = 9090,
    [string]$Secret = 'host-check-secret',
    [switch]$KeepRunning
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent

# Every assertion below records into $failures instead of only printing: the script used
# to print "FAIL:" and still exit 0, which made a broken run indistinguishable from a
# green one. tools/p0_check.ps1 keys off this exit code.
$failures = @()
function Add-Failure([string]$What) {
    $script:failures += $What
    Write-Host ("FAIL {0}" -f $What)
}

$goExe = Join-Path $repoRoot '.tools\go\bin\go.exe'
if (-not (Test-Path $goExe)) { throw "Go toolchain missing at $goExe" }

$env:GOROOT = Join-Path $repoRoot '.tools\go'
$env:GOPATH = Join-Path $repoRoot '.tools\gopath'
$env:GOMODCACHE = Join-Path $env:GOPATH 'pkg\mod'
$env:GOCACHE = Join-Path $repoRoot '.tools\gocache'
$env:GOTOOLCHAIN = 'local'
$env:GOFLAGS = ''
$tmpRoot = Join-Path $repoRoot '.tools\tmp'
New-Item -ItemType Directory -Force $tmpRoot | Out-Null
$env:GOTMPDIR = $tmpRoot; $env:TEMP = $tmpRoot; $env:TMP = $tmpRoot
$env:PATH = "$env:GOROOT\bin;$env:PATH"

$hostDir = Join-Path $repoRoot 'build\host'
$evidenceDir = Join-Path $repoRoot 'build\evidence'
New-Item -ItemType Directory -Force $hostDir, $evidenceDir | Out-Null
$exe = Join-Path $hostDir 'mihomo.exe'
$srcDir = Join-Path $repoRoot '.tools\src\mihomo'

if (-not (Test-Path $exe)) {
    Write-Host "HOST build kernel from $srcDir"
    Push-Location $srcDir
    try {
        & $goExe build -buildvcs=false -trimpath -ldflags "-X github.com/metacubex/mihomo/constant.Version=v1.19.35" -o $exe .
        if ($LASTEXITCODE -ne 0) { throw "host kernel build failed with exit $LASTEXITCODE" }
    } finally { Pop-Location }
}
Write-Host ("HOST binary {0} bytes={1}" -f $exe, (Get-Item $exe).Length)

# Fresh home directory each run so the timing is comparable and no state leaks.
$homeDir = Join-Path $hostDir 'home'
if (Test-Path $homeDir) { Remove-Item -Recurse -Force $homeDir }
New-Item -ItemType Directory -Force $homeDir | Out-Null
Copy-Item (Join-Path $repoRoot 'core\config\config.host.yaml') (Join-Path $homeDir 'config.yaml') -Force

$stdout = Join-Path $evidenceDir 'host-kernel-stdout.log'
$stderr = Join-Path $evidenceDir 'host-kernel-stderr.log'
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$proc = Start-Process -FilePath $exe -ArgumentList @('-d', $homeDir) -PassThru -NoNewWindow `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr
Write-Host "HOST pid=$($proc.Id)"

$base = "http://127.0.0.1:$Port"
$headers = @{ Authorization = "Bearer $Secret" }
$ready = $false
$firstResponseMs = 0
for ($i = 0; $i -lt 200; $i++) {
    Start-Sleep -Milliseconds 50
    try {
        $null = Invoke-WebRequest -Uri "$base/version" -Headers $headers -TimeoutSec 1 -UseBasicParsing
        $ready = $true
        $firstResponseMs = [int]$sw.Elapsed.TotalMilliseconds
        break
    } catch {
        if ($proc.HasExited) { break }
    }
}
if (-not $ready) {
    Write-Host "HOST_FAILED kernel did not answer /version; stderr tail:"
    Get-Content $stderr -Tail 20 -ErrorAction SilentlyContinue
    if (-not $proc.HasExited) { $proc.Kill() }
    exit 1
}
Write-Host "HOST ready: first authenticated /version answered after $firstResponseMs ms (process start -> first 200)"

function Save([string]$Name, [string]$Uri, [hashtable]$ExtraHeaders) {
    $h = @{}
    foreach ($k in $headers.Keys) { $h[$k] = $headers[$k] }
    if ($ExtraHeaders) { foreach ($k in $ExtraHeaders.Keys) { $h[$k] = $ExtraHeaders[$k] } }
    try {
        $resp = Invoke-WebRequest -Uri $Uri -Headers $h -TimeoutSec 5 -UseBasicParsing
        $path = Join-Path $evidenceDir $Name
        [System.IO.File]::WriteAllText($path, $resp.Content, (New-Object System.Text.UTF8Encoding($false)))
        Write-Host ("ok {0} -> {1} status={2} bytes={3}" -f $Name, $Uri, $resp.StatusCode, $resp.RawContentLength)
        return $resp.Content
    } catch {
        Write-Host ("FAIL: {0} -> {1} : {2}" -f $Name, $Uri, $_.Exception.Message)
        return $null
    }
}

$versionBody = Save 'host-version.json' "$base/version" $null
$configsBody = Save 'host-configs.json' "$base/configs" $null
$proxiesBody = Save 'host-proxies.json' "$base/proxies" $null

foreach ($pair in @(@('version', $versionBody), @('configs', $configsBody), @('proxies', $proxiesBody))) {
    if (-not $pair[1]) { Add-Failure ("GET /{0} returned no body" -f $pair[0]) }
}

# Authentication must be enforced: the same endpoint without the bearer token
# has to be rejected. This is one of the task book's security gates.
$unauth = $null
try {
    $unauth = Invoke-WebRequest -Uri "$base/version" -TimeoutSec 5 -UseBasicParsing
    Add-Failure ("/version answered without a secret (status {0}); the controller must not be anonymous" -f $unauth.StatusCode)
} catch {
    $code = $_.Exception.Response.StatusCode.value__
    if ($code -eq 401) { Write-Host "ok /version without secret rejected with status 401" }
    else { Add-Failure ("/version without a secret answered {0} instead of 401" -f $code) }
}

if ($versionBody) {
    $v = $versionBody | ConvertFrom-Json
    Write-Host "DATA version=$($v.version) meta=$($v.meta)"
    if (-not $v.version) { Add-Failure '/version carries no version field' }
    if ($v.meta -ne $true) { Add-Failure ("/version reports meta={0}, expected true" -f $v.meta) }
}
if ($configsBody) {
    $c = $configsBody | ConvertFrom-Json
    $configKeys = @($c.PSObject.Properties.Name)
    Write-Host "DATA configs keys: $(($configKeys | Sort-Object) -join ',')"
    # These keys are what app/ets/core/MihomoController.ets and the P1 screens read.
    foreach ($key in @('mode', 'port', 'mixed-port', 'log-level', 'tun')) {
        if ($configKeys -notcontains $key) { Add-Failure ("/configs lost the '{0}' key" -f $key) }
    }
    # GET /configs renders executor.GetGeneral() (config/config.go:48 -> Inbound at :73),
    # which deliberately excludes the controller block: neither the endpoint nor the
    # secret is echoed. The UI therefore has to take both from its own preferences, and
    # this assertion keeps anyone from "helpfully" reading them back out of the kernel.
    foreach ($absent in @('external-controller', 'external-controller-cors', 'secret')) {
        if ($configKeys -contains $absent) { Add-Failure ("/configs echoes '{0}'; the controller block must not be rendered" -f $absent) }
    }
    # tun.stack is the TUNStack enum marshalled through MarshalText (constant/tun.go:35-52).
    # It is 'Mips' here because config.host.yaml omits `tun:` and RawTun defaults to
    # C.TunMips (config/config.go:550); the device template pins gvisor explicitly. Record
    # the observed value instead of demanding gvisor, so this stays a host check.
    Write-Host ("DATA configs tun.enable={0} tun.stack={1}" -f $c.tun.enable, $c.tun.stack)
    if (-not $c.tun.stack) { Add-Failure '/configs reports no tun.stack' }
    if ($c.tun.enable -ne $false) { Add-Failure '/configs claims TUN is enabled on the host, which has no file descriptor' }
}
if ($proxiesBody) {
    $p = $proxiesBody | ConvertFrom-Json
    $names = @($p.proxies.PSObject.Properties.Name)
    Write-Host "DATA proxies count=$($names.Count) names=$($names -join ',')"
    if ($names.Count -lt 2) { Add-Failure ("/proxies returned {0} entries; the selector tree is missing" -f $names.Count) }
    if ($names -notcontains 'GLOBAL') { Add-Failure '/proxies has no GLOBAL group' }
}

if (-not $KeepRunning) {
    $proc.Kill()
    $proc.WaitForExit(5000) | Out-Null
    Write-Host "HOST stopped exitCode=$($proc.ExitCode)"
}
[System.IO.File]::WriteAllText((Join-Path $evidenceDir 'host-timing.json'),
    (@{ firstResponseMs = $firstResponseMs; binaryBytes = (Get-Item $exe).Length } | ConvertTo-Json),
    (New-Object System.Text.UTF8Encoding($false)))

if ($failures.Count -gt 0) {
    Write-Host ''
    Write-Host ("HOST_REST_CHECK_FAILED failed={0}" -f $failures.Count)
    foreach ($failure in $failures) { Write-Host ("  - " + $failure) }
    exit 1
}
Write-Host 'HOST_REST_CHECK_OK'
exit 0
