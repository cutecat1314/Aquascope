# P1: kernel-only fault recovery, ordinary-launch recovery, and explicit-stop intent.
param(
    [string]$HdcPath = '',
    [string]$BundleName = 'com.aquascope.app',
    [string]$EvidenceDir = '',
    [int]$LocalPort = 19090
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. "$PSScriptRoot/lib.ps1"
$hdc = Resolve-Hdc -HdcPath $HdcPath
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root (Resolve-Path "$PSScriptRoot/../..").Path -Label 'p1-recovery' }
New-Item -ItemType Directory -Force -Path $EvidenceDir | Out-Null
$script:EvidenceCommands = Join-Path $EvidenceDir 'commands.log'
$homeDir = "/data/app/el2/100/base/$BundleName/haps/entry/files/mihomo"
$targets = @()
if ($hdc) { $targets = Get-HdcTargets -Hdc $hdc }
$code = Assert-DevicePrerequisites -Item 'auto-recovery' -Dir $EvidenceDir -Hdc $hdc -Targets $targets -BundleName $BundleName
if ($code -ne 0) { exit $code }
$facts = [ordered]@{ kernelFaultRecovery = $false; ordinaryLaunchRecovery = $false; explicitStopHonored = $false }

function Wait-ActiveTun {
    param([string]$Credential, [int]$Seconds = 30)
    $limit = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $limit) {
        $response = Invoke-Controller -Port $LocalPort -Path '/configs' -Secret $Credential -TimeoutSec 2
        if ($response.Ok) {
            $cfg = ConvertFrom-Json $response.Body
            if ($cfg.tun.enable -and $cfg.tun.stack -eq 'gVisor') { return $true }
        }
        Start-Sleep -Milliseconds 500
    }
    return $false
}
function Get-RecoveryMarker {
    $dump = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'hilog', '-x')
    return (@($dump.Lines | Where-Object { $_ -match 'mihomo-p1 recovery attempt=.+ok=true' } | Select-Object -Last 1) -join '')
}
function Get-InjectionMarker {
    $dump = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'hilog', '-x')
    return (@($dump.Lines | Where-Object { $_ -match 'mihomo-p1 fault injected' } | Select-Object -Last 1) -join '')
}
function Config-Hash {
    $text = Get-HdcFileText -Hdc $hdc -Path "$homeDir/config.min.yaml"
    if (-not $text) { throw 'saved configuration unreadable' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
try {
    $ready = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
    if (-not $ready.Ready) { throw $ready.Reason }
    $credential = $ready.Secret
    Get-ForwardedPort -Hdc $hdc -LocalPort $LocalPort | Out-Null
    if (-not (Wait-ActiveTun -Credential $credential)) { throw 'initial active TUN missing' }
    $facts.configBeforeHash = Config-Hash
    $before = Get-RecoveryMarker
    $beforeInjection = Get-InjectionMarker
    $fault = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', 'fault-stop')
    if (($fault.Lines -join ' ') -notmatch 'start ability successfully') { throw ($fault.Lines -join ' ') }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $deadline = (Get-Date).AddSeconds(35)
    $marker = ''
    $injected = ''
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
        if (-not $injected) {
            $fresh = Get-InjectionMarker
            if ($fresh -and $fresh -ne $beforeInjection) { $injected = $fresh }
        }
        $marker = Get-RecoveryMarker
        if ($marker -and $marker -ne $before) { break }
    }
    $facts.faultInjected = [bool]$injected
    if (-not $marker -or $marker -eq $before) {
        if (-not $injected) {
            throw 'no fresh successful supervisor recovery marker (the VPN process never consumed the fault flag)'
        }
        throw 'no fresh successful supervisor recovery marker (fault injected, supervisor did not recover)'
    }
    $facts.kernelFaultRecovery = Wait-ActiveTun -Credential $credential
    $facts.kernelFaultReadyMs = $watch.ElapsedMilliseconds
    if (-not $facts.kernelFaultRecovery) { throw 'supervisor marker exists but active TUN is missing' }
    Write-Output ("RECOVERY kernel-fault pass ms={0}" -f $facts.kernelFaultReadyMs)

    $kill = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'force-stop', $BundleName)
    Start-Sleep -Seconds 1
    $appPid = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'pidof', $BundleName)
    if (($appPid.Lines -join '').Trim()) { throw 'process survived force-stop' }
    $watch.Restart()
    $launch = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility')
    if (($launch.Lines -join ' ') -notmatch 'start ability successfully') { throw ($launch.Lines -join ' ') }
    # No developer start command occurs here: the ordinary application launch must restore it.
    $facts.ordinaryLaunchRecovery = Wait-ActiveTun -Credential $credential
    $facts.ordinaryLaunchReadyMs = $watch.ElapsedMilliseconds
    if (-not $facts.ordinaryLaunchRecovery) { throw 'ordinary launch did not recover the requested session' }
    $facts.configAfterHash = Config-Hash
    if ($facts.configBeforeHash -cne $facts.configAfterHash) { throw 'saved configuration changed during recovery' }
    Write-Output ("RECOVERY ordinary-launch pass ms={0}" -f $facts.ordinaryLaunchReadyMs)

    $stop = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', 'stop')
    if (($stop.Lines -join ' ') -notmatch 'start ability successfully') { throw ($stop.Lines -join ' ') }
    $deadline = (Get-Date).AddSeconds(10)
    do {
        Start-Sleep -Milliseconds 500
        $response = Invoke-Controller -Port $LocalPort -Path '/version' -Secret $credential -TimeoutSec 1
    } while ($response.Ok -and (Get-Date) -lt $deadline)
    if ($response.Ok) { throw 'explicit stop did not close the controller' }
    Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'force-stop', $BundleName) | Out-Null
    Start-Sleep -Seconds 1
    $launch = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility')
    if (($launch.Lines -join ' ') -notmatch 'start ability successfully') { throw ($launch.Lines -join ' ') }
    Start-Sleep -Seconds 12
    $response = Invoke-Controller -Port $LocalPort -Path '/version' -Secret $credential -TimeoutSec 1
    $interfaces = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'ifconfig')
    $facts.explicitStopHonored = (-not $response.Ok -and ($interfaces.Lines -join ' ') -notmatch 'vpn-tun')
    if (-not $facts.explicitStopHonored) { throw 'stopped session unexpectedly returned on ordinary launch' }
    Write-Output 'RECOVERY explicit-stop pass'
    Write-EvidenceJson -Dir $EvidenceDir -Name 'auto-recovery.json' -Value $facts | Out-Null
    Write-ItemResult -Dir $EvidenceDir -Result (New-ItemResult -Item 'auto-recovery' -Status 'pass' -Evidence @((Join-Path $EvidenceDir 'auto-recovery.json'))) | Out-Null
} catch {
    Write-EvidenceJson -Dir $EvidenceDir -Name 'auto-recovery.json' -Value $facts | Out-Null
    Write-ItemResult -Dir $EvidenceDir -Result (New-ItemResult -Item 'auto-recovery' -Status 'fail' -Reason $_.Exception.Message -Evidence @($EvidenceDir)) | Out-Null
    throw
} finally { Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort }
