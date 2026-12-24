# Self-test for the P0 device acceptance scripts.
#
# It proves two things without a device:
#   1. the scripts parse, and every verdict helper judges fixtures correctly (a good record
#      passes, each specific defect fails with the matching reason);
#   2. with no device attached nothing is ever reported as `pass` - every item comes back
#      `blocked` and run-all exits 2.
#
# It cannot prove that a real device run yields a pass; that only a device can do.
param([switch]$KeepEvidence)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$env:TEMP = (Join-Path $root 'build\tmp')
$env:TMP = $env:TEMP
New-Item -ItemType Directory -Force -Path $env:TEMP | Out-Null

$failures = @()
$checks = 0
function Check {
    param([bool]$Condition, [string]$What, [string]$Detail = '')
    $script:checks++
    if ($Condition) {
        Write-Output ("ok   {0}" -f $What)
    } else {
        $script:failures += $What
        Write-Output ("FAIL {0} {1}" -f $What, $Detail)
    }
}

Write-Output '== syntax'
$scripts = Get-ChildItem -Path $PSScriptRoot -Filter *.ps1 | Sort-Object Name
foreach ($script in $scripts) {
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($script.FullName, [ref]$tokens, [ref]$errors) | Out-Null
    Check -Condition ($errors.Count -eq 0) -What ("parses: " + $script.Name) -Detail (($errors | ForEach-Object { $_.Message }) -join '; ')
}

Write-Output '== stage record verdict'
$goodRecord = '{"totalMs":812,"kernelVersion":"v1.19.35","stages":[{"name":"init","ms":120},{"name":"secret","ms":30},{"name":"render","ms":4},{"name":"start","ms":540},{"name":"verify","ms":118}]}'
$good = Test-StageRecord -Record $goodRecord
Check -Condition ($good.Problems.Count -eq 0) -What 'a healthy record passes' -Detail ($good.Problems -join '; ')
Check -Condition ($good.Stages.Count -eq 5) -What 'healthy record exposes five stages' -Detail ("got " + $good.Stages.Count)
Check -Condition ([double]$good.TotalMs -eq 812) -What 'healthy record keeps its total'

$missingStage = '{"totalMs":812,"stages":[{"name":"init","ms":120},{"name":"secret","ms":30},{"name":"start","ms":540},{"name":"verify","ms":118}]}'
$missing = Test-StageRecord -Record $missingStage
Check -Condition (($missing.Problems -join ';') -like "*missing stage 'render'*") -What 'a missing stage fails with its name' -Detail ($missing.Problems -join '; ')

$negative = '{"totalMs":812,"stages":[{"name":"init","ms":-5},{"name":"secret","ms":30},{"name":"render","ms":4},{"name":"start","ms":540},{"name":"verify","ms":118}]}'
$negativeResult = Test-StageRecord -Record $negative
Check -Condition (($negativeResult.Problems -join ';') -like '*negative duration*') -What 'a negative duration fails' -Detail ($negativeResult.Problems -join '; ')

$tooFast = '{"totalMs":9,"stages":[{"name":"init","ms":2},{"name":"secret","ms":1},{"name":"render","ms":1},{"name":"start","ms":5},{"name":"verify","ms":1}]}'
$tooFastResult = Test-StageRecord -Record $tooFast
Check -Condition (($tooFastResult.Problems -join ';') -like '*stage sum*') -What 'a total smaller than its stage sum fails' -Detail ($tooFastResult.Problems -join '; ')
$fastValid = Test-StageRecord -Record ($tooFast -replace '"totalMs":9', '"totalMs":10')
Check -Condition ($fastValid.Problems.Count -eq 0) -What 'a measured fast startup is not rejected by an invented speed floor'

$notJson = Test-StageRecord -Record 'not json at all'
Check -Condition (($notJson.Problems -join ';') -like '*not JSON*') -What 'garbage is rejected, not parsed loosely' -Detail ($notJson.Problems -join '; ')

Write-Output '== ability probe verdict'
$dumpWithMihomo = @'
{
  "abilityInfos": [
    { "name": "EntryAbility", "type": 1 },
    { "name": "MihomoVpnAbility", "type": 502 }
  ]
}
'@
$withMihomo = Get-BundleAbilityProbe -Dump $dumpWithMihomo
Check -Condition ($withMihomo.Readable) -What 'a dump that lists the control ability is judged' -Detail ($withMihomo.Problems -join '; ')
Check -Condition ($withMihomo.Declared) -What 'a declared mihomo ability is reported as declared'

$dumpWithoutMihomo = @'
{
  "abilityInfos": [
    { "name": "EntryAbility", "type": 1 },
    { "name": "VpnTunnelAbility", "type": 502 }
  ]
}
'@
$withoutMihomo = Get-BundleAbilityProbe -Dump $dumpWithoutMihomo
Check -Condition ($withoutMihomo.Readable) -What 'a dump without the mihomo ability is still judged' -Detail ($withoutMihomo.Problems -join '; ')
Check -Condition (-not $withoutMihomo.Declared) -What 'an undeclared mihomo ability is reported as missing'

# Same shape as the real API 26 dump (31 section-based bm dump): page abilities live in
# hapModuleInfos[].abilityInfos and the VPN extension in hapModuleInfos[].extensionInfos.
# Getting this wrong is a false negative that would block the item forever after integration.
$dumpRealShape = @'
com.example.integrated:
{
    "hapModuleInfos": [
        {
            "abilityInfos": [
                { "name": "EntryAbility", "type": 1 }
            ],
            "extensionInfos": [
                { "name": "MihomoVpnAbility", "type": 502 }
            ]
        }
    ],
    "reqPermissionDetails": [ { "name": "ohos.permission.INTERNET" } ]
}
'@
$realShape = Get-BundleAbilityProbe -Dump $dumpRealShape
Check -Condition ($realShape.Declared) -What 'an extension ability inside extensionInfos is a declaration' -Detail 'API 26 keeps VPN extensions out of abilityInfos'

# The interesting near-miss: the ability name appears as a permission or module string but not
# as an ability name. A substring match would answer "declared" and hide the integration gap.
$dumpMentionOnly = @'
{
  "abilityInfos": [ { "name": "EntryAbility", "type": 1 } ],
  "reqPermissionDetails": [ { "name": "MihomoVpnAbility" } ]
}
'@
$mentionOnly = Get-BundleAbilityProbe -Dump $dumpMentionOnly
Check -Condition (-not $mentionOnly.Declared) -What 'a bare mention of the ability name is not a declaration'

$dumpUnreadable = 'error: bundle not found'
$unreadable = Get-BundleAbilityProbe -Dump $dumpUnreadable
Check -Condition (-not $unreadable.Readable) -What 'an unparsable dump is not judged' -Detail ($unreadable.Problems -join '; ')
Check -Condition (-not $unreadable.Declared) -What 'an unparsable dump never claims the ability is declared'

$emptyProbe = Get-BundleAbilityProbe -Dump ''
Check -Condition (-not $emptyProbe.Readable) -What 'an empty dump is not judged'

Write-Output '== ability gate wiring'
# Assert-MihomoAbility is what the item scripts actually call. Proving only the pure judge is
# not enough: a script that never calls the gate would still pass every check above. A stub
# hdc serves the dump, so this runs without a device and without waiting for real timeouts.
$dumpFile = Join-Path $env:TEMP 'fake-dump-without-ability.txt'
$dumpWithoutAbilityLines = @(
    'com.example.subject:',
    '{',
    '    "hapModuleInfos": [',
    '        {',
    '            "abilityInfos": [ { "name": "EntryAbility", "type": 1 } ],',
    '            "extensionInfos": [ { "name": "VpnTunnelAbility", "type": 502 } ]',
    '        }',
    '    ]',
    '}'
)
[System.IO.File]::WriteAllLines($dumpFile, $dumpWithoutAbilityLines, (New-Object System.Text.UTF8Encoding($false)))

$stubDumpHdc = Join-Path $env:TEMP 'fake-hdc-dump.cmd'
$stubLines = @(
    '@echo off',
    'if "%1"=="list" ( echo 5MT000000TEST & exit /b 0 )',
    'type "%FAKE_DUMP%"',
    'exit /b 0'
)
[System.IO.File]::WriteAllLines($stubDumpHdc, $stubLines, (New-Object System.Text.UTF8Encoding($false)))

$gateDir = Join-Path $env:TEMP 'gate-evidence'
New-Item -ItemType Directory -Force -Path $gateDir | Out-Null
$env:FAKE_DUMP = $dumpFile
$gateCode = Assert-MihomoAbility -Item 'gate-probe' -Dir $gateDir -Hdc $stubDumpHdc -BundleName com.example.subject
Check -Condition ($gateCode -eq 2) -What 'the gate blocks when the installed bundle lacks the ability' -Detail ("code " + $gateCode)
$gateResult = Join-Path $gateDir 'result-gate-probe.json'
Check -Condition (Test-Path -LiteralPath $gateResult) -What 'the gate writes a blocked record'
if (Test-Path -LiteralPath $gateResult) {
    $gateParsed = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($gateResult))
    Check -Condition ($gateParsed.status -eq 'blocked') -What 'the gate record is blocked, not failed'
    Check -Condition ("$($gateParsed.reason)" -like '*MihomoVpnAbility*') -What 'the gate names the missing ability'
}

$dumpWithAbilityLines = @(
    'com.example.subject:',
    '{',
    '    "hapModuleInfos": [',
    '        {',
    '            "abilityInfos": [ { "name": "EntryAbility", "type": 1 } ],',
    '            "extensionInfos": [ { "name": "MihomoVpnAbility", "type": 502 } ]',
    '        }',
    '    ]',
    '}'
)
[System.IO.File]::WriteAllLines($dumpFile, $dumpWithAbilityLines, (New-Object System.Text.UTF8Encoding($false)))
$gateCodeIntegrated = Assert-MihomoAbility -Item 'gate-probe' -Dir $gateDir -Hdc $stubDumpHdc -BundleName com.example.subject
Check -Condition ($gateCodeIntegrated -eq 0) -What 'the gate lets the item run once the ability is declared' -Detail ("code " + $gateCodeIntegrated)

# Every item that drives the kernel must call the gate; removing one call is the mutation this
# catches. 60-hap-package is excluded on purpose: it inspects the repository, not the device.
foreach ($name in @('10-tri-interface.ps1', '20-start-stop-20x.ps1', '30-stage-timing.ps1', '40-tun-forwarding.ps1', '50-background-recovery.ps1', '96-mitm-device.ps1')) {
    $text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot $name))
    Check -Condition ($text -match 'Assert-MihomoAbility') -What ("kernel-driving item calls the ability gate: " + $name)
}

Write-Output '== /connections verdict'
$connections = '{"connections":[{"id":"a","chains":["PROXY"],"metadata":{"host":"example.com","destinationIP":"93.184.216.34"}},{"id":"b","chains":[],"metadata":{"host":"ignored.example"}},{"id":"c","chains":["DIRECT"],"metadata":{}}]}'
$selection = Select-ProxiedConnections -Body $connections
Check -Condition ($selection.Entries.Count -eq 1) -What 'only chains+destination entries count as proxied' -Detail ("got " + $selection.Entries.Count)
Check -Condition ($selection.Total -eq 3) -What 'all connections are still counted' -Detail ("got " + $selection.Total)

$emptySelection = Select-ProxiedConnections -Body '{"connections":[]}'
Check -Condition ($emptySelection.Entries.Count -eq 0) -What 'an idle controller reports nothing proxied'

$staleSelection = Select-ProxiedConnections -Body $connections -ExcludeIds @('a')
Check -Condition ($staleSelection.Entries.Count -eq 0) -What 'a connection present before traffic generation cannot prove forwarding'

$brokenSelection = Select-ProxiedConnections -Body 'oops'
Check -Condition ($brokenSelection.Problems.Count -gt 0) -What 'a garbage connections body is a problem, not an empty list'

$transportEntries = (ConvertFrom-Json '{"connections":[{"metadata":{"type":"Tun","network":"tcp","dnsMode":"fake-ip","host":"example.com"},"upload":64,"download":128,"rule":"Match","chains":["DIRECT"]},{"metadata":{"type":"Tun","network":"udp"},"upload":48,"download":80,"rule":"Match","chains":["DIRECT"]}]}').connections
$transport = Get-TunProtocolEvidence -Entries $transportEntries
Check -Condition $transport.Complete -What 'fresh bidirectional TUN TCP, UDP, DNS and rules prove the transport'
Check -Condition (-not (Get-TunProtocolEvidence -Entries @($transportEntries[0])).Complete) -What 'TCP alone cannot pass UDP acceptance'
$transportEntries[1].metadata.type = 'HTTP'
Check -Condition (-not (Get-TunProtocolEvidence -Entries $transportEntries).Complete) -What 'HTTP proxy ingress cannot pass TUN UDP acceptance'
$transportEntries[1].metadata.type = 'Tun'
$transportEntries[1].download = 0
Check -Condition (-not (Get-TunProtocolEvidence -Entries $transportEntries).Complete) -What 'an unanswered UDP socket cannot prove forwarding'

Write-Output '== forwarding cleanup'
$originalInvokeHdc = (Get-Item Function:Invoke-Hdc).ScriptBlock
function Invoke-Hdc {
    param([string]$Hdc, [string[]]$Arguments)
    $script:cleanupArguments = $Arguments
    return @{ ExitCode = 0; Lines = @() }
}
try {
    Remove-ForwardedPort -Hdc fixture-hdc -LocalPort 19090 -RemotePort 9090
    Check -Condition (($script:cleanupArguments -join ' ') -eq 'fport rm tcp:19090 tcp:9090') -What 'hdc cleanup identifies both ends of the forward rule'
} finally { Set-Item Function:Invoke-Hdc -Value $originalInvokeHdc }

Write-Output '== debug start sequencing'
# Start-MihomoDebug is the one helper whose wall clock feeds the cold-start baseline, and its
# teardown wait is a poll instead of a fixed sleep. These scenarios drive it through a stub hdc so
# the sequencing is checked without a device: force-stop before polling, polling before launch,
# no wake when the first launch succeeds, wake exactly once on 10106102, a capped poll when the
# processes never disappear, and a bounded give-up when no fresh ready marker ever appears.
$stubStart = Join-Path $env:TEMP 'fake-hdc-start.cmd'
$stubStartLines = @(
    '@echo off',
    'echo %*>>"%FAKE_LOG%"',
    'if "%1"=="shell" goto shell',
    'exit /b 0',
    ':shell',
    'if "%2"=="ps" goto ps',
    'if "%2"=="hilog" goto hilog',
    'if "%2"=="aa" goto aa',
    'if "%2"=="uitest" goto wake',
    'if "%2"=="power-shell" goto wake',
    'exit /b 0',
    ':ps',
    'if exist "%FAKE_PS_BUSY%" (',
    '  if "%FAKE_PS_STICKY%"=="1" (',
    '    echo root 1234 com.aquascope.app',
    '  ) else (',
    '    del /q "%FAKE_PS_BUSY%" >nul',
    '    echo root 1234 com.aquascope.app',
    '  )',
    ') else (',
    '  echo root 1 init',
    ')',
    'exit /b 0',
    ':hilog',
    'if "%FAKE_NO_MARKER%"=="1" (',
    '  echo 01-01 00:00:00.000 1111 1111 I mihomo-dev version v1.19.35 ready in 100ms',
    '  exit /b 0',
    ')',
    'if exist "%FAKE_LAUNCHED%" (',
    '  echo 01-01 00:00:01.000 1234 1234 I mihomo-dev version v1.19.35 ready in 120ms',
    '  echo 01-01 00:00:01.010 1234 1234 I mihomo-dev secret=FAKESECRET0123456789abcdefghijklmn',
    ') else (',
    '  echo 01-01 00:00:00.000 1111 1111 I mihomo-dev version v1.19.35 ready in 100ms',
    ')',
    'exit /b 0',
    ':aa',
    'if "%3"=="start" (',
    '  if "%FAKE_LOCKED%"=="1" (',
    '    echo [Fail]ExecuteCommand failed, error code 10106102 The device screen is locked, unlock failed',
    '    exit /b 0',
    '  )',
    '  echo start ability successfully.',
    '  echo launched>"%FAKE_LAUNCHED%"',
    '  exit /b 0',
    ')',
    'exit /b 0',
    ':wake',
    'exit /b 0'
)
[System.IO.File]::WriteAllLines($stubStart, $stubStartLines, (New-Object System.Text.UTF8Encoding($false)))

function Invoke-StartScenario {
    param(
        [string]$Name,
        [switch]$Busy,
        [switch]$Sticky,
        [switch]$Locked,
        [switch]$NoMarker,
        [int]$TimeoutSec = 40
    )
    # PowerShell variable names are case-insensitive, so these must not reuse the switch
    # parameter names ($Busy would otherwise be a SwitchParameter and refuse a path).
    $logFile = Join-Path $env:TEMP ("fake-hdc-" + $Name + ".log")
    $busyFile = Join-Path $env:TEMP ("fake-ps-busy-" + $Name + ".txt")
    $launchedFile = Join-Path $env:TEMP ("fake-launched-" + $Name + ".txt")
    $evidenceFile = Join-Path $env:TEMP ("fake-evidence-" + $Name + ".txt")
    foreach ($file in @($logFile, $busyFile, $launchedFile, $evidenceFile)) {
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
    }
    if ($Busy) { [System.IO.File]::WriteAllText($busyFile, 'busy') }
    $env:FAKE_LOG = $logFile
    $env:FAKE_PS_BUSY = $busyFile
    $env:FAKE_LAUNCHED = $launchedFile
    $env:FAKE_PS_STICKY = if ($Sticky) { '1' } else { '0' }
    $env:FAKE_LOCKED = if ($Locked) { '1' } else { '0' }
    $env:FAKE_NO_MARKER = if ($NoMarker) { '1' } else { '0' }
    $script:EvidenceCommands = $evidenceFile
    $result = $null
    $elapsed = 0
    try {
        $startedAt = Get-Date
        $result = Start-MihomoDebug -Hdc $stubStart -BundleName 'com.aquascope.app' -TimeoutSec $TimeoutSec
        $elapsed = ((Get-Date) - $startedAt).TotalSeconds
    } finally {
        $script:EvidenceCommands = $null
    }
    $commands = @()
    if (Test-Path -LiteralPath $logFile) { $commands = @([System.IO.File]::ReadAllLines($logFile)) }
    $evidenceText = ''
    if (Test-Path -LiteralPath $evidenceFile) { $evidenceText = [System.IO.File]::ReadAllText($evidenceFile) }
    return @{ Result = $result; Commands = $commands; Evidence = $evidenceText; Elapsed = $elapsed }
}

function Get-CommandIndexes {
    param([string[]]$Commands, [string]$Pattern)
    $found = @()
    for ($i = 0; $i -lt $Commands.Count; $i++) {
        if ($Commands[$i] -match $Pattern) { $found += $i }
    }
    return $found
}

# 1. processes disappear on the second poll: the wait must end early, not after a fixed sleep.
$gone = Invoke-StartScenario -Name 'gone' -Busy
$gonePs = Get-CommandIndexes -Commands $gone.Commands -Pattern '^shell ps -ef'
$goneStart = Get-CommandIndexes -Commands $gone.Commands -Pattern '^shell aa start'
$goneStop = Get-CommandIndexes -Commands $gone.Commands -Pattern '^shell aa force-stop'
Check -Condition $gone.Result.Ready -What 'a fresh ready marker makes the debug start ready' -Detail $gone.Result.Reason
Check -Condition ($gone.Result.Secret -eq 'FAKESECRET0123456789abcdefghijklmn') -What 'the dev secret is read from the fresh marker' -Detail $gone.Result.Secret
Check -Condition ($gonePs.Count -eq 2) -What 'polling stops as soon as the processes are gone' -Detail ("polls " + $gonePs.Count)
Check -Condition ($goneStop.Count -eq 1 -and $goneStop[0] -lt $gonePs[0]) -What 'force-stop runs before the first poll'
Check -Condition ($goneStart.Count -eq 1 -and $gonePs[$gonePs.Count - 1] -lt $goneStart[0]) -What 'the launch happens after the processes are gone'
Check -Condition (@($gone.Commands | Where-Object { $_ -match 'uitest|power-shell' }).Count -eq 0) -What 'no wake is attempted when the first launch succeeds'
Check -Condition ($gone.Evidence -match 'secret=<redacted>' -and $gone.Evidence -notmatch 'FAKESECRET') -What 'the command log redacts the dev secret'

# 2. processes never disappear: the poll is capped and the launch still happens.
$sticky = Invoke-StartScenario -Name 'sticky' -Busy -Sticky
$stickyPs = Get-CommandIndexes -Commands $sticky.Commands -Pattern '^shell ps -ef'
$stickyStart = Get-CommandIndexes -Commands $sticky.Commands -Pattern '^shell aa start'
Check -Condition $sticky.Result.Ready -What 'a capped poll still launches the ability' -Detail $sticky.Result.Reason
Check -Condition ($stickyPs.Count -ge 10) -What 'a stuck teardown is polled repeatedly' -Detail ("polls " + $stickyPs.Count)
Check -Condition ($stickyStart.Count -eq 1 -and $stickyPs[$stickyPs.Count - 1] -lt $stickyStart[0]) -What 'the capped poll still precedes the launch'
Check -Condition ($sticky.Elapsed -lt 20) -What 'the capped poll does not stall the baseline' -Detail ("elapsed " + [math]::Round($sticky.Elapsed, 1))

# 3. locked screen: wake once, retry once, then report the lock instead of a vague failure.
$locked = Invoke-StartScenario -Name 'locked' -Locked
$lockedStart = Get-CommandIndexes -Commands $locked.Commands -Pattern '^shell aa start'
Check -Condition (-not $locked.Result.Ready) -What 'a locked screen is never reported as ready'
Check -Condition ($locked.Result.Reason -like '*screen locked*') -What 'a locked screen reports the lock as the reason' -Detail $locked.Result.Reason
Check -Condition ($lockedStart.Count -eq 2) -What 'a locked launch is retried exactly once' -Detail ("launches " + $lockedStart.Count)
Check -Condition (@($locked.Commands | Where-Object { $_ -match 'uitest uiInput dircFling' }).Count -eq 1) -What 'the wake gesture is issued once'
Check -Condition (@($locked.Commands | Where-Object { $_ -match 'power-shell setmode 602' }).Count -eq 1) -What 'the display mode is raised once'
Check -Condition ($locked.Elapsed -lt 10) -What 'a locked screen fails fast instead of waiting for a marker' -Detail ("elapsed " + [math]::Round($locked.Elapsed, 1))

# 4. launch succeeds but no fresh marker ever appears: give up on time with the marker reason.
$noMarker = Invoke-StartScenario -Name 'nomarker' -NoMarker -TimeoutSec 3
Check -Condition (-not $noMarker.Result.Ready) -What 'a missing fresh marker is never reported as ready'
Check -Condition ($noMarker.Result.Reason -like '*fresh ready marker*') -What 'a missing fresh marker names the marker as the reason' -Detail $noMarker.Result.Reason
Check -Condition ($noMarker.Elapsed -lt 20) -What 'a missing fresh marker respects the overall timeout' -Detail ("elapsed " + [math]::Round($noMarker.Elapsed, 1))

Write-Output '== MITM device verdict'
# 96-mitm-device.ps1 judges with the pure helpers below; each must accept a good
# fixture and reject the specific defect it exists for.
$recordLine = '01-01 00:00:00.000 1234 5678 I JSAPP mihomo-dev mitm-record id=1700000000001-7 host=example.com method=GET status=200 startedAt=1700000000001 durationMs=120 tunneled=false authMasked=true reqBody=false respBody=true reqBytes=420 respBytes=1256 error= nonce=ab12cd34'
$fields = Get-MitmDevFields -Line $recordLine
Check -Condition ($fields['id'] -eq '1700000000001-7' -and $fields['nonce'] -eq 'ab12cd34' -and $fields['error'] -eq '') -What 'a mitm-record line parses into its fields' -Detail (($fields.Keys | Sort-Object) -join ',')
$refusedFields = Get-MitmDevLine -Lines @('mihomo-dev mitm-record id=x host=example.com method=CONNECT status=0 tunneled=false authMasked=none reqBody=false respBody=false error=client tls handshake: tls: bad certificate nonce=zz99') -Marker 'mitm-record'
$refused = Get-MitmDevFields -Line $refusedFields
Check -Condition ($refused['error'] -eq 'client tls handshake: tls: bad certificate' -and $refused['nonce'] -eq 'zz99' -and $refused['status'] -eq '0') -What 'an error that contains spaces is kept whole up to the nonce'
$newest = Get-MitmDevLine -Lines @('mihomo-dev mitm-state records=1 nonce=1', 'mihomo-dev mitm-record id=a nonce=1', 'mihomo-dev mitm-record id=b nonce=1') -Marker 'mitm-record'
Check -Condition ($newest -like '*id=b*') -What 'the newest mitm-record line is the one taken'
Check -Condition ((Get-MitmDevLine -Lines @('mihomo-dev mitm-prefs nonce=1') -Marker 'mitm-record') -eq '') -What 'a missing marker answers an empty line, not a guess'

$globalRule = '{"type":"And","payload":"((NOT,(!(InName,mitm-out))) && (Network,tcp))","proxy":"MITM"}'
$goodRules = '{"rules":[' + $globalRule + ',{"type":"Match","payload":"","proxy":"DIRECT"}]}'
$rules = Test-MitmRules -Body $goodRules -MitmHost 'example.com'
Check -Condition ($rules.Problems.Count -eq 0 -and $rules.MatchLast -and $rules.MitmRules -eq 1 -and $rules.Total -eq 2) -What 'the global capture-all rule ahead of a final MATCH passes' -Detail ($rules.Problems -join '; ')
$rules = Test-MitmRules -Body '{"rules":[{"type":"Match","payload":"","proxy":"DIRECT"}]}' -MitmHost 'example.com'
Check -Condition (($rules.Problems -join ';') -like '*no rule routes traffic to the MITM proxy*') -What 'a kernel without the MITM route fails' -Detail ($rules.Problems -join '; ')
$rules = Test-MitmRules -Body ('{"rules":[{"type":"Match","payload":"","proxy":"DIRECT"},' + $globalRule + ']}') -MitmHost 'example.com'
Check -Condition (($rules.Problems -join ';') -like '*behind MATCH*') -What 'a MITM rule that MATCH shadows fails'
$rules = Test-MitmRules -Body ('{"rules":[' + $globalRule + ',{"type":"DomainSuffix","payload":"other","proxy":"DIRECT"}]}') -MitmHost 'example.com'
Check -Condition (($rules.Problems -join ';') -like '*MATCH is not the last rule*') -What 'MATCH not being the last rule fails'
$rules = Test-MitmRules -Body '{"rules":[{"type":"DomainSuffix","payload":"example.com","proxy":"MITM"},{"type":"Match","payload":"","proxy":"DIRECT"}]}' -MitmHost 'example.com'
Check -Condition (($rules.Problems -join ';') -like '*no global capture-all MITM rule*') -What 'a per-host allow-list rule alone no longer counts as capture-all' -Detail ($rules.Problems -join '; ')
$documentShape = '{"rules":[{"type":"And","payload":"((NOT,((InName,mitm-out))),(Network,tcp))","proxy":"MITM"},{"type":"Match","payload":"","proxy":"DIRECT"}]}'
$rules = Test-MitmRules -Body $documentShape -MitmHost 'example.com'
Check -Condition ($rules.Problems.Count -eq 0) -What 'the document-shape global capture rule is recognised' -Detail ($rules.Problems -join '; ')
$wrongChain = '{"rules":[{"type":"And","payload":"((NOT,(!(InName,other-out))) && (Network,tcp))","proxy":"MITM"},{"type":"Match","payload":"","proxy":"DIRECT"}]}'
$rules = Test-MitmRules -Body $wrongChain -MitmHost 'example.com'
Check -Condition ($rules.Problems.Count -gt 0) -What 'a global rule with the wrong bypass listener is not accepted'
$udpOnly = '{"rules":[{"type":"And","payload":"((NOT,(!(InName,mitm-out))) && (Network,udp))","proxy":"MITM"},{"type":"Match","payload":"","proxy":"DIRECT"}]}'
$rules = Test-MitmRules -Body $udpOnly -MitmHost 'example.com'
Check -Condition ($rules.Problems.Count -gt 0) -What 'a UDP-only AND rule is not a capture-all TCP rule'
$rules = Test-MitmRules -Body 'oops' -MitmHost 'example.com'
Check -Condition (($rules.Problems -join ';') -like '*not JSON*') -What 'a garbage rules body is rejected, not parsed loosely'

$proxies = Test-MitmProxies -Body '{"proxies":{"MITM":{"type":"Http","alive":true},"DIRECT":{"type":"Direct"}}}'
Check -Condition ($proxies.Problems.Count -eq 0 -and $proxies.Type -eq 'Http') -What 'the injected http outbound is recognised'
$proxies = Test-MitmProxies -Body '{"proxies":{"DIRECT":{"type":"Direct"}}}'
Check -Condition (($proxies.Problems -join ';') -like '*no MITM entry*') -What 'a kernel that did not load the outbound fails'

$record = Test-MitmRecord -Fields $fields -MitmHost 'example.com'
Check -Condition ($record.Problems.Count -eq 0 -and -not $record.Refused) -What 'a decrypted, masked record with a body passes'
foreach ($case in @(@('authMasked', 'false'), @('tunneled', 'true'), @('status', '502'), @('respBody', 'false'), @('host', 'other.example'))) {
    $tampered = $fields.Clone()
    $tampered[$case[0]] = $case[1]
    $verdict = Test-MitmRecord -Fields $tampered -MitmHost 'example.com'
    Check -Condition ($verdict.Problems.Count -gt 0) -What ('a record with ' + $case[0] + '=' + $case[1] + ' fails') -Detail ($verdict.Problems -join '; ')
}
$verdict = Test-MitmRecord -Fields $refused -MitmHost 'example.com'
Check -Condition ($verdict.Problems.Count -gt 0 -and -not $verdict.Refused) -What 'a refused handshake is not a decrypted record'
$verdict = Test-MitmRecord -Fields $refused -MitmHost 'example.com' -AllowRefused
Check -Condition ($verdict.Problems.Count -eq 0 -and $verdict.Refused) -What 'a refused handshake counts as "reached the proxy" only when asked'
$verdict = Test-MitmRecord -Fields @{} -MitmHost 'example.com'
Check -Condition (($verdict.Problems -join ';') -like '*no mitm-record line*') -What 'a missing record line fails'
$browser = $fields.Clone()
$browser['authMasked'] = 'none'
$verdict = Test-MitmRecord -Fields $browser -MitmHost 'example.com'
Check -Condition ($verdict.Problems.Count -gt 0) -What 'the default decrypted exchange still rejects an unmasked/missing Authorization header'
$verdict = Test-MitmRecord -Fields $browser -MitmHost 'example.com' -AllowUnmasked
Check -Condition ($verdict.Problems.Count -eq 0 -and -not $verdict.Refused) -What 'a browser GET without Authorization can prove a successful kernel hop'
$browser['respBody'] = 'false'
$verdict = Test-MitmRecord -Fields $browser -MitmHost 'example.com' -AllowUnmasked
Check -Condition ($verdict.Problems.Count -gt 0) -What 'the browser hop allowance never excuses a missing captured body'

$caFixture = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path 'test\fixtures\mitm-wizard-test-ca.pem'
$ca = Test-MitmCaCertificate -Pem (Get-Content -LiteralPath $caFixture -Raw)
Check -Condition ($ca.Problems.Count -eq 0 -and $ca.Fingerprint -eq '21d27964e68f7efe9e738d16bc5a7feacc5f8c8741b3ad5ad8fadc0503d4253f') -What 'the CA fingerprint is the SHA-256 over the DER (openssl agrees)' -Detail $ca.Fingerprint
$ca = Test-MitmCaCertificate -Pem "-----BEGIN CERTIFICATE-----`nAAAA`n-----END CERTIFICATE-----`n-----BEGIN EC PRIVATE KEY-----`nAAAA`n-----END EC PRIVATE KEY-----"
Check -Condition (($ca.Problems -join ';') -like '*private key*') -What 'CA material that contains a key is rejected'
$ca = Test-MitmCaCertificate -Pem 'not a certificate'
Check -Condition ($ca.Problems.Count -gt 0) -What 'a non-certificate is rejected'

$export = Test-MitmExportDocument -Json '{"exportedAt":1,"record":{"id":"a","host":"example.com"},"requestBody":"a=1","responseBody":"hello"}' -MitmHost 'example.com'
Check -Condition ($export.Problems.Count -eq 0) -What 'a complete export document passes'
$export = Test-MitmExportDocument -Json '{"exportedAt":1,"record":{"id":"a","host":"example.com"},"requestBody":"a=1"}' -MitmHost 'example.com'
Check -Condition (($export.Problems -join ';') -like '*lacks responseBody*') -What 'an export without a body field fails'
$export = Test-MitmExportDocument -Json ('{"exportedAt":1,"record":{"id":"a","host":"example.com"},"requestBody":"' + ('x' * 524289) + '","responseBody":""}')
Check -Condition (($export.Problems -join ';') -like '*above the 524288 byte limit*') -What 'an export above the 512 KiB body limit fails'
$export = Test-MitmExportDocument -Json '{"exportedAt":1,"record":{"id":"a","host":"example.com"},"requestBody":"-----BEGIN PRIVATE KEY-----","responseBody":""}'
Check -Condition (($export.Problems -join ';') -like '*private key*') -What 'an export that carries key material fails (red line R3)'
$export = Test-MitmExportDocument -Json '{"exportedAt":1,"record":{"id":"a","host":"other.example"},"requestBody":"","responseBody":""}' -MitmHost 'example.com'
Check -Condition (($export.Problems -join ';') -like '*not for example.com*') -What 'an export of another host does not count'
$export = Test-MitmExportDocument -Json ''
Check -Condition ($export.Problems.Count -gt 0) -What 'an empty export fails'

Write-Output '== MITM dev command nonce'
# Every mitm-* answer carries a nonce; an identical line from an earlier run
# must never be taken for this one. The stub answers each hilog dump with a
# stale line and a fresh one for whatever nonce the launch carried.
$originalInvokeHdc = (Get-Item Function:Invoke-Hdc).ScriptBlock
function Invoke-Hdc {
    param([string]$Hdc, [string[]]$Arguments)
    $script:devArguments = $Arguments
    if ($Arguments.Count -gt 1 -and $Arguments[1] -eq 'aa') {
        $script:devNonce = $Arguments[[Array]::IndexOf($Arguments, 'mitmNonce') + 1]
        $script:devLaunch = $Arguments
        return @{ ExitCode = 0; Lines = @('start ability successfully.') }
    }
    if ($Arguments.Count -gt 1 -and $Arguments[1] -eq 'hilog') {
        return @{ ExitCode = 0; Lines = @(
            'JSAPP mihomo-dev mitm-prefs enabled=true hosts=example.com scripts=true nonce=stale',
            ('JSAPP mihomo-dev mitm-state records=1 bodies=0 nonce=' + $script:devNonce),
            ('JSAPP mihomo-dev mitm-record id=1 host=example.com nonce=' + $script:devNonce)) }
    }
    return @{ ExitCode = 0; Lines = @() }
}
try {
    $answer = Invoke-MihomoDevCommand -Hdc stub-hdc -BundleName com.example.subject -Mode 'mitm-state' -AnswerMarkers @('mitm-state', 'mitm-record') -Parameters @{ mitmHost = 'example.com' } -TimeoutSec 5
    Check -Condition ($answer.Ok -and $answer.Lines.Count -eq 2) -What 'a dev command returns this run''s answers once the final marker shows' -Detail ($answer.Lines -join ' | ')
    Check -Condition (-not (($answer.Lines -join ' ') -match 'stale')) -What 'a stale answer from an earlier run is not returned'
    Check -Condition (($answer.Lines -join ' ') -like ('*nonce=' + $answer.Nonce + '*')) -What 'every returned line carries this run''s nonce'
    Check -Condition (($script:devLaunch -join ' ') -like '*--ps mihomoDev mitm-state --ps mitmHost example.com*') -What 'the mode and its parameters reach the launch command' -Detail ($script:devLaunch -join ' ')
    $stateFields = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $answer.Lines -Marker 'mitm-state')
    Check -Condition ($stateFields['records'] -eq '1' -and $stateFields['bodies'] -eq '0') -What 'the state line parses after nonce filtering'
    $silent = Invoke-MihomoDevCommand -Hdc stub-hdc -BundleName com.example.subject -Mode 'mitm-probe' -AnswerMarkers @('mitm-probe') -TimeoutSec 2
    $script:devLaunch = @()
    $empty = Invoke-MihomoDevCommand -Hdc stub-hdc -BundleName com.example.subject -Mode 'mitm-off' -AnswerMarkers @('mitm-prefs') -Parameters @{ mitmHosts = '' } -TimeoutSec 5
    Check -Condition (($script:devLaunch -join ' ') -notlike '*--ps mitmHosts*') -What 'an empty parameter value is omitted instead of binding an empty string' -Detail ($script:devLaunch -join ' ')

    Check -Condition (-not $silent.Ok) -What 'a mode that never answers is reported unanswered, not guessed'
} finally { Set-Item Function:Invoke-Hdc -Value $originalInvokeHdc }

Write-Output '== MITM body cleanup judge'
$exactClean = Test-MitmBodyCleanup -Before 10 -After 1 -Removed 9 -Keep 1
Check -Condition ($exactClean.Problems.Count -eq 0) -What 'exact cleanup passes' -Detail ($exactClean.Problems -join '; ')
$ringEvictedClean = Test-MitmBodyCleanup -Before 42 -After 1 -Removed 34 -Keep 1
Check -Condition ($ringEvictedClean.Problems.Count -eq 0) -What 'cleanup after concurrent ring eviction passes when 1 body remains' -Detail ($ringEvictedClean.Problems -join '; ')
$zeroRemoved = Test-MitmBodyCleanup -Before 10 -After 1 -Removed 0 -Keep 1
Check -Condition ($zeroRemoved.Problems.Count -gt 0) -What 'removing zero bodies fails when multiple existed'
$noDrop = Test-MitmBodyCleanup -Before 10 -After 10 -Removed 2 -Keep 1
Check -Condition ($noDrop.Problems.Count -gt 0) -What 'cleanup that does not reduce the body count fails'
$incomplete = Test-MitmBodyCleanup -Before 10 -After 5 -Removed 3 -Keep 1
Check -Condition ($incomplete.Problems.Count -gt 0) -What 'cleanup leaving extra bodies without removing enough fails'

Write-Output '== MITM loopback probe'
$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
$openPort = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
try {
    Check -Condition (Test-LoopbackPortOpen -Port $openPort -TimeoutMs 2000) -What 'a listening loopback port is reported open'
} finally { $listener.Stop() }
Check -Condition (-not (Test-LoopbackPortOpen -Port $openPort -TimeoutMs 1500)) -What 'a closed loopback port is reported closed'

Write-Output '== no device attached'
# This scenario must not depend on whether a real device happens to be plugged in: once one
# was attached, run-all stopped reporting everything as blocked and the self-test failed for
# the wrong reason. A stub hdc that always answers `[Empty]` makes the no-device case
# deterministic on any machine.
$stubHdc = Join-Path $env:TEMP 'fake-hdc-no-targets.cmd'
[System.IO.File]::WriteAllLines($stubHdc, @('@echo [Empty]'), (New-Object System.Text.UTF8Encoding($false)))
$runAll = Join-Path $PSScriptRoot 'run-all.ps1'
$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $runAll -BundleName com.example.selftest -SkipHap -HdcPath $stubHdc 2>&1
$runAllExit = $LASTEXITCODE
$text = ($out | ForEach-Object { "$_" }) -join "`n"
Check -Condition ($runAllExit -eq 2) -What 'run-all exits 2 when everything is blocked' -Detail ("exit " + $runAllExit)
Check -Condition ($text -notmatch 'passed') -What 'run-all never claims a pass without a device' -Detail $text
$evidenceDir = ''
foreach ($line in $out) {
    if ("$line" -like 'EVIDENCE_DIR *') { $evidenceDir = ("$line").Substring('EVIDENCE_DIR '.Length).Trim() }
}
Check -Condition ($evidenceDir -and (Test-Path -LiteralPath $evidenceDir)) -What 'run-all produced an evidence directory' -Detail $evidenceDir

if ($evidenceDir -and (Test-Path -LiteralPath $evidenceDir)) {
    $resultFiles = Get-ChildItem -Path $evidenceDir -Filter 'result-*.json'
    Check -Condition ($resultFiles.Count -ge 6) -What 'every item wrote a result file' -Detail ("got " + $resultFiles.Count)
    $allBlocked = $true
    foreach ($file in $resultFiles) {
        $parsed = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($file.FullName))
        if ($parsed.status -ne 'blocked') { $allBlocked = $false }
    }
    Check -Condition $allBlocked -What 'every result file says blocked' -Detail ($resultFiles.Name -join ', ')

    $mitm = Join-Path $evidenceDir 'result-mitm-device.json'
    Check -Condition (Test-Path -LiteralPath $mitm) -What 'run-all runs the MITM item and writes its result' -Detail ('mitm-device in table: ' + ($text -match 'mitm-device'))
    if (Test-Path -LiteralPath $mitm) {
        $mitmResult = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($mitm))
        Check -Condition ($mitmResult.status -eq 'blocked') -What 'the MITM item is blocked, not passed, without a device' -Detail $mitmResult.reason
    }

    $hap = Join-Path $evidenceDir 'result-hap-package.json'
    $hapOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '60-hap-package.ps1') -EvidenceDir $evidenceDir 2>&1
    $hapExit = $LASTEXITCODE
    Check -Condition ($hapExit -eq 2) -What 'hap-package reports blocked when no build is requested' -Detail ("exit " + $hapExit)
    if (Test-Path -LiteralPath $hap) {
        $hapResult = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($hap))
        Check -Condition ($hapResult.status -eq 'blocked') -What 'hap-package never reports pass without a build'
    } else {
        Check -Condition $false -What 'hap-package wrote a result file'
    }
}

# The MITM item on its own: no device -> blocked (exit 2, no check summary);
# a locked screen -> blocked with the lock as the reason, manual steps still written.
$mitmNoDevice = Join-Path $env:TEMP 'mitm-no-device'
if (Test-Path -LiteralPath $mitmNoDevice) { Remove-Item -LiteralPath $mitmNoDevice -Recurse -Force }
New-Item -ItemType Directory -Force -Path $mitmNoDevice | Out-Null
$mitmOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '96-mitm-device.ps1') -BundleName com.example.selftest -HdcPath $stubHdc -EvidenceDir $mitmNoDevice 2>&1
$mitmExit = $LASTEXITCODE
$mitmText = ($mitmOut | ForEach-Object { "$_" }) -join "`n"
Check -Condition ($mitmExit -eq 2) -What '96-mitm-device exits 2 without a device' -Detail ("exit " + $mitmExit + ' ' + $mitmText)
Check -Condition ($mitmText -notmatch 'MITM_DEVICE_OK') -What '96-mitm-device never claims MITM_DEVICE_OK without a device'
$mitmResultPath = Join-Path $mitmNoDevice 'result-mitm-device.json'
if (Test-Path -LiteralPath $mitmResultPath) {
    $mitmResult = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($mitmResultPath))
    Check -Condition ($mitmResult.status -eq 'blocked' -and "$($mitmResult.reason)" -like '*no device*') -What 'the blocked record names the missing device' -Detail $mitmResult.reason
} else {
    Check -Condition $false -What '96-mitm-device wrote a result file'
}
Check -Condition (-not (Test-Path -LiteralPath (Join-Path $mitmNoDevice 'mitm-checks.json'))) -What 'no check summary is written when nothing could run'

$lockedStub = Join-Path $env:TEMP 'fake-hdc-locked.cmd'
[System.IO.File]::WriteAllLines($lockedStub, @(
    '@echo off',
    'if "%1"=="list" ( echo 5MT000000TEST & exit /b 0 )',
    'if "%2"=="aa" ( echo [Fail]ExecuteCommand failed, error code 10106102 The device screen is locked, unlock failed & exit /b 0 )',
    'type "%FAKE_DUMP%"',
    'exit /b 0'
), (New-Object System.Text.UTF8Encoding($false)))
$mitmLocked = Join-Path $env:TEMP 'mitm-locked'
if (Test-Path -LiteralPath $mitmLocked) { Remove-Item -LiteralPath $mitmLocked -Recurse -Force }
New-Item -ItemType Directory -Force -Path $mitmLocked | Out-Null
$lockedOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '96-mitm-device.ps1') -BundleName com.example.subject -HdcPath $lockedStub -EvidenceDir $mitmLocked 2>&1
$lockedExit = $LASTEXITCODE
$lockedText = ($lockedOut | ForEach-Object { "$_" }) -join "`n"
Check -Condition ($lockedExit -eq 2) -What '96-mitm-device exits 2 on a locked screen' -Detail ("exit " + $lockedExit + ' ' + $lockedText)
$lockedResultPath = Join-Path $mitmLocked 'result-mitm-device.json'
if (Test-Path -LiteralPath $lockedResultPath) {
    $lockedResult = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($lockedResultPath))
    Check -Condition ($lockedResult.status -eq 'blocked' -and "$($lockedResult.reason)" -like '*screen locked*') -What 'the locked-screen record is blocked and names the lock' -Detail $lockedResult.reason
} else {
    Check -Condition $false -What '96-mitm-device wrote a result file for the locked screen'
}
$manualPath = Join-Path $mitmLocked 'mitm-manual-steps.txt'
if (Test-Path -LiteralPath $manualPath) {
    $manualText = [System.IO.File]::ReadAllText($manualPath)
    Check -Condition ($manualText -match 'D3' -and $manualText -match 'D9' -and $manualText -match 'never installs the CA') -What 'the manual steps (CA trust, refusal outcome) are written even when the run is blocked'
} else {
    Check -Condition $false -What 'the manual steps file was written'
}
foreach ($dir in @($mitmNoDevice, $mitmLocked)) {
    if (-not $KeepEvidence -and (Test-Path -LiteralPath $dir)) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

if (-not $KeepEvidence -and $evidenceDir -and (Test-Path -LiteralPath $evidenceDir)) {
    Remove-Item -LiteralPath $evidenceDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Output ''
if ($failures.Count -gt 0) {
    Write-Output ("DEVICE_SELFTEST_FAILED checks={0} failed={1}" -f $checks, $failures.Count)
    foreach ($failure in $failures) { Write-Output ("  - " + $failure) }
    exit 1
}
Write-Output ("DEVICE_SELFTEST_OK checks={0}" -f $checks)
exit 0
