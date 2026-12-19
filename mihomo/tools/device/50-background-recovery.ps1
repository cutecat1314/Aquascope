# P0 item 5: what survives a background reclaim / force-stop.
#
# The script force-stops the app (the harshest form of "the system killed us"), starts it
# again, and asserts two separate things:
#   * the app process really restarted (a different or fresh pid), and
#   * the kernel home directory kept its files (`config.min.yaml`, `p0-stages.json`), which
#     is what makes a later VPN start possible without user reconfiguration.
#
# What it deliberately does NOT assume: that the kernel comes back by itself. The VPN is
# started by the user, so after a force-stop the controller is expected to be closed. Both
# outcomes are recorded verbatim; only the two assertions above decide the verdict.
param(
    [string]$HdcPath = '',
    [string]$BundleName = '',
    [string]$Secret = '',
    [string]$EvidenceDir = '',
    [string]$HomeDir = '',
    [int]$LocalPort = 19090,
    [string]$LaunchAbility = 'EntryAbility',
    [int]$RestartTimeoutSec = 30
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root $root -Label 'background-recovery' }

$hdc = Resolve-Hdc -HdcPath $HdcPath
$targets = @()
if ($hdc) { $targets = Get-HdcTargets -Hdc $hdc }
$code = Assert-DevicePrerequisites -Item 'background-recovery' -Dir $EvidenceDir -Hdc $hdc -Targets $targets -BundleName $BundleName
if ($code -ne 0) { exit $code }

# Same reason as start-stop: without the VPN ability in the installed HAP, force-stop kills
# the host app and the home directory is the host app's, so both assertions would be
# meaningless. Missing ability is a blocked prerequisite.
$code = Assert-MihomoAbility -Item 'background-recovery' -Dir $EvidenceDir -Hdc $hdc -BundleName $BundleName
if ($code -ne 0) { exit $code }

if (-not $HomeDir) {
    $HomeDir = "/data/app/el2/100/base/$BundleName/haps/entry/files/mihomo"
}

$log = @("background-recovery: bundle=$BundleName home=$HomeDir")
$evidence = @()
$problems = @()

function Get-TextHash {
    param([string]$Text)
    if (-not $Text) { return '' }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-AppPid {
    param([Parameter(Mandatory = $true)][string]$Hdc, [Parameter(Mandatory = $true)][string]$Bundle)
    $result = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'pidof', $Bundle)
    $text = (($result.Lines | Where-Object { $_.Trim().Length -gt 0 }) -join ' ').Trim()
    if ($result.ExitCode -ne 0 -or $text.Length -eq 0) { return '' }
    return $text
}

$pidBefore = Get-AppPid -Hdc $hdc -Bundle $BundleName
$log += ("pid before: '{0}'" -f $pidBefore)
if (-not $pidBefore) {
    $result = New-ItemResult -Item 'background-recovery' -Status 'blocked' `
        -Reason 'the app is not running; launch it (and start the VPN) before this item' -Evidence @($EvidenceDir)
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 2
}

$lsBefore = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'ls', '-l', $HomeDir)
$beforePath = Write-EvidenceText -Dir $EvidenceDir -Name 'home-before.txt' -Lines $lsBefore.Lines
$evidence += $beforePath
$log += ("home before: exit={0} lines={1}" -f $lsBefore.ExitCode, $lsBefore.Lines.Count)
$configBeforeHash = Get-TextHash (Get-HdcFileText -Hdc $hdc -Path "$HomeDir/config.min.yaml")
if ($lsBefore.ExitCode -ne 0) {
    $problems += ("home directory is not readable at $HomeDir (hdc returned $($lsBefore.ExitCode)); pass -HomeDir with the real path")
}

$kernelBefore = $null
if ($Secret) {
    Get-ForwardedPort -Hdc $hdc -LocalPort $LocalPort | Out-Null
    $kernelBefore = Invoke-Controller -Port $LocalPort -Path '/version' -Secret $Secret
    Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort
    $log += ("controller before: status={0} ok={1}" -f $kernelBefore.Status, $kernelBefore.Ok)
}

$kill = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'force-stop', $BundleName)
$log += ("force-stop exit={0} out={1}" -f $kill.ExitCode, (($kill.Lines -join ' | ')))
Start-Sleep -Seconds 2

$pidAfterKill = Get-AppPid -Hdc $hdc -Bundle $BundleName
$log += ("pid after force-stop: '{0}'" -f $pidAfterKill)
if ($pidAfterKill) { $problems += 'the app process survived force-stop; the reclaim path was not exercised' }
$tunAfterKill = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'ifconfig')
$tunReleased = (($tunAfterKill.Lines -join ' ') -notmatch 'vpn-tun')
if (-not $tunReleased) { $problems += 'VPN interface survived force-stop' }

$launch = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', $LaunchAbility)
$log += ("aa start exit={0} out={1}" -f $launch.ExitCode, (($launch.Lines -join ' | ')))
$screenLocked = (($launch.Lines -join ' ') -match '10106102')

$pidAfter = ''
$deadline = (Get-Date).AddSeconds($RestartTimeoutSec)
while (-not $screenLocked -and (Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 1000
    $pidAfter = Get-AppPid -Hdc $hdc -Bundle $BundleName
    if ($pidAfter) { break }
}
$log += ("pid after restart: '{0}'" -f $pidAfter)
if (-not $pidAfter) {
    $problems += ("the app did not come back within {0}s of aa start" -f $RestartTimeoutSec)
}

$lsAfter = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'ls', '-l', $HomeDir)
$afterPath = Write-EvidenceText -Dir $EvidenceDir -Name 'home-after.txt' -Lines $lsAfter.Lines
$evidence += $afterPath
$log += ("home after: exit={0} lines={1}" -f $lsAfter.ExitCode, $lsAfter.Lines.Count)

$configKept = $false
$stagesKept = $false
foreach ($line in $lsAfter.Lines) { if ($line -like '*config.min.yaml*') { $configKept = $true } }
foreach ($line in $lsAfter.Lines) { if ($line -like '*p0-stages.json*') { $stagesKept = $true } }
if (-not $configKept) { $problems += 'config.min.yaml is missing from the home directory after the restart' }
if (-not $stagesKept) { $problems += 'p0-stages.json is missing from the home directory after the restart' }
$configAfterHash = Get-TextHash (Get-HdcFileText -Hdc $hdc -Path "$HomeDir/config.min.yaml")
$configUnchanged = ($configBeforeHash -ne '' -and $configBeforeHash -eq $configAfterHash)
if (-not $configUnchanged) { $problems += 'persisted config content changed or could not be hashed across reclaim' }

$kernelAfter = $null
if ($Secret) {
    Get-ForwardedPort -Hdc $hdc -LocalPort $LocalPort | Out-Null
    $kernelAfter = Invoke-Controller -Port $LocalPort -Path '/version' -Secret $Secret
    Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort
    $log += ("controller after restart: status={0} ok={1}" -f $kernelAfter.Status, $kernelAfter.Ok)
}

# P0 proves an explicit start can reuse persisted state. Automatic recovery is P1
# and remains a separate requirement; never equate a Debug start with auto-restart.
$restarted = @{ Ready = $false; Secret = ''; Reason = 'UI restart unavailable' }
if ($pidAfter -and -not $screenLocked) {
    $restarted = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
    if (-not $restarted.Ready) { $problems += ("VPN restart failed: " + $restarted.Reason) }
}
$secretKept = ($Secret -ne '' -and $restarted.Ready -and $Secret -ceq $restarted.Secret)
if ($Secret -and $restarted.Ready -and -not $secretKept) { $problems += 'controller credential changed across reclaim' }

$logPath = Write-EvidenceText -Dir $EvidenceDir -Name 'background-recovery.log' -Lines $log
$evidence += $logPath
$summary = [ordered]@{
    item            = 'background-recovery'
    bundleName      = $BundleName
    homeDir         = $HomeDir
    pidBefore       = $pidBefore
    pidAfterKill    = $pidAfterKill
    pidAfterRestart = $pidAfter
    homeReadable    = ($lsAfter.ExitCode -eq 0)
    configKept      = $configKept
    stagesKept      = $stagesKept
    configBeforeHash = $configBeforeHash
    configAfterHash = $configAfterHash
    configUnchanged = $configUnchanged
    tunReleasedAfterKill = $tunReleased
    explicitVpnRestart = $restarted.Ready
    controllerSecretKept = $secretKept
    kernelBefore    = if ($kernelBefore) { $kernelBefore.Status } else { $null }
    kernelAfter     = if ($kernelAfter) { $kernelAfter.Status } else { $null }
    kernelAutoRestart = ($kernelAfter -ne $null -and $kernelAfter.Ok)
    problems        = $problems
}
$summaryPath = Write-EvidenceJson -Dir $EvidenceDir -Name 'background-recovery.json' -Value $summary
$evidence += $summaryPath

if ($screenLocked -and -not $pidAfterKill) {
    $result = New-ItemResult -Item 'background-recovery' -Status 'blocked' -Reason 'force-stop completed, but the screen lock (10106102) prevented restart; preserved files are recorded separately' -Evidence $evidence
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 2
}

if ($problems.Count -eq 0) {
    $result = New-ItemResult -Item 'background-recovery' -Status 'pass' -Evidence $evidence
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 0
}
$result = New-ItemResult -Item 'background-recovery' -Status 'fail' -Reason ($problems -join '; ') -Evidence $evidence
Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
exit 1
