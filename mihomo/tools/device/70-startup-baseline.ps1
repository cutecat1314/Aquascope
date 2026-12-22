# P1 baseline: cold process, warm VPN restart and explicit post-reclaim recovery.
# No auto-recovery claim: every start below is an explicit Debug request.
#
# The extension writes its metrics to `${context.filesDir}/mihomo/p1-startup.json`
# (extension sandbox: /data/storage/el2/base/haps/entry/files/mihomo), which hdc
# shell cannot read. The same JSON is emitted on hilog as
# `mihomo-p1 startup {json}` (StartupMetrics.ets), so this script samples that
# line: it is the only host-readable channel for the extension's own record.
param(
    [string]$HdcPath = '',
    [string]$BundleName = 'com.aquascope.app',
    [string]$EvidenceDir = '',
    [int]$Samples = 3,
    [int]$LocalPort = 19090,
    [string]$ExpectedLogLevel = ''
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. "$PSScriptRoot/lib.ps1"
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root $root -Label 'p1-startup' }
New-Item -ItemType Directory -Force -Path $EvidenceDir | Out-Null
$hdc = Resolve-Hdc -HdcPath $HdcPath
$targets = @()
if ($hdc) { $targets = Get-HdcTargets -Hdc $hdc }
$code = Assert-DevicePrerequisites -Item 'startup-baseline' -Dir $EvidenceDir -Hdc $hdc -Targets $targets -BundleName $BundleName
if ($code -ne 0) { exit $code }

function Get-StartupMetricLine {
    param([string]$Hdc)
    $lines = @((Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'hilog', '-t', 'app', '-x')).Lines |
        Where-Object { $_ -match 'mihomo-p1 startup \{' })
    if ($lines.Count -eq 0) { return '' }
    return [string]$lines[$lines.Count - 1]
}

function ConvertFrom-StartupMetricLine {
    param([string]$Line)
    $brace = $Line.IndexOf('{')
    if ($brace -lt 0) { return $null }
    return ConvertFrom-Json $Line.Substring($brace)
}

$rows = @()
$secret = ''
try {
    Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'hilog', '-t', 'app', '-G', '1M') | Out-Null
    Get-ForwardedPort -Hdc $hdc -LocalPort $LocalPort | Out-Null
    foreach ($kind in @('cold', 'warm', 'recovery')) {
        for ($sample = 1; $sample -le $Samples; $sample++) {
            $previousMetric = Get-StartupMetricLine -Hdc $hdc
            if ($kind -eq 'warm') {
                $stop = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', 'stop')
                if (($stop.Lines -join ' ') -notmatch 'start ability successfully') { throw ($stop.Lines -join ' ') }
            } else {
                $kill = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'force-stop', $BundleName)
                if (($kill.Lines -join ' ') -notmatch 'successfully') { throw ($kill.Lines -join ' ') }
            }
            Start-Sleep -Seconds 1
            $clock = [Diagnostics.Stopwatch]::StartNew()
            if ($kind -eq 'recovery') {
                $ui = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility')
                if (($ui.Lines -join ' ') -notmatch 'start ability successfully') { throw ($ui.Lines -join ' ') }
                Start-Sleep -Seconds 2
            }
            $started = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
            if (-not $started.Ready) { throw $started.Reason }
            $clock.Stop()
            if ($secret -and $secret -cne $started.Secret) { throw 'controller credential changed' }
            $secret = $started.Secret
            $response = Invoke-Controller -Port $LocalPort -Path '/configs' -Secret $secret
            if (-not $response.Ok) { throw ("configs status " + $response.Status) }
            $config = ConvertFrom-Json $response.Body
            if (-not $config.tun.enable -or $config.tun.stack -ne 'gVisor') { throw 'active gVisor TUN missing' }
            if ($ExpectedLogLevel -and $config.'log-level' -ne $ExpectedLogLevel) { throw 'saved policy did not become effective' }
            $metricLine = Get-StartupMetricLine -Hdc $hdc
            if (-not $metricLine -or $metricLine -ceq $previousMetric) { throw 'startup metrics are absent or unchanged; refusing a stale sample' }
            $metric = ConvertFrom-StartupMetricLine -Line $metricLine
            if ($null -eq $metric -or $metric.configSource -ne 'persisted') { throw 'saved config was not used' }
            $rows += [ordered]@{
                kind = $kind; sample = $sample; commandReadyMs = $clock.ElapsedMilliseconds;
                metrics = $metric; tunEnabled = $config.tun.enable; logLevel = $config.'log-level'
            }
            Write-Output ("STARTUP {0} sample={1} abilityMs={2} commandReadyMs={3} config={4}" -f $kind, $sample, $metric.totalMs, $clock.ElapsedMilliseconds, $metric.configSource)
        }
    }
    Write-EvidenceJson -Dir $EvidenceDir -Name 'startup-baseline.json' -Value ([ordered]@{
        rows = $rows; samplesPerKind = $Samples; automaticRecovery = $false; metricChannel = 'hilog:mihomo-p1 startup';
        boundary = 'Ability onCreate to verified controller, including first bridge call, config read and TUN creation; command time includes hdc/polling; extension file path /data/storage/el2/base/haps/entry/files/mihomo/p1-startup.json is not host-readable, so the mirrored hilog payload is sampled instead'
    }) | Out-Null
    Write-ItemResult -Dir $EvidenceDir -Result (New-ItemResult -Item 'startup-baseline' -Status 'pass' -Evidence @((Join-Path $EvidenceDir 'startup-baseline.json'))) | Out-Null
} catch {
    Write-ItemResult -Dir $EvidenceDir -Result (New-ItemResult -Item 'startup-baseline' -Status 'fail' -Reason $_.Exception.Message -Evidence @($EvidenceDir)) | Out-Null
    throw
} finally {
    Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'hilog', '-t', 'app', '-G', '512K') | Out-Null
    Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort
}
