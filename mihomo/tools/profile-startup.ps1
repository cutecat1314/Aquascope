# P1 #1 host baseline: cold-start wall clock, Go package-init trace and pprof probe.
#
# The device baseline still needs hardware: GODEBUG is read from the process
# environment, which the ArkTS host cannot set for the in-app c-shared kernel. This
# script measures the same kernel source on the Windows build (amd64) so the init
# profile and the controller-ready wall clock exist as a reproducible baseline
# before a device run. Numbers are host-only; the device arm64 table stays pending.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\profile-startup.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\profile-startup.ps1 -Runs 5 -KernelExe build\tmp\mcp-kernel\mihomo.exe
#
# Exit code: 0 = baseline recorded, 1 = kernel/exe problem (no numbers are invented).
param(
    [string]$KernelExe = '',
    [int]$Runs = 5,
    [int]$Port = 19191,
    [string]$WorkDir = '',
    [string]$OutDir = '',
    [string]$Secret = 'profile-startup-secret',
    [int]$ReadyTimeoutMs = 20000
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if (-not $KernelExe) {
    $KernelExe = Join-Path $repo 'build/tmp/mcp-kernel/mihomo.exe'
    if (-not (Test-Path $KernelExe)) {
        $KernelExe = Join-Path $repo 'build/tmp/mcp-kernel-dev/mihomo.exe'
    }
}
if (-not (Test-Path $KernelExe)) { throw "kernel exe not found: $KernelExe (build it first, see docs/P5-MCP-20261217.md 5.1)" }
if ($Runs -lt 1) { throw '-Runs must be >= 1' }
if (-not $WorkDir) { $WorkDir = Join-Path $repo 'build/tmp/startup-profile' }
if (-not $OutDir) { $OutDir = Join-Path $repo ('build/device-evidence/startup-profile-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$workAbs = (Resolve-Path $WorkDir).Path
$exeAbs = (Resolve-Path $KernelExe).Path

function Get-FreePort([int]$preferred) {
    for ($p = $preferred; $p -lt $preferred + 50; $p++) {
        $busy = Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue
        if (-not $busy) { return $p }
    }
    throw 'no free port found'
}

$port = Get-FreePort $Port
$mixed = Get-FreePort 17890
$configLines = @(
    'mixed-port: ' + $mixed
    'allow-lan: false'
    "external-controller: 127.0.0.1:$port"
    "secret: $Secret"
    'mode: rule'
    'log-level: warning'
    'proxies:'
    '  - {name: "LocalSocks", type: socks5, server: 127.0.0.1, port: 9, udp: false}'
    'proxy-groups:'
    '  - {name: "Proxy", type: select, proxies: ["DIRECT", "REJECT"]}'
    'rules:'
    '  - MATCH,DIRECT'
)
$configPath = Join-Path $workAbs 'config.yaml'
[IO.File]::WriteAllLines($configPath, $configLines)

function Invoke-ControllerProbe([int]$port, [string]$path) {
    try {
        $r = Invoke-WebRequest -Uri "http://127.0.0.1:$port$path" -Headers @{ Authorization = "Bearer $Secret" } `
            -TimeoutSec 3 -UseBasicParsing
        return [ordered]@{ status = [int]$r.StatusCode; body = [string]$r.Content }
    }
    catch {
        $status = 0
        if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
        return [ordered]@{ status = $status; body = '' }
    }
}

$rows = @()
$pprofSupported = $null
for ($i = 1; $i -le $Runs; $i++) {
    $errLog = Join-Path $workAbs ("init-trace-$i.log")
    $outLog = Join-Path $workAbs ("stdout-$i.log")
    $env:GODEBUG = 'inittrace=1'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath $exeAbs -ArgumentList @('-d', $workAbs, '-f', $configPath) -PassThru `
        -RedirectStandardError $errLog -RedirectStandardOutput $outLog -WindowStyle Hidden
    $env:GODEBUG = ''
    $readyMs = -1
    $version = ''
    $cpu500 = -1
    $ws500 = -1
    $sampleAtMs = -1
    $sampledAt500 = $false
    while ($sw.ElapsedMilliseconds -lt $ReadyTimeoutMs) {
        if (-not $sampledAt500 -and $sw.ElapsedMilliseconds -ge 500) {
            try {
                $proc = Get-CimInstance Win32_Process -Filter ("ProcessId=$($p.Id)") -ErrorAction Stop
                if ($proc) {
                    $cpu500 = [math]::Round(($proc.UserModeTime + $proc.KernelModeTime) / 10000.0, 1)
                    $ws500 = [int64]$proc.WorkingSetSize
                    $sampleAtMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 0)
                }
            }
            catch { }
            $sampledAt500 = $true
        }
        $probe = Invoke-ControllerProbe $port '/version'
        if ($probe.status -eq 200 -and $probe.body) {
            $readyMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
            $parsed = $null
            try { $parsed = $probe.body | ConvertFrom-Json } catch { }
            if ($parsed) { $version = [string]$parsed.version }
            break
        }
        if ($p.HasExited) { break }
        Start-Sleep -Milliseconds 20
    }
    # A very fast run can reach the controller before the 500 ms mark is evaluated at the
    # loop top; sample right after ready instead and record the real sample time.
    if (-not $sampledAt500) {
        try {
            $proc = Get-CimInstance Win32_Process -Filter ("ProcessId=$($p.Id)") -ErrorAction Stop
            if ($proc) {
                $cpu500 = [math]::Round(($proc.UserModeTime + $proc.KernelModeTime) / 10000.0, 1)
                $ws500 = [int64]$proc.WorkingSetSize
                $sampleAtMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 0)
            }
        }
        catch { }
    }
    $sw.Stop()
    # P1 #2 evidence: once the controller answers, inspect the kernel's own sockets. A
    # startup path with hidden subscription/DNS probes would show non-loopback remote
    # connections here.
    $connRows = @()
    try {
        $conns = @(Get-NetTCPConnection -OwningProcess $p.Id -ErrorAction SilentlyContinue)
        foreach ($c in $conns) {
            $connRows += [ordered]@{
                state  = [string]$c.State
                local  = ([string]$c.LocalAddress) + ':' + $c.LocalPort
                remote = ([string]$c.RemoteAddress) + ':' + $c.RemotePort
            }
        }
    }
    catch { }
    $externalRemotes = @($connRows | Where-Object { $_.remote -notmatch '^(127\.0\.0\.1|0\.0\.0\.0|::1|::):' }).Count
    if ($null -eq $pprofSupported) {
        $pp = Invoke-ControllerProbe $port '/debug/pprof/'
        $pprofSupported = ($pp.status -eq 200)
        $rows += $null
        $rows = @($rows | Where-Object { $_ -ne $null })
        Write-Output ("PPROF probe /debug/pprof/ -> {0}" -f $pp.status)
    }
    if (-not $p.HasExited) { [void]$p.Kill() }
    $p.WaitForExit(3000) | Out-Null

    # Go 1.24 inittrace prints one line per package with a running "@<offset> ms" since
    # process start, so the last offset is the total package-init completion time; it is
    # not a per-package duration and must not be summed.
    $initDoneMs = -1
    $initPackages = 0
    if (Test-Path $errLog) {
        $initLines = @(Get-Content $errLog | Where-Object { $_ -match '^init\s' })
        $initPackages = $initLines.Count
        foreach ($line in $initLines) {
            if ($line -match '@([0-9.]+)\s*ms') { $initDoneMs = [math]::Max($initDoneMs, [double]$matches[1]) }
        }
        if ($initLines.Count -gt 0) { $initLines | Set-Content -Path (Join-Path $OutDir "init-trace-$i.log") -Encoding UTF8 }
    }

    $rows += [ordered]@{
        run               = $i
        kernelVersion     = $version
        controllerReadyMs = $readyMs
        initPackages      = $initPackages
        initDoneMs        = $initDoneMs
        cpuAt500ms        = $cpu500
        workingSetAt500ms = $ws500
        sampleAtMs        = $sampleAtMs
        socketCount       = $connRows.Count
        externalRemotes   = $externalRemotes
        sockets           = $connRows
        exitedEarly       = $p.HasExited
    }
    Write-Output ("RUN {0}: ready={1}ms version={2} initDone={3}ms pkgs={4} cpu500={5}ms ws500={6}MB" -f `
        $i, $readyMs, $version, $initDoneMs, $initPackages, $cpu500, [math]::Round($ws500 / 1MB, 1))
    Write-Output ("RUN {0}: sampleAt={1}ms sockets={2} externalRemotes={3}" -f $i, $sampleAtMs, $connRows.Count, $externalRemotes)
    Start-Sleep -Milliseconds 400
}

$readyValues = @($rows | Where-Object { $_.controllerReadyMs -ge 0 } | ForEach-Object { $_.controllerReadyMs })
$summary = [ordered]@{
    item        = 'startup-profile'
    at          = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')
    kernelExe   = $exeAbs
    kernelSha256 = (Get-FileHash $exeAbs -Algorithm SHA256).Hash
    platform    = 'windows-amd64 (host baseline; device arm64 baseline still pending)'
    runs        = $Runs
    config      = $configPath
    readyMsValues = $readyValues
    readyMsMin  = if ($readyValues.Count) { ($readyValues | Measure-Object -Minimum).Minimum } else { -1 }
    readyMsMax  = if ($readyValues.Count) { ($readyValues | Measure-Object -Maximum).Maximum } else { -1 }
    readyMsAvg  = if ($readyValues.Count) { [math]::Round((($readyValues | Measure-Object -Average).Average), 1) } else { -1 }
    pprofSupported = $pprofSupported
    rows        = $rows
    note        = 'GODEBUG=inittrace=1 per run; wall clock = process spawn -> first 200 on /version; shell overhead included; inittrace @ offsets are cumulative, not per-package durations.'
}
$jsonPath = Join-Path $OutDir 'startup-profile.json'
$summary | ConvertTo-Json -Depth 5 | Set-Content -Path $jsonPath -Encoding UTF8

if ($readyValues.Count -eq 0) {
    Write-Output 'STARTUP_PROFILE_FAILED no run reached the controller'
    exit 1
}
Write-Output ('STARTUP_PROFILE_OK {0} runs, ready {1}..{2} ms (avg {3} ms), pprof={4}' -f `
    $Runs, $summary.readyMsMin, $summary.readyMsMax, $summary.readyMsAvg, $summary.pprofSupported)
Write-Output ("EVIDENCE {0}" -f $jsonPath)
exit 0
