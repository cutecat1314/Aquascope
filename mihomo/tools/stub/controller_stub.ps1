# A stub external-controller for host-side contract tests.
#
# It speaks the *shape* of the mihomo v1.19.35 controller (see docs/INTERFACE-DELTA-P0.md)
# so the P0/P1 client code and the device acceptance scripts can be exercised without a
# device and without a kernel. It is NOT a mihomo emulator: it answers a fixed set of
# endpoints from fixtures and refuses everything else with 404.
#
# Deliberate properties:
#   * a request without the right bearer token gets 401, exactly like the real kernel
#     (hub/route/server.go:351-357), so a script that forgets the secret fails here too;
#   * writes answer 204 and are stored, so `PUT /storage/{key}` round-trips;
#   * it binds a TcpListener on 127.0.0.1 only, never a wildcard address.
#
# Used by tools/stub/test_stub_contract.ps1. Never ship it.
param(
    [int]$Port = 19091,
    [string]$Secret = 'stub-secret',
    [string]$FixtureDir = '',
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

if (-not $FixtureDir) { $FixtureDir = Join-Path $PSScriptRoot 'fixtures' }

$store = @{}
function Read-Fixture([string]$Name) {
    $path = Join-Path $FixtureDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    return [System.IO.File]::ReadAllText($path)
}

$version = Read-Fixture 'version.json'
$configs = Read-Fixture 'configs.json'
$proxies = Read-Fixture 'proxies.json'
$connections = Read-Fixture 'connections.json'
if (-not $version -or -not $configs -or -not $proxies) {
    throw "STUB_FAILED: missing fixtures in $FixtureDir (need version.json, configs.json, proxies.json)"
}
if (-not $connections) { $connections = '{"downloadTotal":0,"uploadTotal":0,"connections":[]}' }

$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
$listener.Start()
Write-Output ("STUB_LISTENING 127.0.0.1:{0} secret={1}" -f $Port, $Secret)

function Send-Response {
    param(
        [Parameter(Mandatory = $true)][System.Net.Sockets.NetworkStream]$Stream,
        [int]$Status,
        [string]$Body
    )
    $reason = switch ($Status) {
        200 { 'OK' }
        204 { 'No Content' }
        401 { 'Unauthorized' }
        404 { 'Not Found' }
        default { 'Status' }
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $head = "HTTP/1.1 $Status $reason`r`nContent-Type: application/json`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n"
    $headBytes = [System.Text.Encoding]::ASCII.GetBytes($head)
    $Stream.Write($headBytes, 0, $headBytes.Length)
    if ($Status -ne 204 -and $bytes.Length -gt 0) { $Stream.Write($bytes, 0, $bytes.Length) }
    $Stream.Flush()
}

function Read-Request {
    param([Parameter(Mandatory = $true)][System.Net.Sockets.NetworkStream]$Stream)
    $buffer = New-Object byte[] 8192
    $builder = New-Object System.Text.StringBuilder
    $read = 0
    while ($true) {
        $read = $Stream.Read($buffer, 0, $buffer.Length)
        if ($read -le 0) { break }
        [void]$builder.Append([System.Text.Encoding]::ASCII.GetString($buffer, 0, $read))
        if ($builder.ToString() -match "`r`n`r`n") { break }
    }
    $text = $builder.ToString()
    $split = $text.IndexOf("`r`n`r`n")
    if ($split -lt 0) { return $null }
    $head = $text.Substring(0, $split)
    $body = $text.Substring($split + 4)
    $lines = $head -split "`r`n"
    $requestLine = $lines[0] -split ' '
    $headers = @{}
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $colon = $lines[$i].IndexOf(':')
        if ($colon -gt 0) {
            $headers[$lines[$i].Substring(0, $colon).Trim().ToLower()] = $lines[$i].Substring($colon + 1).Trim()
        }
    }
    $length = 0
    if ($headers.ContainsKey('content-length')) { $length = [int]$headers['content-length'] }
    while ($body.Length -lt $length) {
        $read = $Stream.Read($buffer, 0, $buffer.Length)
        if ($read -le 0) { break }
        $body += [System.Text.Encoding]::UTF8.GetString($buffer, 0, $read)
    }
    return @{ Method = $requestLine[0]; Path = $requestLine[1]; Headers = $headers; Body = $body }
}

try {
    while ($true) {
        $client = $listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream()
            $request = Read-Request -Stream $stream
            if ($null -eq $request) { continue }

            $path = $request.Path
            $queryIndex = $path.IndexOf('?')
            if ($queryIndex -ge 0) { $path = $path.Substring(0, $queryIndex) }

            # Bearer auth first: an unauthenticated request must never reach a handler.
            $authorized = $false
            if ($request.Headers.ContainsKey('authorization')) {
                $authorized = ($request.Headers['authorization'] -eq "Bearer $Secret")
            }
            if (-not $authorized) {
                Send-Response -Stream $stream -Status 401 -Body '{"message":"Unauthorized"}'
                continue
            }

            $status = 200
            $body = ''
            switch ($request.Method) {
                'GET' {
                    switch -Regex ($path) {
                        '^/version$' { $body = $version }
                        '^/configs$' { $body = $configs }
                        '^/proxies$' { $body = $proxies }
                        '^/connections$' { $body = $connections }
                        '^/group$' { $body = '{"groups":[]}' }
                        '^/rules$' { $body = '{"rules":[]}' }
                        '^/providers/proxies$' { $body = '{"providers":{}}' }
                        '^/providers/rules$' { $body = '{"providers":{}}' }
                        '^/storage/(?<key>[^/]+)$' {
                            $key = $Matches['key']
                            if ($store.ContainsKey($key)) { $body = $store[$key] } else { $body = 'null' }
                        }
                        default { $status = 404; $body = '{"message":"Not Found"}' }
                    }
                }
                'PUT' {
                    if ($path -match '^/storage/(?<key>[^/]+)$') {
                        $store[$Matches['key']] = $request.Body
                        $status = 204
                        $body = ''
                    } elseif ($path -match '^/configs$') {
                        $status = 204
                        $body = ''
                    } else {
                        $status = 404
                        $body = '{"message":"Not Found"}'
                    }
                }
                'PATCH' {
                    if ($path -match '^/configs$' -or $path -match '^/rules/disable$') {
                        $status = 204
                        $body = ''
                    } else {
                        $status = 404
                        $body = '{"message":"Not Found"}'
                    }
                }
                'DELETE' {
                    if ($path -match '^/connections/') {
                        $status = 204
                        $body = ''
                    } else {
                        $status = 404
                        $body = '{"message":"Not Found"}'
                    }
                }
                default {
                    $status = 404
                    $body = '{"message":"Not Found"}'
                }
            }
            Send-Response -Stream $stream -Status $status -Body $body
            if (-not $Quiet) {
                Write-Output ("STUB {0} {1} -> {2}" -f $request.Method, $request.Path, $status)
            }
        } catch {
            Write-Output ("STUB_ERROR {0}" -f $_.Exception.Message)
        } finally {
            $client.Close()
        }
    }
} finally {
    $listener.Stop()
}
