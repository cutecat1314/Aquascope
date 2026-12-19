param(
  [string]$KernelExe = "",
  [int]$Runs = 5,
  [int]$ControllerPort = 19193,
  [string]$Secret = "churn-test",
  [string]$OutDir = ""
)

# Kernel restart churn check: start/stop the real kernel 5 times in a row and
# assert that every cycle reaches a healthy controller and releases the port.
# Evidence for the "restart storm / 5 consecutive switches must not soft-lock"
# acceptance item, on the same kernel source the device ships.

$ErrorActionPreference = "Stop"
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
if ([string]::IsNullOrWhiteSpace($KernelExe)) {
  $KernelExe = Join-Path $repoRoot "build\tmp\mcp-kernel\mihomo.exe"
}

function Fail([string]$Message) {
  try { Get-Process -Name mihomo -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue } catch {}
  Write-Output "churn: $Message"
  exit 2
}

if (-not (Test-Path $KernelExe)) { Fail "kernel exe not found: $KernelExe" }
if ($Runs -lt 1) { Fail "runs must be >= 1" }

if ([string]::IsNullOrWhiteSpace($OutDir)) {
  $OutDir = Join-Path $repoRoot ("build\device-evidence\kernel-churn-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$homeDir = Join-Path $OutDir "home"
New-Item -ItemType Directory -Force -Path $homeDir | Out-Null

$config = @"
mixed-port: 0
allow-lan: false
mode: rule
log-level: warning
external-controller: 127.0.0.1:$ControllerPort
secret: "$Secret"
proxies: []
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - DIRECT
      - REJECT
rules:
  - MATCH,Proxy
"@
$configPath = Join-Path $homeDir "config.yaml"
[System.IO.File]::WriteAllText($configPath, $config, (New-Object System.Text.UTF8Encoding($false)))
$header = @{ Authorization = "Bearer $Secret" }
$base = "http://127.0.0.1:$ControllerPort"

function Wait-Healthy([int]$TimeoutMs) {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
    try {
      $resp = Invoke-WebRequest -UseBasicParsing -Uri "$base/version" -Headers $header -TimeoutSec 1
      if ($resp.StatusCode -eq 200) { return $true }
    } catch {
    }
    Start-Sleep -Milliseconds 100
  }
  return $false
}

function Wait-PortClosed([int]$TimeoutMs) {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
    $tcp = New-Object System.Net.Sockets.TcpClient
    try {
      $tcp.Connect("127.0.0.1", $ControllerPort)
      $tcp.Close()
    } catch {
      return $true
    }
    Start-Sleep -Milliseconds 100
  }
  return $false
}

$cycles = New-Object System.Collections.ArrayList
for ($i = 1; $i -le $Runs; $i++) {
  $stdout = Join-Path $OutDir "run-$i.out.log"
  $stderr = Join-Path $OutDir "run-$i.err.log"
  $timer = [System.Diagnostics.Stopwatch]::StartNew()
  $proc = Start-Process -FilePath $KernelExe -ArgumentList @("-d", $homeDir, "-f", $configPath) `
    -PassThru -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr
  $ready = Wait-Healthy 15000
  if (-not $ready) {
    try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch {}
    Fail "run ${i}: controller did not become healthy"
  }
  $readyMs = $timer.ElapsedMilliseconds
  $duplicateBlocked = $null
  try {
    $version = Invoke-WebRequest -UseBasicParsing -Uri "$base/version" -Headers $header -TimeoutSec 2
    $versionJson = $version.Content | ConvertFrom-Json
    $proxies = Invoke-WebRequest -UseBasicParsing -Uri "$base/proxies/Proxy" -Headers $header -TimeoutSec 2
    $proxyJson = $proxies.Content | ConvertFrom-Json
    $memberCount = @($proxyJson.all).Count
    if ($memberCount -ne 2) { Fail "run ${i}: selector Proxy should expose 2 members, got $memberCount" }
  } catch {
    Fail "run ${i}: controller query failed: $($_.Exception.Message)"
  }
  if ($i -eq 1) {
    # Duplicate-listener injection: a second kernel launched against the same
    # controller port must not steal it (mihomo logs the bind failure and keeps
    # running without a controller), and the first kernel must stay healthy.
    $dupOut = Join-Path $OutDir "duplicate.out.log"
    $dupErr = Join-Path $OutDir "duplicate.err.log"
    $dup = Start-Process -FilePath $KernelExe -ArgumentList @("-d", $homeDir, "-f", $configPath) `
      -PassThru -WindowStyle Hidden -RedirectStandardOutput $dupOut -RedirectStandardError $dupErr
    Start-Sleep -Seconds 6
    try {
      $still = Invoke-WebRequest -UseBasicParsing -Uri "$base/version" -Headers $header -TimeoutSec 2
      if ($still.StatusCode -ne 200) { Fail "duplicate listener: first kernel stopped answering" }
    } catch {
      Fail "duplicate listener: first kernel stopped answering: $($_.Exception.Message)"
    }
    Stop-Process -Id $dup.Id -Force -ErrorAction SilentlyContinue
    $dup.WaitForExit(5000) | Out-Null
    Start-Sleep -Milliseconds 800
    try {
      $still = Invoke-WebRequest -UseBasicParsing -Uri "$base/version" -Headers $header -TimeoutSec 2
      if ($still.StatusCode -ne 200) { Fail "duplicate listener: first kernel broke after duplicate was killed" }
    } catch {
      Fail "duplicate listener: first kernel broke after duplicate was killed: $($_.Exception.Message)"
    }
    $duplicateBlocked = $true
    Write-Output ("duplicate listener: second kernel (pid {0}) did not steal the controller; first kernel healthy" -f $dup.Id)
  }
  Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
  $proc.WaitForExit(5000) | Out-Null
  $closed = Wait-PortClosed 5000
  if (-not $closed) { Fail "run ${i}: port $ControllerPort still open after stop" }
  $cycles.Add([pscustomobject]@{ run = $i; readyMs = $readyMs; version = $versionJson.version; members = $memberCount; portReleased = $closed; duplicateBlocked = $duplicateBlocked }) | Out-Null
  Write-Output ("run {0}: ready version={1} members={2} portReleased={3}" -f $i, $versionJson.version, $memberCount, $closed)
}

$summary = [pscustomobject]@{
  kernelExe = (Resolve-Path $KernelExe).Path
  runs = @($cycles)
  result = "pass"
  checkedAt = (Get-Date).ToString("o")
}
[System.IO.File]::WriteAllText((Join-Path $OutDir "churn.json"), ($summary | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
Write-Output ("KERNEL_CHURN_OK runs={0} evidence={1}" -f $Runs, $OutDir)
exit 0
