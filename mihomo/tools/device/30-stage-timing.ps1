# P0 item 3: the five start stages, measured on the device.
#
# The controller records `init -> secret -> render -> start -> verify` (see
# app/ets/core/MihomoController.ets). Two independent read paths are tried, in order:
#   1. GET /storage/p0-stages through the forwarded controller port (needs -Secret);
#   2. `hdc shell cat <HomeDir>/p0-stages.json` (needs -HomeDir; the app sandbox path).
#
# A pass requires the record to exist, to contain all five stages, and every stage to be a
# non-negative number of milliseconds in order, total >= stage sum, and each stage <=30s.
# This measures controller.start(), excluding runtime dlopen/TUN creation. A fast run
# below 50ms is valid; cold process-to-ready latency is recorded separately in hilog.
param(
    [string]$HdcPath = '',
    [string]$BundleName = '',
    [string]$Secret = '',
    [string]$EvidenceDir = '',
    [string]$HomeDir = '',
    [int]$LocalPort = 19090
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root $root -Label 'stage-timing' }

$hdc = Resolve-Hdc -HdcPath $HdcPath
$targets = @()
if ($hdc) { $targets = Get-HdcTargets -Hdc $hdc }
$code = Assert-DevicePrerequisites -Item 'stage-timing' -Dir $EvidenceDir -Hdc $hdc -Targets $targets -BundleName $BundleName
if ($code -ne 0) { exit $code }

# The stage record is produced by MihomoController inside the VPN extension; no ability means
# no record, which is a blocked prerequisite rather than a bad measurement.
$code = Assert-MihomoAbility -Item 'stage-timing' -Dir $EvidenceDir -Hdc $hdc -BundleName $BundleName
if ($code -ne 0) { exit $code }

$expectedStages = @('init', 'secret', 'render', 'start', 'verify')
$record = $null
$source = ''
$evidence = @()

if ($Secret) {
    Get-ForwardedPort -Hdc $hdc -LocalPort $LocalPort | Out-Null
    $response = Invoke-Controller -Port $LocalPort -Path '/storage/p0-stages' -Secret $Secret
    Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort
    $evidence += (Write-EvidenceText -Dir $EvidenceDir -Name 'storage-p0-stages.json' -Lines @($response.Body))
    if ($response.Ok -and $response.Status -eq 200 -and $response.Body.Trim() -ne 'null') {
        $record = $response.Body
        $source = 'controller:/storage/p0-stages'
    }
}

if ($null -eq $record -and $HomeDir) {
    $path = "$HomeDir/p0-stages.json"
    $text = Get-HdcFileText -Hdc $hdc -Path $path
    if ($text) {
        $evidence += (Write-EvidenceText -Dir $EvidenceDir -Name 'p0-stages.json' -Lines @($text))
        $record = $text
        $source = "device:$path"
    }
}

if ($null -eq $record) {
    $reason = 'no timing record found: pass -Secret (read it from the smoke page) or -HomeDir <app filesDir>/mihomo'
    $result = New-ItemResult -Item 'stage-timing' -Status 'blocked' -Reason $reason -Evidence $evidence
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 2
}

# The judgement lives in lib.ps1 so tools/device/test_device_scripts.ps1 can prove it with
# fixtures; this script only gathers the record and records the verdict.
$judged = Test-StageRecord -Record $record -ExpectedStages $expectedStages
$problems = @($judged.Problems)
$table = @($judged.Stages)
$totalMs = [double]$judged.TotalMs

$summary = [ordered]@{
    item          = 'stage-timing'
    source        = $source
    kernelVersion = $judged.KernelVersion
    totalMs       = $totalMs
    stages        = $table
    problems      = $problems
}
$summaryPath = Write-EvidenceJson -Dir $EvidenceDir -Name 'stage-timing.json' -Value $summary

foreach ($row in $table) { Write-Output ("STAGE {0} {1} ms" -f $row['name'], $row['ms']) }
Write-Output ("TOTAL {0} ms (source {1})" -f $totalMs, $source)

$evidence += $summaryPath
if ($problems.Count -eq 0) {
    $result = New-ItemResult -Item 'stage-timing' -Status 'pass' -Evidence $evidence
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 0
}
$result = New-ItemResult -Item 'stage-timing' -Status 'fail' -Reason ($problems -join '; ') -Evidence $evidence
Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
exit 1
