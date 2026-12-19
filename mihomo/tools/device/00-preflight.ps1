# P0 item 0: device preflight.
#
# Records what the device and toolchain actually are before any acceptance item runs:
# hdc path, attached target, model/OS version, free space, whether the app bundle is
# installed and whether the controller port is reachable. Everything it learns goes into
# preflight.json; a missing device is reported as `blocked`, never as `pass`.
param(
    [string]$HdcPath = '',
    [string]$BundleName = '',
    [string]$EvidenceDir = '',
    [int]$LocalPort = 19090
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root $root -Label 'preflight' }
if (-not (Test-Path $EvidenceDir)) { New-Item -ItemType Directory -Force -Path $EvidenceDir | Out-Null }

$hdc = Resolve-Hdc -HdcPath $HdcPath
$targets = @()
if ($hdc) { $targets = Get-HdcTargets -Hdc $hdc }

# Record the host-side artifact identity even when the device is missing: a later
# reviewer must be able to tell which HAP produced the evidence. The device-side
# facts below stay blocked until a target is attached.
$hapPath = [System.IO.Path]::GetFullPath((Join-Path $root '..\build\native-delivery\Debug\entry-default-signed.hap'))
if ($env:AQUASCOPE_HAP_PATH) { $hapPath = $env:AQUASCOPE_HAP_PATH }
$hostArtifact = [ordered]@{
    item       = 'host-artifact'
    capturedAt = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')
    hapPath    = $hapPath
}
if (Test-Path $hapPath) {
    $hapItem = Get-Item $hapPath
    $hostArtifact['hapSize'] = $hapItem.Length
    $hostArtifact['hapSha256'] = (Get-FileHash -Algorithm SHA256 -Path $hapPath).Hash
} else {
    $hostArtifact['hapMissing'] = $true
}
$hostArtifactPath = Write-EvidenceJson -Dir $EvidenceDir -Name 'host-artifact.json' -Value $hostArtifact

# -BundleName must be forwarded: without it the helper reports "bundle name not supplied"
# even when the caller passed one, which is what happened on the first real-device run.
$code = Assert-DevicePrerequisites -Item 'preflight' -Dir $EvidenceDir -Hdc $hdc -Targets $targets -BundleName $BundleName
if ($code -ne 0) { exit $code }

$serial = $targets[0]
$facts = [ordered]@{
    item      = 'preflight'
    hdc       = $hdc
    serial    = $serial
    targets   = $targets
    capturedAt = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')
    hostArtifact = 'host-artifact.json'
}
if ($hostArtifact.Contains('hapSha256')) { $facts['hapSha256'] = $hostArtifact['hapSha256'] }
foreach ($prop in @('const.product.model', 'const.product.brand', 'const.product.software.version',
        'const.ohos.apiversion', 'const.build.characteristics')) {
    $facts[$prop] = Get-HdcProp -Hdc $hdc -Name $prop
}

$df = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'df', '-h', '/data')
$facts['dataFree'] = ($df.Lines | Where-Object { $_.Trim().Length -gt 0 })

if ($BundleName) {
    $dump = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'bm', 'dump', '-n', $BundleName)
    $joined = ($dump.Lines -join "`n")
    $facts['bundleInstalled'] = ($dump.ExitCode -eq 0) -and ($joined -notmatch 'error|not found')
    # Recorded here so the operator sees the integration gap before five items report blocked
    # for what looks like five different reasons. Not a failure of preflight itself: the app
    # being installed without the kernel is the expected state until the integration step.
    $probe = Get-BundleAbilityProbe -Dump $joined
    $facts['mihomoAbilityDeclared'] = $probe.Declared
    $facts['abilitiesReadable'] = $probe.Readable
    if ($probe.Problems.Count -gt 0) { $facts['abilityNote'] = ($probe.Problems -join '; ') }
    if (-not $probe.Declared -and $probe.Readable) {
        $facts['abilityNote'] = 'the installed HAP does not declare MihomoVpnAbility; every item that drives the kernel will be blocked'
    }
} else {
    $facts['bundleInstalled'] = $false
    $facts['bundleNote'] = 'bundle name not supplied; install verification skipped'
}

# The controller port is expected to be closed before the VPN is started; record the
# observation instead of asserting anything about it.
Get-ForwardedPort -Hdc $hdc -LocalPort $LocalPort | Out-Null
$probe = Invoke-Controller -Port $LocalPort -Path '/version'
$facts['controllerBeforeStart'] = @{ status = $probe.Status; ok = $probe.Ok }
Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort

$path = Write-EvidenceJson -Dir $EvidenceDir -Name 'preflight.json' -Value $facts

$problems = @()
foreach ($prop in @('const.product.model', 'const.ohos.apiversion')) {
    if (-not $facts[$prop]) { $problems += "missing device property $prop" }
}
if ($BundleName -and -not $facts['bundleInstalled']) { $problems += "bundle $BundleName is not installed" }

if ($problems.Count -gt 0) {
    $result = New-ItemResult -Item 'preflight' -Status 'fail' -Reason ($problems -join '; ') -Evidence @($path)
} else {
    $result = New-ItemResult -Item 'preflight' -Status 'pass' -Reason '' -Evidence @($path)
}
Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
Write-Output ("PREFLIGHT serial={0} api={1} model={2}" -f $serial, $facts['const.ohos.apiversion'], $facts['const.product.model'])
if ($facts.Contains('mihomoAbilityDeclared')) {
    Write-Output ("PREFLIGHT mihomoAbilityDeclared={0} abilitiesReadable={1}" -f $facts['mihomoAbilityDeclared'], $facts['abilitiesReadable'])
}
Write-Output ("EVIDENCE_DIR {0}" -f $EvidenceDir)
if ($result.status -eq 'pass') { exit 0 } else { exit 1 }
