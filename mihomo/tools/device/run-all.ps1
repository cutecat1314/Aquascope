# Runs the P0 device acceptance items in order and aggregates their verdicts.
# The P1/P2 items (`70-startup-baseline`, `80-auto-recovery`, `85-policy-persistence`),
# the P5 chain check (`90-mcp-device`) and the MITM full chain (`96-mitm-device`)
# follow the P0 items; without a device they report `blocked` like the rest,
# never pass.
#
# Exit code: 0 = every item passed, 1 = at least one item failed, 2 = nothing failed but at
# least one item is blocked (missing device, missing secret, missing integration). Blocked is
# never reported as success; the summary always says which prerequisite was missing.
#
# Usage (device attached):
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\device\run-all.ps1 `
#       -BundleName com.example.mihomo -Secret <secret from the smoke page>
# Without a device it still runs, and every item comes back `blocked` with the reason.
param(
    [string]$HdcPath = '',
    [string]$BundleName = '',
    [string]$Secret = '',
    [string]$HomeDir = '',
    [int]$LocalPort = 19090,
    [int]$Cycles = 20,
    [string]$Subscription = '',
    [string]$HapPath = '',
    [switch]$InstallHap,
    [switch]$Manual,
    [switch]$RunHap,
    [switch]$SkipHap
)

$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\lib.ps1"

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$evidence = New-EvidenceDir -Root $root -Label 'run-all'

if ($InstallHap) {
    $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
    if ([string]::IsNullOrWhiteSpace($HapPath)) {
        $HapPath = Join-Path $repoRoot 'build\native-delivery\Debug\entry-default-signed.hap'
    }
    if (-not (Test-Path $HapPath)) {
        Write-Output ("DEVICE_ACCEPTANCE_INSTALL_FAILED missing HAP: {0}" -f $HapPath)
        exit 1
    }
    $hdcInstall = Resolve-Hdc -HdcPath $HdcPath
    if (-not $hdcInstall -or (Get-HdcTargets -Hdc $hdcInstall).Count -eq 0) {
        Write-Output 'DEVICE_ACCEPTANCE_BLOCKED no device for install'
        exit 2
    }
    Write-Output ("INSTALL {0}" -f $HapPath)
    $installOut = & $hdcInstall install -r $HapPath 2>&1
    $installOut | ForEach-Object { Write-Output ("install: " + $_) }
    if ($LASTEXITCODE -ne 0 -and (($installOut -join "`n") -notmatch 'successfully')) {
        Write-Output 'DEVICE_ACCEPTANCE_INSTALL_FAILED hdc install returned failure'
        exit 1
    }
    Write-Output 'INSTALL_OK'
}

$items = @('preflight', 'tri-interface', 'start-stop', 'stage-timing', 'tun-forwarding', 'background-recovery')
if (-not $SkipHap) { $items += 'hap-package' }
$items += @('startup-baseline', 'auto-recovery', 'policy-persistence', 'mcp-device', 'mitm-device')

$common = @{
    HdcPath     = $HdcPath
    BundleName  = $BundleName
    EvidenceDir = $evidence
    LocalPort   = $LocalPort
}

$verdicts = @()
Write-Output ("EVIDENCE_DIR {0}" -f $evidence)

$steps = @(
    @{ item = 'preflight'; script = '00-preflight.ps1'; extra = @{} },
    @{ item = 'tri-interface'; script = '10-tri-interface.ps1'; extra = @{ Secret = $Secret } },
    @{ item = 'start-stop'; script = '20-start-stop-20x.ps1'; extra = @{ Cycles = $Cycles; Manual = $Manual } },
    @{ item = 'stage-timing'; script = '30-stage-timing.ps1'; extra = @{ Secret = $Secret; HomeDir = $HomeDir } },
    @{ item = 'tun-forwarding'; script = '40-tun-forwarding.ps1'; extra = @{ Secret = $Secret; Manual = $Manual } },
    @{ item = 'background-recovery'; script = '50-background-recovery.ps1'; extra = @{ Secret = $Secret; HomeDir = $HomeDir } },
@{ item = 'hap-package'; script = '60-hap-package.ps1'; extra = @{ Run = $RunHap } },
@{ item = 'startup-baseline'; script = '70-startup-baseline.ps1'; extra = @{ } },
@{ item = 'auto-recovery'; script = '80-auto-recovery.ps1'; extra = @{ } },
@{ item = 'policy-persistence'; script = '85-policy-persistence.ps1'; extra = @{ } },
@{ item = 'mcp-device'; script = '90-mcp-device.ps1'; extra = @{ Secret = $Secret; Subscription = $Subscription } },
    @{ item = 'mitm-device'; script = '96-mitm-device.ps1'; extra = @{ Secret = $Secret } }
)

foreach ($step in $steps) {
    if ($items -notcontains $step.item) { continue }
    if (-not $Manual -and $step.item -in @('tri-interface', 'stage-timing', 'tun-forwarding', 'background-recovery')) {
        $resolved = Resolve-Hdc -HdcPath $HdcPath
        if ($resolved -and $BundleName -and (Get-HdcTargets -Hdc $resolved).Count -gt 0) {
            $started = Start-MihomoDebug -Hdc $resolved -BundleName $BundleName
            if ($started.Ready) { $step.extra.Secret = $started.Secret }
            else { Write-Output ("DEBUG_START_FAILED " + $started.Reason) }
        }
    }
    $scriptPath = Join-Path $PSScriptRoot $step.script
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath)
    foreach ($key in $common.Keys) {
        if ($common[$key]) { $arguments += @("-$key", "$($common[$key])") }
    }
    foreach ($key in $step.extra.Keys) {
        $value = $step.extra[$key]
        if ($value -is [System.Management.Automation.SwitchParameter]) {
            if ($value.IsPresent) { $arguments += "-$key" }
        } elseif ($value) {
            $arguments += @("-$key", "$value")
        }
    }

    Write-Output ("== {0}" -f $step.item)
    $output = & powershell.exe @arguments 2>&1
    $code = $LASTEXITCODE
    foreach ($line in @($output)) { Write-Output ("   " + $line) }

    $resultFile = Join-Path $evidence ("result-" + $step.item + ".json")
    $status = 'fail'
    $reason = ''
    if (Test-Path -LiteralPath $resultFile) {
        $parsed = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($resultFile))
        $status = $parsed.status
        $reason = $parsed.reason
    } else {
        $reason = "no result file; step exited $code"
    }
    $verdicts += [ordered]@{ item = $step.item; status = $status; exitCode = $code; reason = $reason }
}

$summary = [ordered]@{
    item       = 'run-all'
    at         = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')
    bundleName = $BundleName
    manual     = $Manual.IsPresent
    hdc        = (Resolve-Hdc -HdcPath $HdcPath)
    items      = $verdicts
}
$summaryPath = Write-EvidenceJson -Dir $evidence -Name 'summary.json' -Value $summary

Write-Output ''
Write-Output 'item                 status   reason'
foreach ($verdict in $verdicts) {
    $reason = $verdict['reason']
    if ($reason.Length -gt 90) { $reason = $reason.Substring(0, 87) + '...' }
    Write-Output ("{0,-20} {1,-8} {2}" -f $verdict['item'], $verdict['status'], $reason)
}
Write-Output ("SUMMARY {0}" -f $summaryPath)

$failed = @($verdicts | Where-Object { $_['status'] -eq 'fail' })
$blocked = @($verdicts | Where-Object { $_['status'] -eq 'blocked' })
if ($failed.Count -gt 0) {
    Write-Output ("RUN_ALL_FAILED failed={0} blocked={1}" -f $failed.Count, $blocked.Count)
    exit 1
}
if ($blocked.Count -gt 0) {
    Write-Output ("RUN_ALL_BLOCKED failed=0 blocked={0}" -f $blocked.Count)
    exit 2
}
Write-Output 'RUN_ALL_PASSED'
exit 0
