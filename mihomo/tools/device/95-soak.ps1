# P1 #9 / P3 #4/#7/#9: device soak that samples the VPN extension's memory while the
# system browser keeps opening pages through the VPN TUN.
#
# Signals:
#  - `hidumper --mem <pid>` gives the PSS total of the VPN extension process, which hosts
#    the Go kernel (the UI process does not run it);
#  - `/proc/<pid>/status` gives VmRSS / VmHWM / Threads without extra tooling;
#  - the controller `/connections` body gives cumulative download/upload byte counters.
#    Its `memory` field is 0 with this kernel build and is not used as evidence.
#
# The verdict is deliberately narrow: bounded PSS growth over the measured window, no VPN
# process restart and no controller error. It says nothing about traffic this script did
# not generate; byte counters are recorded so the claim stays scoped.
param(
    [string]$HdcPath = '',
    [string]$BundleName = 'com.aquascope.app',
    [string]$EvidenceDir = '',
    [int]$DurationSec = 600,
    [int]$IntervalSec = 5,
    [int]$TrafficIntervalSec = 30,
    [int]$LocalPort = 19090,
    [int]$MaxGrowthKb = 16384,
    [int]$MaxPeakGrowthKb = 49152,
    [string[]]$Urls = @('https://cloudflare-quic.com/', 'https://speed.cloudflare.com/')
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. "$PSScriptRoot/lib.ps1"
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root $root -Label 'soak' }
New-Item -ItemType Directory -Force -Path $EvidenceDir | Out-Null
$hdc = Resolve-Hdc -HdcPath $HdcPath
$targets = @()
if ($hdc) { $targets = Get-HdcTargets -Hdc $hdc }
$code = Assert-DevicePrerequisites -Item 'soak' -Dir $EvidenceDir -Hdc $hdc -Targets $targets -BundleName $BundleName
if ($code -ne 0) { exit $code }

function Get-ProcessPids {
    param([string]$Hdc, [string]$Bundle)
    $ps = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'ps', '-ef')
    $main = @(); $vpn = @()
    foreach ($line in @($ps.Lines)) {
        $parts = @($line -split '\s+' | Where-Object { $_ -ne '' })
        if ($parts.Count -lt 2) { continue }
        $name = $parts[$parts.Count - 1]
        if ($name -eq $Bundle) { $main += [int]$parts[1] }
        elseif ($name -eq ($Bundle + ':vpn')) { $vpn += [int]$parts[1] }
    }
    return @{ Main = $main; Vpn = $vpn }
}

function Get-ProcMemory {
    param([string]$Hdc, [int]$ProcessId)
    if (-not $ProcessId) { return $null }
    $status = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'cat', "/proc/$ProcessId/status")
    $rssKb = $null; $hwmKb = $null; $swapKb = $null; $threads = $null
    foreach ($line in @($status.Lines)) {
        if ($line -match '^VmRSS:\s+(\d+)\s+kB') { $rssKb = [long]$matches[1] }
        elseif ($line -match '^VmHWM:\s+(\d+)\s+kB') { $hwmKb = [long]$matches[1] }
        elseif ($line -match '^VmSwap:\s+(\d+)\s+kB') { $swapKb = [long]$matches[1] }
        elseif ($line -match '^Threads:\s+(\d+)') { $threads = [int]$matches[1] }
    }
    $mem = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'hidumper', '--mem', "$ProcessId")
    $pssKb = $null
    foreach ($line in @($mem.Lines)) {
        if ($line -match '^\s*Total\s+(\d+)\s') { $pssKb = [long]$matches[1]; break }
    }
    return @{ pid = $ProcessId; pssKb = $pssKb; rssKb = $rssKb; hwmKb = $hwmKb; swapKb = $swapKb; threads = $threads }
}

function Get-Median {
    param([double[]]$Values)
    $sorted = @($Values | Sort-Object)
    if ($sorted.Count -eq 0) { return $null }
    $mid = [int][math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2 -eq 1) { return [double]$sorted[$mid] }
    return ([double]$sorted[$mid - 1] + [double]$sorted[$mid]) / 2
}

function Invoke-SoakTraffic {
    param([string]$Hdc, [string]$Url)
    $wake = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'power-shell', 'wakeup')
    $launch = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'aa', 'start', '-b', 'com.huawei.hmos.browser', '-a', 'MainAbility', '-U', $Url)
    $text = ($launch.Lines -join ' ')
    return @{ url = $Url; at = (Get-Date -Format 'HH:mm:ss'); wakeExit = $wake.ExitCode; exit = $launch.ExitCode; started = ($text -match 'start ability successfully'); output = $text }
}

Get-ForwardedPort -Hdc $hdc -LocalPort $LocalPort | Out-Null
$started = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
if (-not $started.Ready) {
    # A locked device refuses the ability start (10106102). Wake and perform the same
    # upward fling a user does on the lock screen, then retry once. Measured on
    # 5MT0226331013880: `power-shell wakeup` alone left the keyguard in place.
    Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'power-shell', 'wakeup') | Out-Null
    Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'uitest', 'uiInput', 'dircFling', '2', '2000') | Out-Null
    Start-Sleep -Milliseconds 800
    $started = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
}
if (-not $started.Ready) {
    $result = New-ItemResult -Item 'soak' -Status 'blocked' -Reason ("Debug start did not become ready: " + $started.Reason)
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    Write-Output ("SOAK_BLOCKED " + $started.Reason)
    exit 2
}
$secret = $started.Secret
Write-Output ("SOAK_START duration={0}s interval={1}s trafficEvery={2}s" -f $DurationSec, $IntervalSec, $TrafficIntervalSec)

$runStarted = Get-Date
$deadline = $runStarted.AddSeconds($DurationSec)
$tick = $runStarted
$nextTraffic = $runStarted
$trafficCount = 0
$trafficLog = @()
$samples = @()
$controllerFailures = 0
$missingVpnSamples = 0
$vpnRestarts = 0
$firstVpnPid = $null
$lastDownload = $null
$lastUpload = $null
$iterationErrors = @()
$urlIndex = 0

while ((Get-Date) -lt $deadline) {
    try {
        if ((Get-Date) -ge $nextTraffic) {
            if ($Urls.Count -gt 0) {
                $url = $Urls[$urlIndex % $Urls.Count]
                $urlIndex++
                $trail = Invoke-SoakTraffic -Hdc $hdc -Url $url
                $trafficLog += $trail
                $trafficCount++
                Write-Output ("TRAFFIC #{0} url={1} started={2}" -f $trafficCount, $url, $trail.started)
            }
            $nextTraffic = (Get-Date).AddSeconds($TrafficIntervalSec)
        }
        $pids = Get-ProcessPids -Hdc $hdc -Bundle $BundleName
        $vpnPid = @($pids.Vpn)[0]
        $mainPid = @($pids.Main)[0]
        if ($null -eq $firstVpnPid -and $vpnPid) { $firstVpnPid = $vpnPid }
        if ($null -ne $firstVpnPid -and $vpnPid -and ($vpnPid -ne $firstVpnPid)) { $vpnRestarts++ }
        if (-not $vpnPid) { $missingVpnSamples++ }
        $vpnMem = $null; $mainMem = $null
        if ($vpnPid) { $vpnMem = Get-ProcMemory -Hdc $hdc -ProcessId $vpnPid }
        if ($mainPid) { $mainMem = Get-ProcMemory -Hdc $hdc -ProcessId $mainPid }

        $ctrl = Invoke-Controller -Port $LocalPort -Path '/connections' -Secret $secret
        $sampleOk = $ctrl.Ok -and $ctrl.Status -eq 200
        if (-not $sampleOk) { $controllerFailures++ }
        $connCount = $null; $dl = $null; $ul = $null
        if ($sampleOk) {
            $body = $ctrl.Body | ConvertFrom-Json
            $connCount = @($body.connections).Count
            $dl = [long]$body.downloadTotal
            $ul = [long]$body.uploadTotal
            if ($null -ne $lastDownload -and $dl -lt $lastDownload) { $iterationErrors += ("downloadTotal went backwards at " + $samples.Count) }
            $lastDownload = $dl; $lastUpload = $ul
        }
        $elapsed = [math]::Round(((Get-Date) - $runStarted).TotalSeconds, 1)
        $samples += [ordered]@{
            t = $elapsed; vpnPid = $vpnPid; mainPid = $mainPid; vpn = $vpnMem; main = $mainMem;
            connections = $connCount; downloadTotal = $dl; uploadTotal = $ul; controllerOk = $sampleOk
        }
        if ($samples.Count -eq 1 -or $samples.Count % 10 -eq 0) {
            $pss = $null
            if ($vpnMem) { $pss = $vpnMem.pssKb }
            Write-Output ("SAMPLE n={0} t={1}s vpnPid={2} vpnPssKb={3} conn={4} dl={5} ul={6}" -f $samples.Count, $elapsed, $vpnPid, $pss, $connCount, $dl, $ul)
        }
    } catch {
        $iterationErrors += $_.Exception.Message
        Write-Output ("SOAK_ITERATION_ERROR " + $_.Exception.Message)
    }
    $tick = $tick.AddSeconds($IntervalSec)
    $wait = ($tick - (Get-Date)).TotalMilliseconds
    if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]$wait) } else { $tick = Get-Date }
}

$vpnPss = @($samples | Where-Object { $_.vpn -and ($null -ne $_.vpn.pssKb) } | ForEach-Object { [double]$_.vpn.pssKb })
$mainPss = @($samples | Where-Object { $_.main -and ($null -ne $_.main.pssKb) } | ForEach-Object { [double]$_.main.pssKb })
$totalObserved = 0
$firstSample = $samples | Select-Object -First 1
$lastSample = $samples | Select-Object -Last 1
if ($firstSample -and $lastSample -and $firstSample.downloadTotal -ne $null -and $lastSample.downloadTotal -ne $null) {
    $totalObserved = [long]$lastSample.downloadTotal - [long]$firstSample.downloadTotal + ([long]$lastSample.uploadTotal - [long]$firstSample.uploadTotal)
}
$vpnBase = @(); $vpnTail = @(); $mainBase = @(); $mainTail = @()
$durationMeasured = 0
if ($samples.Count -gt 0) { $durationMeasured = [double]$samples[$samples.Count - 1].t }
foreach ($s in $samples) {
    if ($s.vpn -and ($null -ne $s.vpn.pssKb)) {
        if ($s.t -ge ($durationMeasured * 0.1) -and $s.t -le ($durationMeasured * 0.4)) { $vpnBase += [double]$s.vpn.pssKb }
        if ($s.t -ge ($durationMeasured * 0.8)) { $vpnTail += [double]$s.vpn.pssKb }
    }
    if ($s.main -and ($null -ne $s.main.pssKb)) {
        if ($s.t -ge ($durationMeasured * 0.1) -and $s.t -le ($durationMeasured * 0.4)) { $mainBase += [double]$s.main.pssKb }
        if ($s.t -ge ($durationMeasured * 0.8)) { $mainTail += [double]$s.main.pssKb }
    }
}
$vpnBaseMedian = Get-Median $vpnBase
$vpnTailMedian = Get-Median $vpnTail
$mainBaseMedian = Get-Median $mainBase
$mainTailMedian = Get-Median $mainTail
$vpnPeak = $null
if ($vpnPss.Count -gt 0) { $vpnPeak = ($vpnPss | Measure-Object -Maximum).Maximum }
$vpnMin = $null
if ($vpnPss.Count -gt 0) { $vpnMin = ($vpnPss | Measure-Object -Minimum).Minimum }
$vpnGrowth = $null; $vpnPeakGrowth = $null
if ($null -ne $vpnTailMedian -and $null -ne $vpnBaseMedian) {
    $vpnGrowth = $vpnTailMedian - $vpnBaseMedian
    if ($null -ne $vpnPeak) { $vpnPeakGrowth = $vpnPeak - $vpnBaseMedian }
}

$problems = @()
$expectedSamples = [math]::Floor($DurationSec / [math]::Max(1, $IntervalSec))
if ($samples.Count -lt ($expectedSamples * 0.7)) { $problems += ("too few samples: " + $samples.Count + " of about " + $expectedSamples) }
if ($controllerFailures -gt 0) { $problems += ("controller failures: " + $controllerFailures) }
if ($vpnRestarts -gt 0) { $problems += ("VPN process restarted " + $vpnRestarts + " time(s)") }
if ($missingVpnSamples -gt 0) { $problems += ("VPN process missing in " + $missingVpnSamples + " sample(s)") }
if ($iterationErrors.Count -gt 0) { $problems += ("iteration errors: " + ($iterationErrors -join '; ')) }
if ($null -eq $vpnBaseMedian -or $null -eq $vpnTailMedian) { $problems += 'no VPN PSS samples in baseline or tail window' }
else {
    if ($vpnGrowth -gt $MaxGrowthKb) { $problems += ("VPN PSS grew " + $vpnGrowth + " kB over the baseline->tail window (limit " + $MaxGrowthKb + ")") }
    if ($null -ne $vpnPeakGrowth -and $vpnPeakGrowth -gt $MaxPeakGrowthKb) { $problems += ("VPN PSS peak above baseline by " + $vpnPeakGrowth + " kB (limit " + $MaxPeakGrowthKb + ")") }
}
if ($totalObserved -le 0) { $problems += 'controller byte counters did not advance; no traffic through the VPN was observed' }
if ($trafficCount -gt 0) {
    $trafficStarted = @($trafficLog | Where-Object { $_.started }).Count
    if ($trafficStarted -eq 0) { $problems += 'no browser traffic launch reported success' }
}

$summary = [ordered]@{
    item = 'soak'
    at = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')
    durationSec = $DurationSec
    intervalSec = $IntervalSec
    trafficIntervalSec = $TrafficIntervalSec
    urls = $Urls
    samples = $samples.Count
    durationMeasuredSec = $durationMeasured
    firstElapsedSec = $firstSample.t
    lastElapsedSec = $lastSample.t
    vpnRestarts = $vpnRestarts
    controllerFailures = $controllerFailures
    iterationErrors = $iterationErrors
    trafficLaunches = $trafficCount
    trafficStarted = @($trafficLog | Where-Object { $_.started }).Count
    trafficLog = $trafficLog
    bytesObserved = $totalObserved
    downloadTotalFirst = $firstSample.downloadTotal
    downloadTotalLast = $lastSample.downloadTotal
    uploadTotalFirst = $firstSample.uploadTotal
    uploadTotalLast = $lastSample.uploadTotal
    vpnPssKb = [ordered]@{ baselineMedian = $vpnBaseMedian; tailMedian = $vpnTailMedian; min = $vpnMin; max = $vpnPeak; growth = $vpnGrowth; peakGrowth = $vpnPeakGrowth; baselineSamples = $vpnBase.Count; tailSamples = $vpnTail.Count }
    mainPssKb = [ordered]@{ baselineMedian = $mainBaseMedian; tailMedian = $mainTailMedian }
    thresholdsKb = [ordered]@{ maxGrowth = $MaxGrowthKb; maxPeakGrowth = $MaxPeakGrowthKb }
    criteria = 'bounded VPN-extension PSS growth between the 10-40% baseline window and the last 20% tail window, VPN process PID unchanged, controller 200 on every sample, positive controller byte delta, at least 70% of the planned samples'
    problems = $problems
    scope = 'single-device soak with periodic system-browser page loads; controller memory field is 0 in this kernel build and is not used; not a proof of absence of leaks outside this window or this traffic mix'
    details = $samples
}
$summaryPath = Write-EvidenceJson -Dir $EvidenceDir -Name 'soak.json' -Value $summary
Write-Output ("SOAK vpnPss baselineMedian={0} tailMedian={1} min={2} max={3} growth={4} peakGrowth={5}" -f $vpnBaseMedian, $vpnTailMedian, $vpnMin, $vpnPeak, $vpnGrowth, $vpnPeakGrowth)
Write-Output ("SOAK samples={0} bytesObserved={1} traffic={2}/{3} controllerFailures={4} vpnRestarts={5}" -f $samples.Count, $totalObserved, $summary.trafficStarted, $trafficCount, $controllerFailures, $vpnRestarts)

if ($problems.Count -eq 0) {
    $result = New-ItemResult -Item 'soak' -Status 'pass' -Evidence @($summaryPath)
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    Write-Output 'SOAK_PASSED'
    exit 0
}
$result = New-ItemResult -Item 'soak' -Status 'fail' -Reason ($problems -join '; ') -Evidence @($summaryPath)
Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
Write-Output 'SOAK_FAILED'
exit 1
