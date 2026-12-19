# One command for every check this machine can prove: build the artefacts, verify them,
# run the host REST check, typecheck the ArkTS layer, and validate the P0 device scripts
# plus the P1-P5 API contracts against the kernel source.
#
# Device acceptance itself is NOT run here: with no device attached every item would be
# `blocked`, and blocked is not a pass. Use tools/device/run-all.ps1 for that; this script
# only proves the device scripts are well formed and honest.
param(
    [string]$ProjectRoot = '',
    [string]$LogPath = '',
    [switch]$SkipHostRest,
    [switch]$SkipTypecheck,
    [switch]$SkipContracts
)

$ErrorActionPreference = 'Stop'
# Resolve the project root after the param block: a default expression in param() is not
# guaranteed to see $PSScriptRoot when the script is launched with -File.
if (-not $ProjectRoot) { $ProjectRoot = Split-Path -Parent $PSScriptRoot }
$env:DEVECO_SDK_HOME = if ($env:DEVECO_SDK_HOME) { $env:DEVECO_SDK_HOME } else { 'D:\DevEco Studio\sdk' }

# Go and the C++ tests need a writable TEMP that is not the 8.3 short path in the
# user profile, so keep every temporary file inside the project.
$temp = Join-Path $ProjectRoot '.tools\tmp'
New-Item -ItemType Directory -Force $temp | Out-Null
$env:TEMP = $temp
$env:TMP = $temp

$results = New-Object System.Collections.Generic.List[object]

# Keep a transcript next to the other build logs so a green run leaves the same evidence
# trail as the individual steps do.
if (-not $LogPath) { $LogPath = Join-Path $ProjectRoot 'build\logs\p0-check.log' }
New-Item -ItemType Directory -Force (Split-Path -Parent $LogPath) | Out-Null
Start-Transcript -LiteralPath $LogPath -Force | Out-Null
function Exit-P0([int]$Code, [string]$Message) {
    Write-Host $Message
    Stop-Transcript | Out-Null
    exit $Code
}

# Run a child script in its own PowerShell process and fail on a non-zero exit code.
# $LASTEXITCODE is unusable in-process here: a script that ends after a native
# command (tsc exits 2 for TS28014) leaves its exit code behind even when the
# script itself succeeded.
function Invoke-Script([string]$Path, [string[]]$Arguments = @()) {
    $argv = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Path) + $Arguments
    & powershell @argv
    if ($LASTEXITCODE -ne 0) { throw "$([System.IO.Path]::GetFileName($Path)) exited $LASTEXITCODE" }
}
function Step([string]$Name, [scriptblock]$Body) {
    $started = Get-Date
    Write-Host ""
    Write-Host "=== $Name ==="
    try {
        & $Body
        $elapsed = [int]((Get-Date) - $started).TotalSeconds
        $results.Add([pscustomobject]@{ Step = $Name; Ok = $true; Seconds = $elapsed; Detail = '' })
    }
    catch {
        $elapsed = [int]((Get-Date) - $started).TotalSeconds
        $results.Add([pscustomobject]@{ Step = $Name; Ok = $false; Seconds = $elapsed; Detail = "$_" })
        throw
    }
}

$failed = $null
try {
    Step 'kernel debug (arm64)' { Invoke-Script (Join-Path $PSScriptRoot '..\core\build_so.ps1') @('-SdkRoot', $env:DEVECO_SDK_HOME) }
    Step 'kernel release (arm64)' { Invoke-Script (Join-Path $PSScriptRoot '..\core\build_so.ps1') @('-SdkRoot', $env:DEVECO_SDK_HOME, '-Release') }
    Step 'napi bridge' { Invoke-Script (Join-Path $PSScriptRoot 'build_napi.ps1') }
    Step 'verify debug artefact' { Invoke-Script (Join-Path $PSScriptRoot 'verify_so.ps1') @('-SoPath', (Join-Path $ProjectRoot 'build\arm64\debug\libmihomo.so')) }
    Step 'verify release artefact' { Invoke-Script (Join-Path $PSScriptRoot 'verify_so.ps1') @('-SoPath', (Join-Path $ProjectRoot 'build\arm64\release\libmihomo.so'), '-Release') }
    if (-not $SkipTypecheck) {
        Step 'arkts typecheck' { Invoke-Script (Join-Path $PSScriptRoot 'typecheck_arkts.ps1') @('-ProjectRoot', $ProjectRoot) }
    }
    if (-not $SkipHostRest) {
        Step 'host C ABI lifecycle' { Invoke-Script (Join-Path $PSScriptRoot 'bridge_host_check.ps1') }
        Step 'host rest check' { Invoke-Script (Join-Path $PSScriptRoot 'host_rest_check.ps1') }
        Step 'route presence probe' { Invoke-Script (Join-Path $PSScriptRoot 'probe_routes.ps1') }
    }
    if (-not $SkipContracts) {
        Step 'red lines' {
            # The self-test proves the shared-base guards reject the mutations they
            # exist for, before the same guards judge the real sources.
            Invoke-Script (Join-Path $PSScriptRoot 'check_redlines.ps1') @('-SelfTest')
            Invoke-Script (Join-Path $PSScriptRoot 'check_redlines.ps1') @('-ProjectRoot', $ProjectRoot)
        }
        Step 'api contracts' { Invoke-Script (Join-Path $PSScriptRoot 'check_contracts.ps1') }
        Step 'stub contract test' { Invoke-Script (Join-Path $PSScriptRoot 'stub\test_stub_contract.ps1') }
        Step 'device scripts selftest' { Invoke-Script (Join-Path $PSScriptRoot 'device\test_device_scripts.ps1') }
    }
}
catch {
    $failed = "$_"
}

Write-Host ''
Write-Host '================ P0 SUMMARY ================'
$results | ForEach-Object {
    $status = if ($_.Ok) { 'ok  ' } else { 'FAIL' }
    Write-Host ("{0} {1,-24} {2,4}s {3}" -f $status, $_.Step, $_.Seconds, $_.Detail)
}
Write-Host ''
Get-ChildItem (Join-Path $ProjectRoot 'build\arm64') -Recurse -Filter '*.so' | ForEach-Object {
    $hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLower()
    Write-Host ("ARTIFACT {0} bytes={1} sha256={2}" -f $_.FullName.Substring($ProjectRoot.Length + 1), $_.Length, $hash)
}
Write-Host 'NOT VERIFIED HERE: device VPN start/stop, real /version /configs /proxies records, 20x stability,'
Write-Host 'TUN forwarding, background recovery and HAP packaging. Run tools/device/run-all.ps1 on a device.'
Write-Host 'See mihomo/docs/P0-VERIFICATION.md and mihomo/docs/P0-DEVICE-RUNBOOK.md.'

if ($failed) {
    Exit-P0 1 "P0_CHECK_FAILED: $failed"
}
Exit-P0 0 'P0_CHECK_OK'
