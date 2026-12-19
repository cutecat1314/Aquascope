# P0 item 1: the three read-only controller endpoints on a real device.
#
# Precondition: the VPN extension has been started from the smoke page and the kernel
# reports ready (hilog line `mihomo-p0 kernel ready`). The controller secret is shown on
# that page; pass it with -Secret.
#
# Asserts, for each of /version, /configs, /proxies: HTTP 200 and a JSON body that has the
# keys the UI later reads. Then asserts that the same request *without* the secret is
# rejected with 401. Raw bodies are stored so a reviewer can re-read them.
param(
    [string]$HdcPath = '',
    [string]$BundleName = '',
    [string]$Secret = '',
    [string]$EvidenceDir = '',
    [int]$LocalPort = 19090
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root $root -Label 'tri-interface' }

$hdc = Resolve-Hdc -HdcPath $HdcPath
$targets = @()
if ($hdc) { $targets = Get-HdcTargets -Hdc $hdc }
$code = Assert-DevicePrerequisites -Item 'tri-interface' -Dir $EvidenceDir -Hdc $hdc -Targets $targets -BundleName $BundleName
if ($code -ne 0) { exit $code }

# The controller only exists while the VPN extension runs, so a missing ability is the real
# blocker; reporting "secret not supplied" instead would point the operator at the wrong fix.
$code = Assert-MihomoAbility -Item 'tri-interface' -Dir $EvidenceDir -Hdc $hdc -BundleName $BundleName
if ($code -ne 0) { exit $code }

if (-not $Secret) {
    $result = New-ItemResult -Item 'tri-interface' -Status 'blocked' `
        -Reason 'controller secret not supplied; read it from the smoke page and pass -Secret' -Evidence @($EvidenceDir)
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 2
}

Get-ForwardedPort -Hdc $hdc -LocalPort $LocalPort | Out-Null

$checks = @(
    @{ name = 'version'; path = '/version'; required = @('version') },
    @{ name = 'configs'; path = '/configs'; required = @('mode', 'mixed-port', 'log-level') },
    @{ name = 'proxies'; path = '/proxies'; required = @('proxies') }
)

$problems = @()
$evidence = @()
$summary = [ordered]@{ item = 'tri-interface'; secret = 'provided'; endpoints = @() }

foreach ($check in $checks) {
    $response = Invoke-Controller -Port $LocalPort -Path $check.path -Secret $Secret
    $entry = [ordered]@{ endpoint = $check.path; status = $response.Status; ok = $response.Ok; bytes = $response.Body.Length }
    $evidence += (Write-EvidenceText -Dir $EvidenceDir -Name ("body-" + $check.name + ".json") -Lines @($response.Body))

    if (-not $response.Ok -or $response.Status -ne 200) {
        $entry['error'] = $response.Error
        $problems += ("{0}: status {1} {2}" -f $check.path, $response.Status, $response.Error)
    } else {
        try {
            $parsed = ConvertFrom-Json -InputObject $response.Body
            $entry['parsed'] = $true
            foreach ($key in $check.required) {
                if ($parsed.PSObject.Properties.Name -notcontains $key) {
                    $problems += ("{0}: missing key '{1}'" -f $check.path, $key)
                    $entry['missingKey'] = $key
                }
            }
            if ($check.name -eq 'version') { $entry['version'] = $parsed.version }
            if ($check.name -eq 'configs') {
                $entry['tunEnabled'] = ($parsed.tun.enable -eq $true)
                $entry['tunStack'] = "$($parsed.tun.stack)"
                if ($parsed.tun.enable -ne $true -or $parsed.tun.stack -ine 'gvisor' -or $parsed.tun.'file-descriptor' -le 0) {
                    $problems += '/configs: gVisor TUN with the supplied fd is not active'
                }
            }
            if ($check.name -eq 'proxies') { $entry['nodes'] = @($parsed.proxies.PSObject.Properties).Count }
        } catch {
            $problems += ("{0}: body is not JSON ({1})" -f $check.path, $_.Exception.Message)
            $entry['parsed'] = $false
        }
    }
    $summary['endpoints'] += $entry
}

# Same endpoint without the secret must be refused, otherwise the controller is open to
# any process on the device (INTERFACE-DELTA-P0 D5 documents the auth surface).
$anonymous = Invoke-Controller -Port $LocalPort -Path '/version'
$summary['anonymous'] = @{ status = $anonymous.Status; ok = $anonymous.Ok }
$evidence += (Write-EvidenceText -Dir $EvidenceDir -Name 'body-version-no-secret.txt' -Lines @($anonymous.Body))
if ($anonymous.Status -ne 401) {
    $problems += ("/version without the secret answered {0} instead of 401" -f $anonymous.Status)
}

$summary['problems'] = $problems
$path = Write-EvidenceJson -Dir $EvidenceDir -Name 'tri-interface.json' -Value $summary

Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort

if ($problems.Count -eq 0) {
    $result = New-ItemResult -Item 'tri-interface' -Status 'pass' -Evidence ($evidence + $path)
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 0
}
$result = New-ItemResult -Item 'tri-interface' -Status 'fail' -Reason ($problems -join '; ') -Evidence ($evidence + $path)
Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
exit 1
