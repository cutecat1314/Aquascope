# Shared helpers for the P0 device acceptance scripts.
#
# Rules these helpers enforce (see docs/P0-DEVICE-RUNBOOK.md):
#   * every hdc command and its raw output is logged into the evidence directory, so a
#     verdict can always be traced back to what the device actually said;
#   * a check that cannot observe anything is `blocked`, never `pass` - no script in this
#     directory may invent a device result;
#   * missing prerequisites abort with a nonzero exit instead of being skipped silently.
#
# Dot-source it: `. "$PSScriptRoot\lib.ps1"`.

$script:EvidenceCommands = $null

function Resolve-Hdc {
    param([string]$HdcPath)

    if ($HdcPath -and (Test-Path -LiteralPath $HdcPath)) {
        return (Resolve-Path -LiteralPath $HdcPath).Path
    }
    if ($env:HDC -and (Test-Path -LiteralPath $env:HDC)) {
        return (Resolve-Path -LiteralPath $env:HDC).Path
    }
    $candidates = @(
        'D:\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe',
        'C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }
    $command = Get-Command hdc -ErrorAction SilentlyContinue
    if ($command -ne $null) {
        return $command.Source
    }
    return ''
}

function Get-HdcTargets {
    param([Parameter(Mandatory = $true)][string]$Hdc)

    $result = Invoke-Hdc -Hdc $Hdc -Arguments @('list', 'targets')
    $targets = @()
    foreach ($line in $result.Lines) {
        $text = $line.Trim()
        if ($text.Length -eq 0) { continue }
        if ($text -eq '[Empty]') { continue }
        $targets += $text
    }
    # The leading comma is required: PowerShell unrolls a single-element array on return, so
    # `return $targets` with one attached device yields the bare string. Callers then index it
    # as $targets[0] and get the first *character* of the serial (it printed "serial=5" for
    # 5MT0226331013880). Returning ,$targets keeps the array shape for 0, 1 or n devices.
    return ,$targets
}

function New-EvidenceDir {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$Label = 'p0'
    )

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $dir = Join-Path (Join-Path $Root 'build\device-evidence') "$stamp-$Label"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $script:EvidenceCommands = Join-Path $dir 'commands.log'
    $env:TEMP = (Join-Path $Root 'build\tmp')
    $env:TMP = $env:TEMP
    New-Item -ItemType Directory -Force -Path $env:TEMP | Out-Null
    return $dir
}

function Write-EvidenceText {
    param(
        [Parameter(Mandatory = $true)][string]$Dir,
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowEmptyCollection()][string[]]$Lines = @()
    )

    $path = Join-Path $Dir $Name
    $safe = @($Lines | ForEach-Object { $_ -replace 'secret=[^ ]+', 'secret=<redacted>' })
    [System.IO.File]::WriteAllLines($path, [string[]]$safe, (New-Object System.Text.UTF8Encoding($false)))
    return $path
}

function Write-EvidenceJson {
    param(
        [Parameter(Mandatory = $true)][string]$Dir,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)]$Value
    )

    $path = Join-Path $Dir $Name
    $json = ConvertTo-Json -InputObject $Value -Depth 8
    [System.IO.File]::WriteAllLines($path, @($json), (New-Object System.Text.UTF8Encoding($false)))
    return $path
}

function Invoke-Hdc {
    param(
        [Parameter(Mandatory = $true)][string]$Hdc,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )

    $output = & $Hdc @Arguments 2>&1
    $exitCode = $LASTEXITCODE
    $lines = @()
    foreach ($item in @($output)) {
        foreach ($piece in ("$item" -split "`r?`n")) {
            $lines += $piece
        }
    }
    if ($script:EvidenceCommands) {
        $record = @(
            ("$ hdc " + ($Arguments -join ' ')),
            ("  exit=" + $exitCode)
        )
        foreach ($line in $lines) { $record += ("  | " + ($line -replace 'secret=[^ ]+', 'secret=<redacted>')) }
        # $record is an Object[] because it is built with @(...) + +=. AppendAllLines has no
        # string[] overload (only IEnumerable<string>), and PowerShell 5.1 will not convert
        # Object[] to IEnumerable<string> implicitly, so the cast is required. Without it the
        # call throws MethodCountCouldNotFindBest and every stage script dies on its first hdc
        # command. WriteAllLines does not need this: it does have a string[] overload.
        [System.IO.File]::AppendAllLines($script:EvidenceCommands, [string[]]$record, (New-Object System.Text.UTF8Encoding($false)))
    }
    return @{ ExitCode = $exitCode; Lines = $lines }
}

function Get-HdcProp {
    param(
        [Parameter(Mandatory = $true)][string]$Hdc,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $result = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'param', 'get', $Name)
    return (($result.Lines | Where-Object { $_.Trim().Length -gt 0 }) -join ' ').Trim()
}

# Drive the Debug UIAbility hook, then consume its fresh readiness marker.
# The credential stays in memory and is never included in a result or command log.
function Start-MihomoDebug {
    param([string]$Hdc, [string]$BundleName, [int]$TimeoutSec = 40)
    # Callers ask for a *fresh* kernel+secret; an alive ability would just be
    # foregrounded by `aa start` and never emit a new ready marker. After a VPN
    # stop the extension teardown can take many seconds, so retry the launch.
    $deadlineAll = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadlineAll) {
        Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'aa', 'force-stop', $BundleName) | Out-Null
        # Wait for the processes to actually disappear instead of sleeping a
        # fixed 2.5 s: the startup baseline measures this wall clock, so a fixed
        # wait would report a slower cold start than the product really has. A
        # short floor keeps the VPN teardown from racing the launch.
        Start-Sleep -Milliseconds 800
        $goneDeadline = (Get-Date).AddMilliseconds(2500)
        while ((Get-Date) -lt $goneDeadline) {
            $ps = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'ps', '-ef')
            if (-not (@($ps.Lines) -match [regex]::Escape($BundleName))) { break }
            Start-Sleep -Milliseconds 100
        }
        $before = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'hilog', '-x')
        $old = @($before.Lines | Where-Object { $_ -match 'mihomo-dev version .* ready in' } | Select-Object -Last 1) -join ''
        $launch = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', 'start')
        if (($launch.Lines -join ' ') -match '10106102') {
            # HarmonyOS refuses to start abilities on a locked screen in
            # developer mode; wake once, then report a clear reason if a PIN is
            # still required.
            Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'uitest', 'uiInput', 'dircFling', '2', '2000') | Out-Null
            Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'power-shell', 'setmode', '602') | Out-Null
            $launch = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', 'start')
        }
        if (($launch.Lines -join ' ') -match '10106102') {
            return @{ Ready = $false; Secret = ''; Reason = 'device screen locked: unlock the phone (PIN) and disable auto-lock, then rerun' }
        }
        if (($launch.Lines -join ' ') -notmatch 'start ability successfully') {
            Start-Sleep -Milliseconds 1500
            continue
        }
        $attemptDeadline = (Get-Date).AddSeconds(18)
        while ((Get-Date) -lt $attemptDeadline -and (Get-Date) -lt $deadlineAll) {
            Start-Sleep -Milliseconds 500
            $dump = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'hilog', '-x')
            $fresh = @($dump.Lines | Where-Object { $_ -match 'mihomo-dev version .* ready in' } | Select-Object -Last 1) -join ''
            if ($fresh -and $fresh -ne $old) {
                $match = @($dump.Lines | Select-String 'mihomo-dev secret=([^ ]+)' | Select-Object -Last 1)
                if ($match.Count -gt 0) {
                    return @{ Ready = $true; Secret = $match[0].Matches[0].Groups[1].Value; Reason = '' }
                }
            }
        }
    }
    return @{ Ready = $false; Secret = ''; Reason = 'Debug start did not produce a fresh ready marker (screen locked, or VPN teardown still in progress)' }
}

function Get-HdcFileText {
    param(
        [Parameter(Mandatory = $true)][string]$Hdc,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $result = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'cat', $Path)
    if ($result.ExitCode -ne 0) { return $null }
    $text = ($result.Lines -join "`n").Trim()
    if ($text.Length -eq 0) { return $null }
    return $text
}

function Get-ForwardedPort {
    param(
        [Parameter(Mandatory = $true)][string]$Hdc,
        [int]$LocalPort = 19090,
        [int]$RemotePort = 9090
    )

    Invoke-Hdc -Hdc $Hdc -Arguments @('fport', "tcp:$LocalPort", "tcp:$RemotePort") | Out-Null
    return $LocalPort
}

function Remove-ForwardedPort {
    param(
        [Parameter(Mandatory = $true)][string]$Hdc,
        [int]$LocalPort = 19090,
        [int]$RemotePort = 9090
    )

    Invoke-Hdc -Hdc $Hdc -Arguments @('fport', 'rm', "tcp:$LocalPort", "tcp:$RemotePort") | Out-Null
}

<#
.SYNOPSIS
    Calls one external-controller endpoint through the forwarded host port.
.DESCRIPTION
    Returns @{ Ok; Status; Body; Error }. Status 0 means the request never reached the
    kernel (connection refused, timeout) which is a *different* finding from an HTTP
    error code, so the two are kept apart.
#>
function Invoke-Controller {
    param(
        [Parameter(Mandatory = $true)][int]$Port,
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Secret,
        [string]$Method = 'GET',
        [string]$Body,
        [int]$TimeoutSec = 5
    )

    $uri = "http://127.0.0.1:$Port$Path"
    $headers = @{}
    if ($Secret) { $headers['Authorization'] = "Bearer $Secret" }
    try {
        if ($Method -eq 'GET') {
            $response = Invoke-WebRequest -Uri $uri -Headers $headers -UseBasicParsing -TimeoutSec $TimeoutSec
        } else {
            $response = Invoke-WebRequest -Uri $uri -Method $Method -Headers $headers -Body $Body -UseBasicParsing -TimeoutSec $TimeoutSec
        }
        return @{ Ok = $true; Status = [int]$response.StatusCode; Body = $response.Content; Error = '' }
    } catch {
        $status = 0
        $body = ''
        $message = $_.Exception.Message
        $webResponse = $_.Exception.Response
        if ($webResponse -ne $null) {
            try { $status = [int]$webResponse.StatusCode } catch { $status = 0 }
            try {
                $stream = $webResponse.GetResponseStream()
                $reader = New-Object System.IO.StreamReader($stream)
                $body = $reader.ReadToEnd()
                $reader.Close()
            } catch { $body = '' }
        }
        return @{ Ok = $false; Status = $status; Body = $body; Error = $message }
    }
}

<#
.SYNOPSIS
    Builds the result object every item script reports.
#>
function New-ItemResult {
    param(
        [Parameter(Mandatory = $true)][string]$Item,
        [Parameter(Mandatory = $true)][string]$Status,
        [string]$Reason = '',
        [AllowEmptyCollection()][string[]]$Evidence = @()
    )

    if (@('pass', 'fail', 'blocked') -notcontains $Status) {
        throw "invalid status '$Status' for item '$Item' (expected pass/fail/blocked)"
    }
    return @{
        item     = $Item
        status   = $Status
        reason   = $Reason
        evidence = $Evidence
        at       = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')
    }
}

function Write-ItemResult {
    param(
        [Parameter(Mandatory = $true)][string]$Dir,
        [Parameter(Mandatory = $true)]$Result
    )

    $path = Write-EvidenceJson -Dir $Dir -Name ("result-" + $Result.item + ".json") -Value $Result
    Write-Output ("RESULT {0} {1} {2}" -f $Result.item, $Result.status, $path)
    if ($Result.reason) { Write-Output ("REASON {0}" -f $Result.reason) }
    return $path
}

<#
.SYNOPSIS
    Requires a device and a bundle name; emits a blocked record and returns an exit code
    when either is missing, so callers never have to invent a verdict.
#>
function Assert-DevicePrerequisites {
    param(
        [Parameter(Mandatory = $true)][string]$Item,
        [Parameter(Mandatory = $true)][string]$Dir,
        [string]$Hdc,
        [string[]]$Targets,
        [string]$BundleName = ''
    )

    if (-not $Hdc) {
        $result = New-ItemResult -Item $Item -Status 'blocked' -Reason 'hdc not found; set -HdcPath or $env:HDC' -Evidence @($Dir)
        Write-ItemResult -Dir $Dir -Result $result | Out-Null
        return 2
    }
    if (-not $Targets -or $Targets.Count -eq 0) {
        $result = New-ItemResult -Item $Item -Status 'blocked' -Reason 'no device attached (hdc list targets was empty)' -Evidence @($Dir)
        Write-ItemResult -Dir $Dir -Result $result | Out-Null
        return 2
    }
    if (-not $BundleName) {
        $result = New-ItemResult -Item $Item -Status 'blocked' -Reason 'bundle name not supplied (-BundleName)' -Evidence @($Dir)
        Write-ItemResult -Dir $Dir -Result $result | Out-Null
        return 2
    }
    return 0
}

<#
.SYNOPSIS
    Returns the raw text of one JSON array field inside a dump, or '' when there is none.
.DESCRIPTION
    `bm dump -n <bundle>` is *not* strict JSON: PowerShell's ConvertFrom-Json refuses the real
    dump with "dictionary contains duplicate keys metaData and metadata", and the output also
    starts with a `com.example.app:` header line. So the ability sections are sliced out by
    bracket matching instead of parsed. The scan is string-aware so a bracket inside a quoted
    value cannot end the array early.
#>
function Get-JsonArrayText {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory = $true)][string]$Key
    )

    if (-not $Text) { return '' }
    $needle = '"' + $Key + '"'
    $keyIndex = $Text.IndexOf($needle, [System.StringComparison]::Ordinal)
    if ($keyIndex -lt 0) { return '' }
    $open = $Text.IndexOf('[', $keyIndex)
    if ($open -lt 0) { return '' }
    $closeBrace = $Text.IndexOf('}', $keyIndex)
    if ($closeBrace -ge 0 -and $closeBrace -lt $open) { return '' }

    $depth = 0
    $inString = $false
    $escaped = $false
    for ($i = $open; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($inString) {
            if ($escaped) { $escaped = $false }
            elseif ($ch -eq '\') { $escaped = $true }
            elseif ($ch -eq '"') { $inString = $false }
            continue
        }
        if ($ch -eq '"') { $inString = $true; continue }
        if ($ch -eq '[') { $depth++ }
        elseif ($ch -eq ']') {
            $depth--
            if ($depth -eq 0) { return $Text.Substring($open, $i - $open + 1) }
        }
    }
    return ''
}

<#
.SYNOPSIS
    Tells whether a bundle dump declares one ability name.
.DESCRIPTION
    Only the ability arrays are searched (`abilityInfos`, plus the extension arrays that older
    and newer `bm dump` shapes use). A bare match over the whole dump would answer yes for a
    permission or module that merely mentions the name - on the real device the dump carries
    `"name"` for bundle, module, permission and state entries alike.
#>
function Test-AbilityDeclared {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Dump,
        [Parameter(Mandatory = $true)][string]$Ability
    )

    if (-not $Dump) { return $false }
    $pattern = '"name"\s*:\s*"' + [regex]::Escape($Ability) + '"'
    # On API 26 a VPN extension is listed in hapModuleInfos[].extensionInfos, while page
    # abilities sit in hapModuleInfos[].abilityInfos. Both are searched; the older
    # extensionAbilities/extensionAbilityInfos spellings are kept for other dumps.
    foreach ($section in @('abilityInfos', 'extensionInfos', 'extensionAbilities', 'extensionAbilityInfos')) {
        $arrayText = Get-JsonArrayText -Text $Dump -Key $section
        if ($arrayText -and [regex]::IsMatch($arrayText, $pattern)) { return $true }
    }
    return $false
}

<#
.SYNOPSIS
    Judges a `bm dump -n <bundle>` dump: is the probe usable, and is the ability declared?
.DESCRIPTION
    `Readable` also requires the control ability to be found. Without that control a "not
    declared" answer cannot be told apart from a dump we failed to parse, and reporting
    "the ability is missing" out of an unreadable dump would be a fabricated device result.
    Kept device-free so tools/device/test_device_scripts.ps1 can prove it with fixtures.
#>
function Get-BundleAbilityProbe {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Dump,
        [string]$Ability = 'MihomoVpnAbility',
        [string]$ControlAbility = 'EntryAbility'
    )

    $problems = @()
    $controlFound = Test-AbilityDeclared -Dump $Dump -Ability $ControlAbility
    if (-not $Dump) {
        $problems += 'bm dump produced no output'
    } elseif (-not $controlFound) {
        $problems += ("the dump does not even list the control ability '{0}', so it cannot be judged" -f $ControlAbility)
    }
    return @{
        Readable     = ($problems.Count -eq 0)
        ControlFound = $controlFound
        Declared     = (Test-AbilityDeclared -Dump $Dump -Ability $Ability)
        Problems     = $problems
    }
}

<#
.SYNOPSIS
    Blocks an item when the installed bundle does not ship the mihomo VPN ability.
.DESCRIPTION
    Every P0 item drives the kernel through `MihomoVpnAbility`. When that ability is not part
    of the installed HAP (the integration step in docs/P0-DEVICE-RUNBOOK.md has not happened)
    the item cannot observe anything, so it is `blocked` - never `fail`. The first real-device
    run reported start-stop and background-recovery as failures for exactly this reason: it
    force-stopped and measured the host app, not the kernel.
    Returns 0 to continue, or 2 after writing the blocked record.
#>
function Assert-MihomoAbility {
    param(
        [Parameter(Mandatory = $true)][string]$Item,
        [Parameter(Mandatory = $true)][string]$Dir,
        [Parameter(Mandatory = $true)][string]$Hdc,
        [Parameter(Mandatory = $true)][string]$BundleName,
        [string]$Ability = 'MihomoVpnAbility',
        [string]$ControlAbility = 'EntryAbility'
    )

    $dump = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'bm', 'dump', '-n', $BundleName)
    $text = ($dump.Lines -join "`n")
    $probe = Get-BundleAbilityProbe -Dump $text -Ability $Ability -ControlAbility $ControlAbility
    $path = Write-EvidenceText -Dir $Dir -Name 'bundle-abilities.txt' -Lines @($dump.Lines)

    if (-not $probe.Readable) {
        $reason = ("cannot read the ability list of {0}: {1}" -f $BundleName, ($probe.Problems -join '; '))
        $result = New-ItemResult -Item $Item -Status 'blocked' -Reason $reason -Evidence @($path)
        Write-ItemResult -Dir $Dir -Result $result | Out-Null
        return 2
    }
    if (-not $probe.Declared) {
        $reason = ("{0} does not declare {1}, so the mihomo kernel is not part of the installed HAP yet" -f $BundleName, $Ability)
        $result = New-ItemResult -Item $Item -Status 'blocked' -Reason $reason -Evidence @($path)
        Write-ItemResult -Dir $Dir -Result $result | Out-Null
        return 2
    }
    return 0
}

<#
.SYNOPSIS
    Judges the controller's p0-stages record.
.DESCRIPTION
    Returns @{ Problems; Stages; TotalMs; KernelVersion }. Kept here (instead of inside
    30-stage-timing.ps1) so tools/device/test_device_scripts.ps1 can prove the verdict
    logic with fixtures - a device is not required to test a parser.
#>
function Test-StageRecord {
    param(
        [Parameter(Mandatory = $true)][string]$Record,
        [string[]]$ExpectedStages = @('init', 'secret', 'render', 'start', 'verify'),
        [double]$MinimumTotalMs = 0,
        [double]$MaximumStageMs = 30000
    )

    $problems = @()
    $stages = @()
    $totalMs = 0
    $kernelVersion = ''
    try {
        $parsed = ConvertFrom-Json -InputObject $Record
    } catch {
        return @{ Problems = @("record is not JSON: " + $_.Exception.Message); Stages = @(); TotalMs = 0; KernelVersion = '' }
    }

    $totalMs = [double]$parsed.totalMs
    if ($parsed.PSObject.Properties.Name -contains 'kernelVersion') { $kernelVersion = "$($parsed.kernelVersion)" }
    $names = @()
    foreach ($stage in @($parsed.stages)) {
        $names += "$($stage.name)"
        $stages += [ordered]@{ name = "$($stage.name)"; ms = [double]$stage.ms }
        if ([double]$stage.ms -lt 0) { $problems += ("stage {0} has a negative duration" -f $stage.name) }
        if ([double]$stage.ms -gt $MaximumStageMs) { $problems += ("stage {0} took {1} ms (> {2} ms)" -f $stage.name, $stage.ms, $MaximumStageMs) }
    }
    foreach ($name in $ExpectedStages) {
        if ($names -notcontains $name) { $problems += ("missing stage '{0}'" -f $name) }
    }
    if (($names -join '|') -ne ($ExpectedStages -join '|')) {
        $problems += 'stage order or count differs from the startup contract'
    }
    $sum = 0.0
    foreach ($entry in $stages) { $sum += [double]$entry['ms'] }
    if ($totalMs -lt $sum) { $problems += 'total duration is less than its stage sum' }
    if ($totalMs -lt $MinimumTotalMs) {
        $problems += ("total {0} ms is below the minimum {1} ms" -f $totalMs, $MinimumTotalMs)
    }
    return @{ Problems = $problems; Stages = $stages; TotalMs = $totalMs; KernelVersion = $kernelVersion }
}

<#
.SYNOPSIS
    Picks the /connections entries that prove a proxied connection.
.DESCRIPTION
    An entry counts only when its chains array is non-empty and its metadata names either a
    host or a destinationIP. Returns @{ Problems; Entries; Total }.
#>
function Select-ProxiedConnections {
    param(
        [Parameter(Mandatory = $true)][string]$Body,
        [string[]]$ExcludeIds = @()
    )

    try {
        $parsed = ConvertFrom-Json -InputObject $Body
    } catch {
        return @{ Problems = @(' /connections body is not JSON'); Entries = @(); Total = 0 }
    }

    $entries = @($parsed.connections)
    $proxied = @()
    foreach ($entry in $entries) {
        if (-not $entry.id -or $ExcludeIds -contains "$($entry.id)") { continue }
        if ($null -eq $entry.chains) { continue }
        if (@($entry.chains).Count -eq 0) { continue }
        $destination = ''
        if ($entry.metadata) {
            if ($entry.metadata.host) { $destination = "$($entry.metadata.host)" }
            elseif ($entry.metadata.destinationIP) { $destination = "$($entry.metadata.destinationIP)" }
        }
        if ($destination) { $proxied += $entry }
    }
    return @{ Problems = @(); Entries = $proxied; Total = $entries.Count }
}

# A REST listener or an idle socket cannot prove the VPN transport. Require new
# TUN connections with bytes in both directions, and retain protocol/DNS/rule facts.
function Get-TunProtocolEvidence {
    param([object[]]$Entries = @())
    $tcp = @()
    $udp = @()
    $dns = @()
    $rules = @()
    foreach ($entry in $Entries) {
        if ($entry.metadata.type -ne 'Tun') { continue }
        if ([double]$entry.upload -le 0 -or [double]$entry.download -le 0) { continue }
        if ($entry.metadata.network -eq 'tcp') { $tcp += $entry }
        if ($entry.metadata.network -eq 'udp') { $udp += $entry }
        if ($entry.metadata.dnsMode -eq 'fake-ip' -and $entry.metadata.host) { $dns += $entry }
        if ($entry.rule -and @($entry.chains).Count -gt 0) { $rules += $entry }
    }
    return @{ Tcp = $tcp; Udp = $udp; Dns = $dns; Rules = $rules;
        Complete = ($tcp.Count -gt 0 -and $udp.Count -gt 0 -and $dns.Count -gt 0 -and $rules.Count -gt 0) }
}


# ---------------------------------------------------------------------------
# MITM device acceptance (96-mitm-device.ps1). The judges below are pure so
# test_device_scripts.ps1 can prove them with fixtures; only
# Invoke-MihomoDevCommand and Test-LoopbackPortOpen touch hdc or the network.
# ---------------------------------------------------------------------------

<#
.SYNOPSIS
    Parses the key=value fields of one `mihomo-dev mitm-*` log line.
.DESCRIPTION
    `error` may contain spaces, so its value runs up to the trailing ` nonce=`
    field, which every mitm-* answer carries (see DevMihomoEntry.ets).
#>
function Get-MitmDevFields {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Line)

    $fields = @{}
    $text = "$Line"
    $nonceAt = $text.LastIndexOf(' nonce=')
    if ($nonceAt -ge 0) {
        $fields['nonce'] = $text.Substring($nonceAt + 7).Trim()
        $text = $text.Substring(0, $nonceAt)
    }
    $errorAt = $text.IndexOf(' error=')
    if ($errorAt -ge 0) {
        $fields['error'] = $text.Substring($errorAt + 7)
        $text = $text.Substring(0, $errorAt)
    }
    foreach ($match in [regex]::Matches($text, '(?:^|\s)([A-Za-z]+)=(\S*)')) {
        $fields[$match.Groups[1].Value] = $match.Groups[2].Value
    }
    return $fields
}

<#
.SYNOPSIS
    The last answered line of one `mihomo-dev <Marker>` kind, or an empty string.
#>
function Get-MitmDevLine {
    param([AllowEmptyCollection()][string[]]$Lines = @(), [Parameter(Mandatory = $true)][string]$Marker)

    $found = @($Lines | Where-Object { $_ -match ("mihomo-dev " + [regex]::Escape($Marker) + "(\s|$)") })
    if ($found.Count -eq 0) { return '' }
    return [string]$found[-1]
}

function Get-RuleField {
    param($Rule, [string]$Name)
    if ($null -eq $Rule) { return '' }
    $property = $Rule.PSObject.Properties[$Name]
    if ($null -eq $property) { return '' }
    return [string]$property.Value
}

<#
.SYNOPSIS
    Judges `GET /rules`: the global capture-all rule routes every TCP connection
    (except traffic from the kernel bypass listener) to the MITM proxy and MATCH
    stays last.
.DESCRIPTION
    Capture no longer has a host allow-list. The kernel reports its own type
    spelling (`And`) and renders a composed AND payload with `&&`, so both the
    document shape `((NOT,((InName,mitm-out))),(Network,tcp))` and the rendered
    shape `((NOT,(!(InName,mitm-out))) && (Network,tcp))` are accepted.
    `-MitmHost` is kept for callers of the probe script and is not a gate any
    more: the global rule covers every host.
#>
function Test-MitmRules {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Body,
        [string]$MitmHost = ''
    )

    try {
        $parsed = ConvertFrom-Json -InputObject $Body
    } catch {
        return @{ Problems = @('GET /rules body is not JSON'); Total = 0; MitmRules = 0; MatchLast = $false }
    }
    $rules = @($parsed.rules)
    $problems = @()
    if ($rules.Count -eq 0) { $problems += 'GET /rules returned no rules' }
    $mine = @($rules | Where-Object { (Get-RuleField $_ 'proxy') -eq 'MITM' })
    if ($mine.Count -eq 0) { $problems += 'no rule routes traffic to the MITM proxy' }
    $hit = @($mine | Where-Object {
        $payload = Get-RuleField $_ 'payload'
        (Get-RuleField $_ 'type') -match '^And$' -and
        $payload -match '(?i)Network\s*,\s*tcp' -and
        $payload -match '(?i)InName\s*,\s*mitm-out'
    })
    if ($hit.Count -eq 0) {
        $seen = ($mine | ForEach-Object { '{0},{1}' -f (Get-RuleField $_ 'type'), (Get-RuleField $_ 'payload') }) -join ' '
        $problems += ('no global capture-all MITM rule (Network,tcp excluding mitm-out) (MITM rules seen: {0})' -f $seen)
    }
    $lastType = ''
    $lastPayload = ''
    if ($rules.Count -gt 0) {
        $lastType = Get-RuleField $rules[-1] 'type'
        $lastPayload = Get-RuleField $rules[-1] 'payload'
    }
    $matchLast = $lastType -eq 'Match'
    if (-not $matchLast) {
        $problems += ('MATCH is not the last rule (last is {0},{1})' -f $lastType, $lastPayload)
    }
    $firstMine = -1
    $firstMatch = -1
    for ($i = 0; $i -lt $rules.Count; $i++) {
        if ($firstMine -lt 0 -and (Get-RuleField $rules[$i] 'proxy') -eq 'MITM') { $firstMine = $i }
        if ($firstMatch -lt 0 -and (Get-RuleField $rules[$i] 'type') -eq 'Match') { $firstMatch = $i }
    }
    if ($firstMine -ge 0 -and $firstMatch -ge 0 -and $firstMine -gt $firstMatch) {
        $problems += 'a MITM rule sits behind MATCH and can never match'
    }
    return @{ Problems = $problems; Total = $rules.Count; MitmRules = $mine.Count; MatchLast = $matchLast }
}

<#
.SYNOPSIS
    Judges `GET /proxies`: the kernel loaded the `type: http` outbound named MITM.
#>
function Test-MitmProxies {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Body)

    try {
        $parsed = ConvertFrom-Json -InputObject $Body
    } catch {
        return @{ Problems = @('GET /proxies body is not JSON'); Type = '' }
    }
    $entry = $null
    $property = $parsed.PSObject.Properties['proxies']
    if ($null -ne $property) {
        $entry = $property.Value.PSObject.Properties['MITM']
    }
    if ($null -eq $entry) {
        return @{ Problems = @('GET /proxies has no MITM entry: the http outbound was not injected'); Type = '' }
    }
    $type = ''
    $typeProperty = $entry.Value.PSObject.Properties['type']
    if ($null -ne $typeProperty) { $type = [string]$typeProperty.Value }
    return @{ Problems = @(); Type = $type }
}

<#
.SYNOPSIS
    Judges one `mitm-record` answer for a decrypted exchange.
.DESCRIPTION
    With -AllowRefused a refused client handshake (the client does not trust the
    proxy CA) counts as "reached the proxy": that is evidence of the kernel hop,
    not of decryption, and the caller reports it as such.
#>
function Test-MitmRecord {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Fields,
        [Parameter(Mandatory = $true)][string]$MitmHost,
        [switch]$AllowRefused,
        # A browser is not the curl client that supplied Authorization above.
        # Its successful GET proves the kernel hop, not header masking; the
        # dedicated proxy exchange still checks masking without this switch.
        [switch]$AllowUnmasked
    )

    if (-not $Fields.ContainsKey('id')) { return @{ Problems = @('no mitm-record line was answered'); Refused = $false } }
    $errorText = [string]$Fields['error']
    if ($errorText.Length -gt 0) {
        if ($AllowRefused -and $errorText -like 'client tls handshake*') {
            return @{ Problems = @(); Refused = $true }
        }
        return @{ Problems = @('the record carries an error: ' + $errorText); Refused = $false }
    }
    $problems = @()
    if ([string]$Fields['host'] -ne $MitmHost) { $problems += ('record host is {0}, want {1}' -f $Fields['host'], $MitmHost) }
    if ([string]$Fields['tunneled'] -ne 'false') { $problems += 'the record is a blind tunnel, not an interception' }
    if ([string]$Fields['status'] -ne '200') { $problems += ('status is {0}, want 200' -f $Fields['status']) }
    if (-not $AllowUnmasked -and [string]$Fields['authMasked'] -ne 'true') { $problems += 'the Authorization header is not masked as ***' }
    if ([string]$Fields['respBody'] -ne 'true') { $problems += 'no response body file was kept' }
    return @{ Problems = $problems; Refused = $false }
}

<#
.SYNOPSIS
    Judges the CA PEM pulled from the device: a certificate, never a key, plus its SHA-256.
#>
function Test-MitmCaCertificate {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Pem)

    $problems = @()
    $fingerprint = ''
    if ($Pem -notmatch '-----BEGIN CERTIFICATE-----') { $problems += 'the CA file is not a PEM certificate' }
    if ($Pem -match 'PRIVATE KEY') { $problems += 'the CA file contains private key material' }
    if ($problems.Count -eq 0) {
        $block = [regex]::Match($Pem, '-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----', [System.Text.RegularExpressions.RegexOptions]::Singleline)
        $body = $block.Groups[1].Value
        try {
            $der = [Convert]::FromBase64String(($body -replace '\s', ''))
            $hash = [System.Security.Cryptography.SHA256]::Create().ComputeHash($der)
            $fingerprint = ($hash | ForEach-Object { $_.ToString('x2') }) -join ''
        } catch {
            $problems += 'the CA certificate body is not valid base64 DER'
        }
    }
    return @{ Problems = $problems; Fingerprint = $fingerprint }
}

<#
.SYNOPSIS
    Judges an exported exchange document: the four fields, no key material, bodies within the limit.
#>
function Test-MitmExportDocument {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Json,
        [string]$MitmHost = '',
        [int]$MaxBodyBytes = 524288
    )

    if ($Json.Trim().Length -eq 0) { return @{ Problems = @('the export is empty') } }
    try {
        $parsed = ConvertFrom-Json -InputObject $Json
    } catch {
        return @{ Problems = @('the export is not JSON') }
    }
    $problems = @()
    foreach ($name in @('exportedAt', 'record', 'requestBody', 'responseBody')) {
        if ($null -eq $parsed.PSObject.Properties[$name]) { $problems += ('the export lacks {0}' -f $name) }
    }
    if ($Json -match 'PRIVATE KEY') { $problems += 'the export contains private key material' }
    foreach ($name in @('requestBody', 'responseBody')) {
        $property = $parsed.PSObject.Properties[$name]
        if ($null -ne $property) {
            $bytes = [System.Text.Encoding]::UTF8.GetByteCount([string]$property.Value)
            if ($bytes -gt $MaxBodyBytes) { $problems += ('{0} is {1} bytes, above the {2} byte limit' -f $name, $bytes, $MaxBodyBytes) }
        }
    }
    $record = $parsed.PSObject.Properties['record']
    if ($MitmHost -ne '' -and $null -ne $record) {
        $hostProperty = $record.Value.PSObject.Properties['host']
        if ($null -eq $hostProperty -or [string]$hostProperty.Value -ne $MitmHost) {
            $problems += ('the exported record is not for {0}' -f $MitmHost)
        }
    }
    return @{ Problems = $problems }
}

<#
.SYNOPSIS
    Judges the body cleanup step under live capture-all traffic.
.DESCRIPTION
    While capture-all is active, the 200-record ring can evict older body files
    between the pre-clean state query and `mitm-clean`, or background traffic
    can land a fresh body right after cleanup. Cleanup still has to prove it
    actually deleted files and reduced the directory rather than doing nothing.
#>
function Test-MitmBodyCleanup {
    param(
        [int]$Before,
        [int]$After,
        [int]$Removed,
        [int]$Keep = 1
    )

    $problems = @()
    if ($Before -gt $Keep) {
        if ($Removed -le 0) {
            $problems += ('clean removed 0 bodies when {0} existed' -f $Before)
        }
        if ($After -ge $Before) {
            $problems += ('bodies {0} -> {1} after clean({2})' -f $Before, $After, $Keep)
        }
        if ($After -gt $Keep -and $Removed -lt ($Before - $Keep)) {
            $problems += ('removed={0}, bodies {1} -> {2} after clean({3})' -f $Removed, $Before, $After, $Keep)
        }
    } elseif ($After -gt $Before -and $Removed -eq 0) {
        $problems += 'clean removed nothing but the count changed'
    }
    return @{ Problems = $problems }
}

<#
.SYNOPSIS
    Runs one `mihomoDev` mode and returns the lines this run answered.
.DESCRIPTION
    Each call carries a fresh nonce and only hilog lines with that nonce are
    returned, so an identical answer from an earlier run is never mistaken for
    this one. It waits until the last -AnswerMarkers line shows up.
#>
function Invoke-MihomoDevCommand {
    param(
        [Parameter(Mandatory = $true)][string]$Hdc,
        [Parameter(Mandatory = $true)][string]$BundleName,
        [Parameter(Mandatory = $true)][string]$Mode,
        [Parameter(Mandatory = $true)][string[]]$AnswerMarkers,
        [hashtable]$Parameters = @{},
        [int]$TimeoutSec = 20
    )

    $nonce = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $arguments = @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', $Mode)
    foreach ($key in @($Parameters.Keys)) {
        $value = [string]$Parameters[$key]
        # PowerShell binds an empty array element to [string[]] with
        # "Cannot bind argument ... because it is an empty string"; the abilities
        # treat a missing parameter and an empty string alike (wantText -> '').
        if ($value.Length -eq 0) { continue }
        $arguments += @('--ps', $key, $value)
    }
    $arguments += @('--ps', 'mitmNonce', $nonce)
    $launch = Invoke-Hdc -Hdc $Hdc -Arguments $arguments
    $locked = (($launch.Lines -join ' ') -match '10106102')
    $finalMarker = 'mihomo-dev ' + [regex]::Escape($AnswerMarkers[-1]) + '(\s|$)'
    $answered = @()
    $complete = $false
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
        $dump = Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'hilog', '-x')
        $answered = @($dump.Lines | Where-Object { $_ -like '*mihomo-dev*' -and $_ -like ('*nonce=' + $nonce) })
        $complete = @($answered | Where-Object { $_ -match $finalMarker }).Count -gt 0
        if ($complete) { break }
    }
    return @{ Ok = $complete; Lines = $answered; Nonce = $nonce; Locked = $locked }
}

<#
.SYNOPSIS
    True when something accepts TCP connections on a loopback port.
#>
function Test-LoopbackPortOpen {
    param([Parameter(Mandatory = $true)][int]$Port, [int]$TimeoutMs = 3000)

    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $pending = $client.ConnectAsync('127.0.0.1', $Port)
        $open = $pending.Wait($TimeoutMs)
        if ($open) { return [bool]$client.Connected }
        return $false
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}
