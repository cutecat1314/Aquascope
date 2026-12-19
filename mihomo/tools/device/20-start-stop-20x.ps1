# P0 item 2: start/stop the kernel 20 times and observe every cycle.
#
# Two driving modes:
#   * default        - the Debug EntryAbility dispatches start/stop to the private VPN
#                      extension through --ps mihomoDev;
#   * -Manual        - the script prints "start now / stop now" and waits for the operator
#                      to press the buttons on the smoke page (the supported path today).
#
# In both modes the observation comes from fresh hilog markers, not from the
# command exit code: a cycle only counts when the kernel logged `mihomo-p0 kernel ready`
# and then `mihomo-p0 vpn ability destroyed`. Cycles that time out are reported with the
# raw hilog window, never rounded up to a pass.
param(
    [string]$HdcPath = '',
    [string]$BundleName = '',
    [string]$EvidenceDir = '',
    [int]$Cycles = 20,
    [int]$ReadyTimeoutSec = 40,
    [int]$StopTimeoutSec = 20,
    [switch]$Manual
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root $root -Label 'start-stop' }

$hdc = Resolve-Hdc -HdcPath $HdcPath
$targets = @()
if ($hdc) { $targets = Get-HdcTargets -Hdc $hdc }
$code = Assert-DevicePrerequisites -Item 'start-stop' -Dir $EvidenceDir -Hdc $hdc -Targets $targets -BundleName $BundleName
if ($code -ne 0) { exit $code }

# This item drives the kernel through the VPN extension ability. When the installed HAP does
# not ship it, force-stopping the bundle would measure the host app and blame the kernel for
# not logging ready - so the missing ability is a blocked prerequisite, not a failure.
$code = Assert-MihomoAbility -Item 'start-stop' -Dir $EvidenceDir -Hdc $hdc -BundleName $BundleName
if ($code -ne 0) { exit $code }

function Get-HilogText {
    param([Parameter(Mandatory = $true)][string]$Hdc)
    $dump = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'hilog', '-x')
    return ($dump.Lines -join "`n")
}

$readyMarker = 'mihomo-p0 kernel ready'
$destroyMarker = 'mihomo-p0 vpn ability destroyed'

$log = @("start-stop: cycles=$Cycles manual=$($Manual.IsPresent) bundle=$BundleName")
$cyclesObserved = @()
$problems = @()
$screenLocked = $false

# Begin from idle even when an earlier diagnostic left the extension running.
if (-not $Manual) {
    Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', 'stop') | Out-Null
    Start-Sleep -Seconds 2
}

for ($i = 1; $i -le $Cycles; $i++) {
    $before = Get-HilogText -Hdc $hdc
    $lastReady = @($before -split "`n" | Where-Object { $_ -like "*$readyMarker*" } | Select-Object -Last 1) -join ''
    $lastDestroy = @($before -split "`n" | Where-Object { $_ -like "*$destroyMarker*" } | Select-Object -Last 1) -join ''

    $startedAt = Get-Date
    $startNote = ''
    if ($Manual) {
        Write-Output ("CYCLE {0}/{1}: press START on the device now" -f $i, $Cycles)
    } else {
        $start = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', 'start')
        $startNote = (($start.Lines | Where-Object { $_.Trim().Length -gt 0 }) -join ' | ')
        if ($startNote -match '10106102') { $screenLocked = $true }
        $log += ("cycle {0}: aa start exit={1} out={2}" -f $i, $start.ExitCode, $startNote)
    }

    $ready = $false
    $readyMs = -1
    $deadline = (Get-Date).AddSeconds($ReadyTimeoutSec)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 800
        $now = Get-HilogText -Hdc $hdc
        $latest = @($now -split "`n" | Where-Object { $_ -like "*$readyMarker*" } | Select-Object -Last 1) -join ''
        if ($latest -and $latest -ne $lastReady) {
            $ready = $true
            $readyMs = [int]((Get-Date) - $startedAt).TotalMilliseconds
            break
        }
    }

    $stopObserved = $false
    $resourcesReleased = $false
    $stopNote = ''
    if ($ready) {
        if ($Manual) {
            Write-Output ("CYCLE {0}/{1}: press STOP on the device now" -f $i, $Cycles)
        } else {
            $stop = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', 'stop')
            $stopNote = (($stop.Lines | Where-Object { $_.Trim().Length -gt 0 }) -join ' | ')
            if ($stopNote -match '10106102') { $screenLocked = $true }
        }
        $stopDeadline = (Get-Date).AddSeconds($StopTimeoutSec)
        while ((Get-Date) -lt $stopDeadline) {
            Start-Sleep -Milliseconds 800
            $now = Get-HilogText -Hdc $hdc
            $latest = @($now -split "`n" | Where-Object { $_ -like "*$destroyMarker*" } | Select-Object -Last 1) -join ''
            if ($latest -and $latest -ne $lastDestroy) {
                $stopObserved = $true
                $ports = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'netstat', '-lntu')
                $tun = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'ifconfig', 'vpn-tun')
                # This device netstat prints connected TCP rows even with -l.
                # TIME_WAIT is a closed connection, not a leaked listener.
                $open = @($ports.Lines | Where-Object {
                    $_ -match '127\.0\.0\.1:(9090|7890|1053)\s' -and
                    ($_ -match 'LISTEN\s*$' -or $_ -match '^udp')
                })
                $tunPresent = @($tun.Lines | Where-Object { $_ -match '172\.19\.0\.1' }).Count -gt 0
                $resourcesReleased = ($ports.ExitCode -eq 0 -and $open.Count -eq 0 -and -not $tunPresent)
                if ($resourcesReleased) { break }
            }
        }
    }

    $cyclesObserved += [ordered]@{
        cycle         = $i
        ready         = $ready
        readyMs       = $readyMs
        stopObserved  = $stopObserved
        resourcesReleased = $resourcesReleased
        startNote     = $startNote
        stopNote      = $stopNote
    }
    $log += ("cycle {0}: ready={1} readyMs={2} stop={3}" -f $i, $ready, $readyMs, $stopObserved)

    if (-not $ready) {
        $problems += ("cycle {0}: kernel never logged ready within {1}s" -f $i, $ReadyTimeoutSec)
        # One unexplained cycle is enough: keep the raw window and stop early instead of
        # spending 19 more timeouts on the same failure.
        $log += ("cycle {0}: aborting the remaining cycles (first failure kept verbatim)" -f $i)
        $log += (($now -split "`n") | Select-Object -Last 200)
        break
    }
    if (-not $stopObserved -or -not $resourcesReleased) {
        $problems += ("cycle {0}: stop/resource cleanup was not observed within {1}s" -f $i, $StopTimeoutSec)
        $log += (($now -split "`n") | Select-Object -Last 200)
        break
    }
}

$logPath = Write-EvidenceText -Dir $EvidenceDir -Name 'start-stop.log' -Lines $log
$summary = [ordered]@{
    item          = 'start-stop'
    requested     = $Cycles
    observed      = $cyclesObserved.Count
    manual        = $Manual.IsPresent
    cycles        = $cyclesObserved
    problems      = $problems
    readyMarker   = $readyMarker
    destroyMarker = $destroyMarker
}
$summaryPath = Write-EvidenceJson -Dir $EvidenceDir -Name 'start-stop.json' -Value $summary

$allReady = ($cyclesObserved.Count -eq $Cycles)
foreach ($cycle in $cyclesObserved) {
    if (-not $cycle['ready'] -or -not $cycle['stopObserved'] -or -not $cycle['resourcesReleased']) { $allReady = $false }
}

if ($allReady -and $problems.Count -eq 0) {
    $result = New-ItemResult -Item 'start-stop' -Status 'pass' -Evidence @($logPath, $summaryPath)
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 0
}

$reason = if ($problems.Count -gt 0) { $problems -join '; ' } else { "only $($cyclesObserved.Count)/$Cycles cycles were observed" }
if ($screenLocked) {
    $result = New-ItemResult -Item 'start-stop' -Status 'blocked' -Reason ('device screen locked (10106102); completed cycles are retained; ' + $reason) -Evidence @($logPath, $summaryPath)
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 2
}
$result = New-ItemResult -Item 'start-stop' -Status 'fail' -Reason $reason -Evidence @($logPath, $summaryPath)
Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
exit 1
