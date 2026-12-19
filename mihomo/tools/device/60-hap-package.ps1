# P0 item 6: HAP packaging.
#
# This item is the only one that needs *nothing* from a device, and the only one whose
# blocker is a repository integration decision: the mihomo sources currently live in
# `mihomo/` and have not been merged into `ohos/entry`. The script therefore starts by
# proving that the integration inputs exist, and refuses to run the build until they do -
# it never fakes a package.
#
# Checks (all read-only):
#   1. ohos/entry/src/main/module.json5 declares a vpn extension ability named
#      MihomoVpnAbility;
#   2. ohos/entry/libs/arm64-v8a/libmihomo.so and libmihomo_napi.so exist;
#   3. ohos/entry/src/main/resources/rawfile/config.min.yaml exists;
#   4. the smoke page is registered in main_pages.json.
# With -Run, the script then executes ohos/build-native.ps1 -Configuration Debug and, on
# exit 0, looks for a freshly produced .hap and records its size and sha256.
param(
    [string]$EvidenceDir = '',
    [switch]$Run,
    [ValidateSet('Debug', 'Release')][string]$Configuration = 'Debug'
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$repo = (Resolve-Path (Join-Path $root '..')).Path
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root $root -Label 'hap-package' }
New-Item -ItemType Directory -Force -Path $EvidenceDir | Out-Null
$EvidenceDir = (Resolve-Path -LiteralPath $EvidenceDir).Path

$entry = Join-Path $repo 'ohos\entry'
$moduleJson = Join-Path $entry 'src\main\module.json5'
$libDir = Join-Path $entry 'libs\arm64-v8a'
$rawConfig = Join-Path $entry 'src\main\resources\rawfile\config.min.yaml'
$pagesJson = Join-Path $entry 'src\main\resources\base\profile\main_pages.json'
$buildScript = Join-Path $repo 'ohos\build-native.ps1'

$missing = @()
$notes = @()

if (Test-Path -LiteralPath $moduleJson) {
    $text = [System.IO.File]::ReadAllText($moduleJson)
    if ($text -notmatch 'MihomoVpnAbility') { $missing += 'module.json5 does not declare MihomoVpnAbility' }
    $notes += 'module.json5 present'
} else {
    $missing += "missing $moduleJson"
}

foreach ($lib in @('libmihomo.so', 'libmihomo_napi.so')) {
    $path = Join-Path $libDir $lib
    if (Test-Path -LiteralPath $path) {
        $notes += ("{0} = {1} bytes" -f $lib, (Get-Item -LiteralPath $path).Length)
    } else {
        $missing += "missing ohos/entry/libs/arm64-v8a/$lib (copy from mihomo/build/arm64/)"
    }
}

if (-not (Test-Path -LiteralPath $rawConfig)) {
    $missing += 'missing ohos/entry/src/main/resources/rawfile/config.min.yaml'
} else {
    $notes += 'rawfile config.min.yaml present'
}

if (Test-Path -LiteralPath $pagesJson) {
    $pages = [System.IO.File]::ReadAllText($pagesJson)
    if ($pages -notmatch 'Mihomo') { $missing += 'main_pages.json does not route the mihomo page' }
} else {
    $missing += "missing $pagesJson"
}

if (-not (Test-Path -LiteralPath $buildScript)) { $missing += "missing $buildScript" }

$log = @(
    ("hap-package: configuration=$Configuration run=$($Run.IsPresent)"),
    ("repo: $repo")
) + $notes + ($missing | ForEach-Object { "blocker: $_" })

$logPath = Write-EvidenceText -Dir $EvidenceDir -Name 'hap-package.log' -Lines $log
$evidence = @($logPath)

if ($missing.Count -gt 0) {
    $summary = [ordered]@{
        item      = 'hap-package'
        integrated = $false
        blockers  = $missing
        notes     = $notes
    }
    $evidence += (Write-EvidenceJson -Dir $EvidenceDir -Name 'hap-package.json' -Value $summary)
    $result = New-ItemResult -Item 'hap-package' -Status 'blocked' `
        -Reason ('integration inputs missing: ' + ($missing -join '; ')) -Evidence $evidence
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 2
}

if (-not $Run) {
    $summary = [ordered]@{ item = 'hap-package'; integrated = $true; blockers = @(); notes = $notes; built = $false }
    $evidence += (Write-EvidenceJson -Dir $EvidenceDir -Name 'hap-package.json' -Value $summary)
    $result = New-ItemResult -Item 'hap-package' -Status 'blocked' `
        -Reason 'integration inputs are in place but -Run was not passed; nothing was built' -Evidence $evidence
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    exit 2
}

$buildLog = Join-Path $EvidenceDir "build-$Configuration.log"
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = 'powershell.exe'
$psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$buildScript`" -Configuration $Configuration"
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.UseShellExecute = $false
$process = [System.Diagnostics.Process]::Start($psi)
$stdoutTask = $process.StandardOutput.ReadToEndAsync()
$stderrTask = $process.StandardError.ReadToEndAsync()
$process.WaitForExit()
$stdout = $stdoutTask.Result
$stderr = $stderrTask.Result
$exitCode = $process.ExitCode
$buildExitCode = $exitCode
$packageCheckExit = $null
[System.IO.File]::WriteAllLines($buildLog, (($stdout + "`n" + $stderr) -split "`r?`n"), (New-Object System.Text.UTF8Encoding($false)))
$evidence += $buildLog

$hap = $null
if ($exitCode -eq 0) {
    # Use the build's delivery directory, never an unrelated ohosTest/stale HAP.
    $delivery = Join-Path $repo "build/native-delivery/$Configuration"
    $hap = Get-ChildItem -LiteralPath $delivery -Filter *.hap |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($hap) {
        $checkLog = Join-Path $EvidenceDir 'hap-contents.log'
        & python (Join-Path $repo 'tool/check_mihomo_entry.py') --hap $hap.FullName *> $checkLog
        $exitCode = $LASTEXITCODE
        $packageCheckExit = $exitCode
        $evidence += $checkLog
    }
}

$summary = [ordered]@{
    item        = 'hap-package'
    integrated  = $true
    built       = ($buildExitCode -eq 0)
    buildExit   = $buildExitCode
    packageCheckExit = $packageCheckExit
    hap         = if ($hap) { $hap.FullName } else { '' }
    hapBytes    = if ($hap) { $hap.Length } else { 0 }
    hapSha256   = if ($hap) { (Get-FileHash -LiteralPath $hap.FullName -Algorithm SHA256).Hash } else { '' }
    notes       = $notes
}
$summaryPath = Write-EvidenceJson -Dir $EvidenceDir -Name 'hap-package.json' -Value $summary
$evidence += $summaryPath

if ($exitCode -eq 0 -and $hap) {
    $result = New-ItemResult -Item 'hap-package' -Status 'pass' -Evidence $evidence
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
    Write-Output ("HAP {0} bytes={1} sha256={2}" -f $hap.FullName, $hap.Length, $summary['hapSha256'])
    exit 0
}

$reason = if ($buildExitCode -ne 0) { "build-native.ps1 exited $buildExitCode (see build log)" }
    elseif ($null -ne $packageCheckExit -and $packageCheckExit -ne 0) { 'HAP integration check failed (see hap-contents.log)' }
    else { 'build succeeded but no .hap was produced' }
$result = New-ItemResult -Item 'hap-package' -Status 'fail' -Reason $reason -Evidence $evidence
Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
exit 1
