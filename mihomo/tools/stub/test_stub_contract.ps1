# Contract test for the P1-P5 API layer, run against tools/stub/controller_stub.ps1.
#
# What this proves (and what it does not):
#   * the stub answers the documented endpoints with the documented status codes, and
#     refuses an unauthenticated request with 401 - so the client and the device scripts
#     are coding against a shape that matches the captured kernel responses;
#   * tools/device/lib.ps1 (Invoke-Controller, Select-ProxiedConnections) works against a
#     live HTTP endpoint, not just against fixtures;
#   * a wrong secret is detected as 401, not as "the endpoint is down".
#
# It does NOT prove anything about a real device or about mihomo itself: the fixtures are
# captured kernel responses, but the stub is still a stub. See docs/P1-P5-INTERFACES.md.
param(
    [int]$Port = 19091,
    [string]$Secret = 'stub-secret'
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\device\lib.ps1')

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$env:TEMP = (Join-Path $root 'build\tmp')
$env:TMP = $env:TEMP
New-Item -ItemType Directory -Force -Path $env:TEMP | Out-Null

$failures = @()
$checks = 0
function Check {
    param([bool]$Condition, [string]$What, [string]$Detail = '')
    $script:checks++
    if ($Condition) { Write-Output ("ok   {0}" -f $What) }
    else { $script:failures += $What; Write-Output ("FAIL {0} {1}" -f $What, $Detail) }
}

$stub = Join-Path $PSScriptRoot 'controller_stub.ps1'
$stubOut = Join-Path $root 'build\logs\stub-out.log'
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $stubOut) | Out-Null
$stubProcess = Start-Process -FilePath 'powershell.exe' `
    -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $stub, '-Port', "$Port", '-Secret', $Secret, '-Quiet') `
    -PassThru -WindowStyle Hidden -RedirectStandardOutput $stubOut -RedirectStandardError (Join-Path $root 'build\logs\stub-err.log')

try {
    $ready = $false
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Milliseconds 250
        if ($stubProcess.HasExited) { break }
        $probe = Invoke-Controller -Port $Port -Path '/version' -Secret $Secret -TimeoutSec 1
        if ($probe.Ok) { $ready = $true; break }
    }
    Check -Condition $ready -What 'stub answers /version with the secret' -Detail ("exit=" + $stubProcess.HasExited)

    if ($ready) {
        $version = Invoke-Controller -Port $Port -Path '/version' -Secret $Secret
        Check -Condition ($version.Status -eq 200) -What '/version is 200'
        $parsedVersion = ConvertFrom-Json -InputObject $version.Body
        Check -Condition ($parsedVersion.version -eq 'v1.19.35') -What '/version reports the pinned kernel version' -Detail $parsedVersion.version

        $configs = Invoke-Controller -Port $Port -Path '/configs' -Secret $Secret
        Check -Condition ($configs.Status -eq 200) -What '/configs is 200'
        $parsedConfigs = ConvertFrom-Json -InputObject $configs.Body
        Check -Condition ($parsedConfigs.PSObject.Properties.Name -contains 'mixed-port') -What '/configs carries mixed-port'

        $proxies = Invoke-Controller -Port $Port -Path '/proxies' -Secret $Secret
        Check -Condition ($proxies.Status -eq 200) -What '/proxies is 200'
        $parsedProxies = ConvertFrom-Json -InputObject $proxies.Body
        $names = $parsedProxies.proxies.PSObject.Properties.Name
        Check -Condition ($names -contains 'DIRECT') -What '/proxies lists DIRECT' -Detail ($names -join ',')

        $anonymous = Invoke-Controller -Port $Port -Path '/version'
        Check -Condition ($anonymous.Status -eq 401) -What 'no secret is refused with 401' -Detail ("status " + $anonymous.Status)

        $wrong = Invoke-Controller -Port $Port -Path '/version' -Secret 'not-the-secret'
        Check -Condition ($wrong.Status -eq 401) -What 'a wrong secret is refused with 401, not reported as down' -Detail ("status " + $wrong.Status)

        $missing = Invoke-Controller -Port $Port -Path '/not-an-endpoint' -Secret $Secret
        Check -Condition ($missing.Status -eq 404) -What 'an unknown path is 404'

        $put = Invoke-Controller -Port $Port -Path '/storage/p1-probe' -Secret $Secret -Method PUT -Body '{"stage":"p1"}'
        Check -Condition ($put.Status -eq 204) -What 'PUT /storage answers 204 like the kernel'
        $get = Invoke-Controller -Port $Port -Path '/storage/p1-probe' -Secret $Secret
        Check -Condition ($get.Status -eq 200 -and $get.Body -match 'p1') -What 'PUT then GET round-trips' -Detail $get.Body

        $unset = Invoke-Controller -Port $Port -Path '/storage/never-written' -Secret $Secret
        Check -Condition ($unset.Body.Trim() -eq 'null') -What 'an unset storage key answers null'

        $connections = Invoke-Controller -Port $Port -Path '/connections' -Secret $Secret
        $selection = Select-ProxiedConnections -Body $connections.Body
        Check -Condition ($selection.Entries.Count -eq 1) -What 'the fixture connection is recognised as proxied' -Detail ("got " + $selection.Entries.Count)

        $close = Invoke-Controller -Port $Port -Path '/connections/stub-1' -Secret $Secret -Method DELETE
        Check -Condition ($close.Status -eq 204) -What 'DELETE /connections/{id} answers 204'

        $patch = Invoke-Controller -Port $Port -Path '/configs' -Secret $Secret -Method PATCH -Body '{"mode":"global"}'
        Check -Condition ($patch.Status -eq 204) -What 'PATCH /configs answers 204'
    }
} finally {
    if ($stubProcess -and -not $stubProcess.HasExited) {
        Stop-Process -Id $stubProcess.Id -Force -ErrorAction SilentlyContinue
    }
}

Write-Output ''
if ($failures.Count -gt 0) {
    Write-Output ("STUB_CONTRACT_FAILED checks={0} failed={1}" -f $checks, $failures.Count)
    foreach ($failure in $failures) { Write-Output ("  - " + $failure) }
    exit 1
}
Write-Output ("STUB_CONTRACT_OK checks={0}" -f $checks)
exit 0
