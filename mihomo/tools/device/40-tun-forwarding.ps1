# P0 item 4: prove that device traffic really enters the kernel (TUN fd handoff).
#
# Require fresh TUN TCP and UDP entries with upload/download bytes, a fake-IP DNS
# mapping, and a matched rule/chain. Accumulate across polls because UDP entries can
# expire before TCP does. Baseline connections and HTTP proxy ingress never count.
#
# Traffic generation order:
#   1. -Manual     : the operator opens any website / app on the device, the script waits;
#   2. otherwise   : the script tries `hdc shell ping` and then `hdc shell curl`, records
#                    whether each exists, then waits -WaitSec for a connection to appear.
param(
    [string]$HdcPath = '',
    [string]$BundleName = '',
    [string]$Secret = '',
    [string]$EvidenceDir = '',
    [int]$LocalPort = 19090,
    [int]$WaitSec = 120,
    [switch]$Manual
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root $root -Label 'tun-forwarding' }

$hdc = Resolve-Hdc -HdcPath $HdcPath
$targets = @()
if ($hdc) { $targets = Get-HdcTargets -Hdc $hdc }
$code = Assert-DevicePrerequisites -Item 'tun-forwarding' -Dir $EvidenceDir -Hdc $hdc -Targets $targets -BundleName $BundleName
if ($code -ne 0) { exit $code }

# /connections is served by the kernel inside the VPN extension; without the ability there is
# nothing to read, so the item is blocked instead of failing on a refused connection.
$code = Assert-MihomoAbility -Item 'tun-forwarding' -Dir $EvidenceDir -Hdc $hdc -BundleName $BundleName
if ($code -ne 0) { exit $code }

if (-not $Secret) {
    $result = New-ItemResult -Item 'tun-forwarding' -Status 'blocked' `
        -Reason 'controller secret not supplied; /connections cannot be read' -Evidence @($EvidenceDir)
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 2
}

Get-ForwardedPort -Hdc $hdc -LocalPort $LocalPort | Out-Null
$evidence = @()
$log = @()
$problems = @()

$baseline = Invoke-Controller -Port $LocalPort -Path '/connections' -Secret $Secret
$baselinePath = Write-EvidenceText -Dir $EvidenceDir -Name 'connections-before.json' -Lines @($baseline.Body)
$evidence += $baselinePath
if (-not $baseline.Ok -or $baseline.Status -ne 200) {
    Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort
    $result = New-ItemResult -Item 'tun-forwarding' -Status 'fail' `
        -Reason ("/connections returned {0} {1}" -f $baseline.Status, $baseline.Error) -Evidence $evidence
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 1
}
$baselineSelection = Select-ProxiedConnections -Body $baseline.Body
$baselineCount = $baselineSelection.Total
$baselineIds = @($baselineSelection.Entries | ForEach-Object { "$($_.id)" })
if ($baselineSelection.Problems.Count -gt 0) { $problems += $baselineSelection.Problems }
$log += ("baseline connections={0}" -f $baselineCount)

if ($Manual) {
    Write-Output 'Please open any website on the device now (any app that uses the network).'
} else {
    $ping = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'ping', '-c', '2', '-W', '2', '1.1.1.1')
    $log += ("ping exit={0} out={1}" -f $ping.ExitCode, (($ping.Lines -join ' | ')))
    $curl = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'curl', '--max-time', '5', '-s', '-o', '/dev/null', '-w', 'http=%{http_code}', 'http://example.com')
    $log += ("curl exit={0} out={1}" -f $curl.ExitCode, (($curl.Lines -join ' | ')))
    # hdc shell traffic bypasses the VPN (its uid is outside the VPN routing rules), and the
    # device shell has no curl/nc anyway. `ping www.example.com` resolves to a real IP
    # (104.20.23.154) through the system resolver and creates no TUN UDP entry
    # (evidence 20261217-201439-tun-forwarding: udp=0 after the dns-ping).
    # Third-party app traffic does cross the TUN: opening a QUIC (HTTP/3) URL in the
    # system browser makes it send UDP/443, which yields bidirectional udp TUN entries.
    foreach ($url in @('https://cloudflare-quic.com/')) {
        $browser = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', 'com.huawei.hmos.browser', '-a', 'MainAbility', '-U', $url)
        $log += ("browser start url={0} exit={1} out={2}" -f $url, $browser.ExitCode, (($browser.Lines -join ' | ')))
    }
}

$observed = @{}
$protocols = Get-TunProtocolEvidence
$observedPath = ''
$deadline = (Get-Date).AddSeconds($WaitSec)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 500
    $response = Invoke-Controller -Port $LocalPort -Path '/connections' -Secret $Secret
    if (-not $response.Ok -or $response.Status -ne 200) { continue }
    $selection = Select-ProxiedConnections -Body $response.Body -ExcludeIds $baselineIds
    if ($selection.Problems.Count -gt 0) { continue }
    foreach ($entry in $selection.Entries) { $observed["$($entry.id)"] = $entry }
    $protocols = Get-TunProtocolEvidence -Entries @($observed.Values)
    if ($selection.Entries.Count -gt 0) {
        $observedPath = Write-EvidenceText -Dir $EvidenceDir -Name 'connections-after.json' -Lines @($response.Body)
    }
    $log += ("poll: fresh={0} tcp={1} udp={2} dns={3} rules={4}" -f $observed.Count, $protocols.Tcp.Count, $protocols.Udp.Count, $protocols.Dns.Count, $protocols.Rules.Count)
    if ($protocols.Complete) { break }
}

$logPath = Write-EvidenceText -Dir $EvidenceDir -Name 'tun-forwarding.log' -Lines $log
$evidence += $logPath
if ($observedPath) { $evidence += $observedPath }
$facts = @($observed.Values | ForEach-Object { [ordered]@{
    id = $_.id; type = $_.metadata.type; network = $_.metadata.network;
    host = $_.metadata.host; destinationPort = $_.metadata.destinationPort;
    dnsMode = $_.metadata.dnsMode; rule = $_.rule; rulePayload = $_.rulePayload;
    chains = $_.chains; upload = $_.upload; download = $_.download
} })
$summary = [ordered]@{ baselineCount = $baselineCount; freshConnections = $facts;
    tcp = $protocols.Tcp.Count; udp = $protocols.Udp.Count;
    fakeIpDns = $protocols.Dns.Count; matchedRules = $protocols.Rules.Count;
    complete = $protocols.Complete }
$evidence += Write-EvidenceJson -Dir $EvidenceDir -Name 'tun-forwarding.json' -Value $summary
Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort

if ($protocols.Complete) {
    $result = New-ItemResult -Item 'tun-forwarding' -Status 'pass' -Evidence $evidence
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 0
}

if ($problems.Count -eq 0) {
    $problems += ("incomplete fresh bidirectional TUN evidence within {0}s: tcp={1} udp={2} fake-ip-dns={3} rules={4}" -f $WaitSec, $protocols.Tcp.Count, $protocols.Udp.Count, $protocols.Dns.Count, $protocols.Rules.Count)
}
$result = New-ItemResult -Item 'tun-forwarding' -Status 'fail' -Reason ($problems -join '; ') -Evidence $evidence
Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
exit 1
