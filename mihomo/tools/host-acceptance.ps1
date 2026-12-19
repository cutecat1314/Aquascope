<#
Host-side acceptance runner for the current "no device" phase.

Runs every check that does not need a HarmonyOS device, in one place:
  1. entry tree / config / HAP symbol contract  (tool/check_mihomo_entry.py)
  2. ArkTS typecheck / SDK substitute checks    (mihomo/tools/typecheck_arkts.ps1)
  3. engine + NAPI host delivery self test     (mihomo/tools/p0_check.ps1)
  4. MCP <-> real kernel v1.19.35              (mcp/tools/verify-kernel.mjs)
  5. MCP Streamable HTTP transport smoke       (mcp/tools/verify-http.mjs)
  6. kernel startup baseline (host, 3 runs)    (mihomo/tools/profile-startup.ps1)
  7. kernel -> http outbound -> MITM topology  (mihomo/tools/verify-kernel-mitm-host.ps1,
     only with -IncludeKernelMitm and both host binaries present)
  8. module [Rule] injection into the real kernel (mihomo/tools/verify-module-rules-host.ps1,
     only with -IncludeModuleRules and the vendored kernel host build present)
  9. whole-config hot-reload guards against the real kernel
     (mihomo/tools/verify-hot-reload-host.ps1, only with -IncludeHotReload and the
     vendored kernel host build present)

#  10. connections WebSocket client against the real kernel: frame contract, reconnect
#      backoff, single-flight retries, stop() and wrong-token handling
#      (mihomo/tools/verify-connections-reconnect-host.cjs, only with
#      -IncludeConnectionsReconnect and the vendored kernel host build present)

#  11. proxy-group delay tests against the real kernel: bare group map, 504 when no
#      member answers, URLTest re-selection, and the client budget for a slow member
#      (mihomo/tools/verify-group-delay-host.cjs, only with -IncludeGroupDelay and the
#      vendored kernel host build present)

#  12. MITM proxy upstream chain: a local double hop (relay -> origin) proves the
#      egress goes through the configured upstream, that failures answer 502 without
#      a direct fallback, and that a chain routed back to the proxy stops
#      (mihomo/tools/verify-mitm-upstream-host.ps1, only with -IncludeKernelMitm; offline)

The device driver (mihomo/tools/device/90-mcp-device.ps1) is not in this list:
without a device it reports `blocked`, and its host mode needs a manually
started controller, so it stays an explicit device/manual step.

Writes one evidence directory per run with per-step logs and summary.json:
  build/device-evidence/host-acceptance-<timestamp>/

Exit code: 0 only when every step passes. This is host evidence, not device
acceptance; device-only items stay in mihomo/docs/TASK-BOOK-STATUS.md.
#>
[CmdletBinding()]
param(
    [int]$StartupRuns = 3,
    [string]$EvidenceRoot = '',
    [switch]$IncludeKernelMitm,
    [switch]$IncludeKernelChurn,
    [switch]$IncludeModuleRules,
    [switch]$IncludeHotReload,
    [switch]$IncludeConnectionsReconnect,
    [switch]$IncludeGroupDelay
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location $root

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
if ([string]::IsNullOrWhiteSpace($EvidenceRoot)) {
    $EvidenceRoot = Join-Path $root "build\device-evidence\host-acceptance-$stamp"
}
New-Item -ItemType Directory -Path $EvidenceRoot -Force | Out-Null

$nodeExe = 'C:\Program Files\nodejs\node.exe'
if (-not (Test-Path $nodeExe)) { $nodeExe = 'node' }
$pythonExe = 'python'

$steps = @(
    @{ Name = 'entry-contract'; Kind = 'python'; Script = 'tool/check_mihomo_entry.py'; Args = @(); Marker = 'MIHOMO_ENTRY_OK' }
    @{ Name = 'arkts-typecheck'; Kind = 'ps1'; Script = 'mihomo/tools/typecheck_arkts.ps1'; Args = @(); Marker = 'TYPECHECK_OK' }
    @{ Name = 'engine-napi'; Kind = 'ps1'; Script = 'mihomo/tools/p0_check.ps1'; Args = @(); Marker = 'P0_CHECK_OK' }
    @{ Name = 'mcp-kernel'; Kind = 'node'; Script = 'mcp/tools/verify-kernel.mjs'; Args = @(); Marker = 'RESULT PASS:' }
    @{ Name = 'mcp-http'; Kind = 'node'; Script = 'mcp/tools/verify-http.mjs'; Args = @(); Marker = 'RESULT PASS:' }
    @{ Name = 'startup-profile'; Kind = 'ps1'; Script = 'mihomo/tools/profile-startup.ps1'; Args = @('-Runs', "$StartupRuns"); Marker = 'STARTUP_PROFILE_OK' }
)

# The topology check needs the vendored-kernel host build and the MITM harness; without
# them it would fail for a missing binary rather than a broken chain, so it is opt-in.
$kernelExe = Join-Path $root 'build\tmp\mcp-kernel\mihomo.exe'
$mitmExe = Join-Path $root 'build\tmp\mitm-host.exe'
if ($IncludeKernelMitm -and (Test-Path $kernelExe) -and (Test-Path $mitmExe)) {
    $steps += @{ Name = 'kernel-mitm'; Kind = 'ps1'; Script = 'mihomo/tools/verify-kernel-mitm-host.ps1'; Args = @(); Marker = 'KERNEL_MITM_HOST_OK' }
} elseif ($IncludeKernelMitm) {
    Write-Host '== kernel-mitm skipped: host binaries missing (build\tmp\mcp-kernel\mihomo.exe, build\tmp\mitm-host.exe) =='
}

# The upstream chain of the decrypted origin leg is proven with a local double
# hop (relay -> origin): it needs the Go toolchain only and runs offline, so it
# follows the MITM topology switch.
if ($IncludeKernelMitm) {
    $steps += @{ Name = 'mitm-upstream'; Kind = 'ps1'; Script = 'mihomo/tools/verify-mitm-upstream-host.ps1'; Args = @(); Marker = 'MITM_UPSTREAM_OK' }
}

# Restart churn only needs the kernel host build; opt-in for the same reason.
if ($IncludeKernelChurn -and (Test-Path $kernelExe)) {
    $steps += @{ Name = 'kernel-churn'; Kind = 'ps1'; Script = 'mihomo/tools/verify-kernel-churn.ps1'; Args = @(); Marker = 'KERNEL_CHURN_OK' }
} elseif ($IncludeKernelChurn) {
    Write-Host '== kernel-churn skipped: host kernel missing (build\tmp\mcp-kernel\mihomo.exe) =='
}

# Module rule injection drives the ArkTS merge into the real kernel; opt-in for the
# same reason (it needs the vendored kernel host build).
if ($IncludeModuleRules -and (Test-Path $kernelExe)) {
    $steps += @{ Name = 'module-rules'; Kind = 'ps1'; Script = 'mihomo/tools/verify-module-rules-host.ps1'; Args = @(); Marker = 'MODULE_RULES_HOST_OK' }
} elseif ($IncludeModuleRules) {
    Write-Host '== module-rules skipped: host kernel missing (build\tmp\mcp-kernel\mihomo.exe) =='
}

# The hot-reload guards (unrendered placeholders, missing tun section, live tun fd) are
# proven against the real kernel the same way; opt-in for the same reason.
if ($IncludeHotReload -and (Test-Path $kernelExe)) {
    $steps += @{ Name = 'hot-reload'; Kind = 'ps1'; Script = 'mihomo/tools/verify-hot-reload-host.ps1'; Args = @(); Marker = 'HOT_RELOAD_HOST_OK' }
} elseif ($IncludeHotReload) {
    Write-Host '== hot-reload skipped: host kernel missing (build\tmp\mcp-kernel\mihomo.exe) =='
}

# The connections WebSocket client is driven against the real kernel by killing and
# restarting it; opt-in for the same reason (it needs the vendored kernel host build).
if ($IncludeConnectionsReconnect -and (Test-Path $kernelExe)) {
    $steps += @{ Name = 'connections-reconnect'; Kind = 'node'; Script = 'mihomo/tools/verify-connections-reconnect-host.cjs'; Args = @(); Marker = 'CONNECTIONS_RECONNECT_HOST_OK' }
} elseif ($IncludeConnectionsReconnect) {
    Write-Host '== connections-reconnect skipped: host kernel missing (build\tmp\mcp-kernel\mihomo.exe) =='
}

# The delay tests (single member and whole group) are proven against the real kernel
# with local origin/proxy fixtures; opt-in for the same reason.
if ($IncludeGroupDelay -and (Test-Path $kernelExe)) {
    $steps += @{ Name = 'group-delay'; Kind = 'node'; Script = 'mihomo/tools/verify-group-delay-host.cjs'; Args = @(); Marker = 'GROUP_DELAY_HOST_OK' }
} elseif ($IncludeGroupDelay) {
    Write-Host '== group-delay skipped: host kernel missing (build\tmp\mcp-kernel\mihomo.exe) =='
}

$results = New-Object System.Collections.Generic.List[object]
foreach ($step in $steps) {
    $log = Join-Path $EvidenceRoot ("{0}.log" -f $step.Name)
    Write-Host ("== {0} ==" -f $step.Name)
    $started = Get-Date
    try {
        # Native tools legitimately write progress to stderr; under EAP=Stop that
        # becomes a terminating NativeCommandError, so relax it around the call.
        $previousEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
        switch ($step.Kind) {
            'python' {
                & $pythonExe $step.Script @($step.Args) *> $log
            }
            'ps1' {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $step.Script @($step.Args) *> $log
            }
            'node' {
                & $nodeExe $step.Script @($step.Args) *> $log
            }
        }
        $code = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $previousEap
        }
    } catch {
        $_ | Out-String | Add-Content -Path $log -Encoding UTF8
        $code = 1
    }
    $markerSeen = $false
    if (Test-Path $log) {
        $markerSeen = [bool](Select-String -Path $log -SimpleMatch $step.Marker -Quiet)
    }
    $ok = ($code -eq 0) -and $markerSeen
    $seconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)
    $results.Add([pscustomobject]@{
            step = $step.Name
            exitCode = $code
            marker = $step.Marker
            markerSeen = $markerSeen
            passed = $ok
            seconds = $seconds
            log = $log
        })
    Write-Host ("   {0} (exit={1}, marker={2}, {3}s)" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $code, $markerSeen, $seconds)
}

$failed = @($results | Where-Object { -not $_.passed })
$passedCount = @($results | Where-Object { $_.passed }).Count
$summary = [pscustomobject]@{
    generatedAt = (Get-Date).ToString('o')
    total = $results.Count
    passed = $passedCount
    failed = $failed.Count
    startupRuns = $StartupRuns
    steps = $results
}
$summary | ConvertTo-Json -Depth 4 | Set-Content -Path (Join-Path $EvidenceRoot 'summary.json') -Encoding UTF8

Write-Host ''
Write-Host ("HOST_ACCEPTANCE {0}/{1} passed; evidence: {2}" -f $passedCount, $results.Count, $EvidenceRoot)
foreach ($bad in $failed) {
    Write-Host ("  FAILED: {0} (see {1})" -f $bad.step, $bad.log)
}
if ($failed.Count -gt 0) { exit 1 }
exit 0
