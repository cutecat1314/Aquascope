# Machine check that app/ets/data/ApiContracts.ets does not drift from the kernel source.
#
# Assertions, all read-only and all runnable without a device:
#   1. every ENDPOINTS entry cites a kernel file that exists;
#   2. that file registers a handler whose sub-path matches the entry's trailing segments
#      (handlers inside a mounted router are registered relative to the mount, so
#      `GET /configs` is `r.Get("/")` in configs.go, and `GET /storage/{key}` is
#      `r.Get("/{key}")` in storage.go);
#   3. for entries registered at "/" the mount point itself is declared in server.go;
#   4. no ENDPOINTS entry is a path docs/INTERFACE-DELTA-P0.md marks forbidden
#      (/restart, /upgrade*, /debug/gc).
#   5. the embed-mode reasoning in docs/INTERFACE-DELTA-P0.md section 1.1 still holds:
#      the only file that turns embed mode on is gated behind `android && cmfa`, and our
#      build does not set those tags. If this ever changes, the forbidden paths really do
#      disappear from the router and the delta document would be wrong.
#
# The .ets list is parsed with a regex on purpose: it is a fixed literal table, and the
# count assertion below fails loudly if the format ever changes, instead of silently
# checking nothing.
param(
    [string]$SourceRoot = (Join-Path $PSScriptRoot '..\.tools\src\mihomo'),
    [string]$ContractsPath = (Join-Path $PSScriptRoot '..\app\ets\data\ApiContracts.ets')
)

$ErrorActionPreference = 'Stop'

$failures = @()
$checks = 0
function Check {
    param([bool]$Condition, [string]$What, [string]$Detail = '')
    $script:checks++
    if ($Condition) { Write-Output ("ok   {0}" -f $What) }
    else { $script:failures += $What; Write-Output ("FAIL {0} {1}" -f $What, $Detail) }
}

if (-not (Test-Path -LiteralPath $ContractsPath)) { throw "CONTRACTS_FAILED: missing $ContractsPath" }
if (-not (Test-Path -LiteralPath $SourceRoot)) { throw "CONTRACTS_FAILED: missing kernel source at $SourceRoot" }

$text = [System.IO.File]::ReadAllText($ContractsPath)
$routeDir = Join-Path $SourceRoot 'hub\route'
$serverSource = [System.IO.File]::ReadAllText((Join-Path $routeDir 'server.go'))

$pattern = "\{\s*path:\s*'(?<path>[^']+)',\s*method:\s*ApiMethod\.(?<method>[A-Z]+),\s*phase:\s*ApiPhase\.(?<phase>[A-Z0-9_]+),.*?source:\s*'(?<source>[^']+)'\s*\}"
$entries = [regex]::Matches($text, $pattern)
Check -Condition ($entries.Count -ge 25) -What 'ENDPOINTS parses to at least 25 entries' -Detail ("got " + $entries.Count)

# Collect every registered handler per file once: verb + quoted sub-path.
$registrations = @{}
function Get-Registrations([string]$File) {
    if ($script:registrations.ContainsKey($File)) { return $script:registrations[$File] }
    $path = Join-Path $routeDir $File
    $list = @()
    if (Test-Path -LiteralPath $path) {
        $content = [System.IO.File]::ReadAllText($path)
        foreach ($m in [regex]::Matches($content, 'r\.(Get|Post|Put|Patch|Delete)\("([^"]*)"')) {
            $list += @{ Verb = $m.Groups[1].Value; Path = $m.Groups[2].Value }
        }
    }
    $script:registrations[$File] = $list
    return $list
}

<#
.SYNOPSIS
    True when a handler sub-path covers the endpoint's trailing segments.
.DESCRIPTION
    `{param}` segments match any single endpoint segment; the comparison is on the tail
    because a mounted router only sees the part after its mount point.
#>
function Test-SubPathMatches {
    param([string]$SubPath, [string[]]$EndpointSegments)

    if ($SubPath -eq '/') { return $true }
    $subSegments = @($SubPath -split '/' | Where-Object { $_.Length -gt 0 })
    if ($subSegments.Count -eq 0) { return $true }
    if ($subSegments.Count -gt $EndpointSegments.Count) { return $false }
    $offset = $EndpointSegments.Count - $subSegments.Count
    for ($i = 0; $i -lt $subSegments.Count; $i++) {
        $expected = $subSegments[$i]
        $actual = $EndpointSegments[$offset + $i]
        if ($expected.StartsWith('{') -and $expected.EndsWith('}')) { continue }
        if ($expected -ne $actual) { return $false }
    }
    return $true
}

$forbidden = @('/restart', '/upgrade', '/upgrade/ui', '/upgrade/geo', '/debug/gc')
$forbiddenHits = 0

foreach ($match in $entries) {
    $path = $match.Groups['path'].Value
    $method = $match.Groups['method'].Value
    $source = $match.Groups['source'].Value

    foreach ($banned in $forbidden) {
        if ($path -eq $banned) { $forbiddenHits++ }
    }

    # `source` is "hub/route/server.go:127": path relative to the kernel root plus lines.
    $relative = ($source -split ':')[0]
    $file = Split-Path -Leaf $relative
    $filePath = Join-Path $SourceRoot ($relative -replace '/', '\')
    Check -Condition (Test-Path -LiteralPath $filePath) -What ("source exists for {0}" -f $path) -Detail $file
    if (-not (Test-Path -LiteralPath $filePath)) { continue }

    $verb = switch ($method) {
        'GET' { 'Get' }
        'PUT' { 'Put' }
        'POST' { 'Post' }
        'PATCH' { 'Patch' }
        'DELETE' { 'Delete' }
        'WEBSOCKET' { 'Get' }
        default { '' }
    }

    $cleanPath = ($path -split '\?')[0]
    $segments = @($cleanPath -split '/' | Where-Object { $_.Length -gt 0 })
    $registered = Get-Registrations -File $file
    $hit = $false
    foreach ($registration in $registered) {
        if ($registration.Verb -ne $verb) { continue }
        if (Test-SubPathMatches -SubPath $registration.Path -EndpointSegments $segments) { $hit = $true; break }
    }
    Check -Condition $hit -What ("{0} registers {1} {2}" -f $file, $method, $path) -Detail ("registered: " + (($registered | ForEach-Object { $_.Verb + ' ' + $_.Path }) -join ', '))

    # An endpoint whose handler is registered as "/" (or a sub-path) lives inside a mount, and
    # that mount must be declared in server.go. Mounts can be one or two segments deep
    # (/configs vs /providers/proxies), so try the longer prefix first.
    if ($hit -and $segments.Count -ge 1) {
        $mountDeclared = $false
        $triedMounts = @()
        for ($depth = [Math]::Min(2, $segments.Count); $depth -ge 1; $depth--) {
            $mount = '/' + (($segments[0..($depth - 1)]) -join '/')
            $triedMounts += $mount
            if ($serverSource.Contains("r.Mount(`"$mount`"")) { $mountDeclared = $true; break }
        }
        if (-not $mountDeclared) {
            # /version and friends are registered directly on the root router.
            $mountDeclared = ($registered | Where-Object { $_.Path -eq $cleanPath }).Count -gt 0
        }
        Check -Condition $mountDeclared -What ("mount declared for {0}" -f $path) -Detail ("tried " + ($triedMounts -join ', '))
    }
}

Check -Condition ($forbiddenHits -eq 0) -What 'no forbidden endpoint appears in ENDPOINTS' -Detail ("hits " + $forbiddenHits)

# --- 5. embed mode is not compiled into our artefact --------------------------------
# The delta document tells the reader that /restart and friends ARE mounted because
# `SetEmbedMode(true)` lives behind `//go:build android && cmfa`. That claim is only true
# while our build uses GOOS=openharmony with the with_gvisor tag, so check both sides.
$setEmbedFiles = @()
foreach ($file in Get-ChildItem -Path (Join-Path $SourceRoot 'hub\route') -Filter *.go) {
    $content = [System.IO.File]::ReadAllText($file.FullName)
    if ($content -match 'SetEmbedMode\(true\)') { $setEmbedFiles += $file.Name }
}
Check -Condition ($setEmbedFiles.Count -eq 1 -and $setEmbedFiles[0] -eq 'patch_android.go') -What 'only patch_android.go turns embed mode on' -Detail ($setEmbedFiles -join ', ')

$patchAndroid = [System.IO.File]::ReadAllText((Join-Path $routeDir 'patch_android.go'))
Check -Condition ($patchAndroid -match '(?m)^//go:build android && cmfa$') -What 'that file is gated behind android && cmfa'

$serverDefault = [System.IO.File]::ReadAllText((Join-Path $routeDir 'server.go'))
Check -Condition ($serverDefault -match '(?m)^\tembedMode = false$') -What 'server.go defaults embedMode to false'

$buildScript = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\core\build_so.ps1'))
$tagsLine = [regex]::Match($buildScript, "\`$tags = '([^']*)'").Groups[1].Value
Check -Condition ($tagsLine -ne '' -and $tagsLine -notmatch '\bandroid\b' -and $tagsLine -notmatch '\bcmfa\b') -What 'the build tags never enable the embed-mode file' -Detail ("tags='" + $tagsLine + "'")
Check -Condition ($buildScript -match "GOOS = 'openharmony'") -What 'the build uses the OpenHarmony target without android embed mode'

Write-Output ''
if ($failures.Count -gt 0) {
    Write-Output ("CONTRACTS_FAILED checks={0} failed={1}" -f $checks, $failures.Count)
    foreach ($failure in $failures) { Write-Output ("  - " + $failure) }
    exit 1
}
Write-Output ("CONTRACTS_OK checks={0} entries={1}" -f $checks, $entries.Count)
exit 0
