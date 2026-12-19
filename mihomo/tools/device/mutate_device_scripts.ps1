# Mutation harness for the device acceptance scripts.
# Each mutation is applied to a source file, the selftest is run, and the file is restored.
# A mutation counts as killed only when the selftest reports DEVICE_SELFTEST_FAILED / non-zero.
param(
    [string]$Root = 'C:\Users\Administrator\Desktop\Aquascope\mihomo'
)

$ErrorActionPreference = 'Continue'
$env:TEMP = Join-Path $Root 'build\tmp'
$env:TMP = $env:TEMP
$logDir = Join-Path $Root 'build\device-mutations'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
New-Item -ItemType Directory -Force -Path $env:TEMP | Out-Null

function Invoke-Selftest {
    param([string]$LogPath)
    $lines = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'tools\device\test_device_scripts.ps1') 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    [System.IO.File]::WriteAllLines($LogPath, $lines, (New-Object System.Text.UTF8Encoding($false)))
    return @{ Code = $code; Lines = $lines }
}

function Apply-Mutation {
    param([string]$File, [string]$From, [string]$To)
    $path = Join-Path $Root $File
    $text = [System.IO.File]::ReadAllText($path)
    if (-not $text.Contains($From)) { throw "mutation anchor not found in $File" }
    $mutated = $text.Replace($From, $To)
    [System.IO.File]::WriteAllText($path, $mutated, (New-Object System.Text.UTF8Encoding($false)))
    return $text
}

function Restore-File {
    param([string]$File, [string]$Original)
    $path = Join-Path $Root $File
    [System.IO.File]::WriteAllText($path, $Original, (New-Object System.Text.UTF8Encoding($false)))
    # Without a fresh timestamp the selftest may keep reading a cached view of the file.
    (Get-Item -LiteralPath $path).LastWriteTime = Get-Date
}

$mutations = @(
    @{
        Id = 'd1-drop-extension-section'
        File = 'tools\device\lib.ps1'
        From = "foreach (`$section in @('abilityInfos', 'extensionInfos', 'extensionAbilities', 'extensionAbilityInfos')) {"
        To   = "foreach (`$section in @('abilityInfos', 'extensionAbilities', 'extensionAbilityInfos')) {"
        What = 'the ability gate stops looking at the extensionInfos section'
    },
    @{
        Id = 'd2-gate-never-blocks'
        File = 'tools\device\lib.ps1'
        From = "    if (-not `$probe.Declared) {"
        To   = "    if (`$false) {"
        What = 'the ability gate always lets an item run'
    },
    @{
        Id = 'd3-drop-gate-call'
        File = 'tools\device\10-tri-interface.ps1'
        From = 'Assert-MihomoAbility -Item'
        To   = 'Write-Output -InputObject'
        What = 'one kernel-driving item stops calling the gate'
    }
)

$results = @()
foreach ($m in $mutations) {
    $original = Apply-Mutation -File $m.File -From $m.From -To $m.To
    try {
        $log = Join-Path $logDir ($m.Id + '.log')
        $run = Invoke-Selftest -LogPath $log
        $failLines = @($run.Lines | Where-Object { $_ -like 'FAIL*' })
        $killed = ($run.Code -ne 0) -and ($failLines.Count -gt 0)
        $results += [pscustomobject]@{
            Id = $m.Id
            What = $m.What
            Exit = $run.Code
            Failures = $failLines.Count
            Killed = $killed
            Log = $log
            FirstFailures = ($failLines | Select-Object -First 3) -join ' | '
        }
        Write-Output ("[{0}] exit={1} failures={2} killed={3}" -f $m.Id, $run.Code, $failLines.Count, $killed)
        foreach ($f in ($failLines | Select-Object -First 3)) { Write-Output ("    " + $f) }
    } finally {
        Restore-File -File $m.File -Original $original
    }
}

$clean = Invoke-Selftest -LogPath (Join-Path $logDir 'restored.log')
Write-Output ("[restored] exit={0} tail={1}" -f $clean.Code, ($clean.Lines | Select-Object -Last 1))

$notKilled = @($results | Where-Object { -not $_.Killed })
if ($notKilled.Count -gt 0 -or $clean.Code -ne 0) {
    Write-Output ("DEVICE_MUTATION_FAILED notKilled={0} restoredExit={1}" -f $notKilled.Count, $clean.Code)
    exit 1
}
Write-Output ("DEVICE_MUTATION_OK killed={0} restoredExit=0" -f $results.Count)
$results | ConvertTo-Json -Depth 4 | ForEach-Object {
    [System.IO.File]::WriteAllLines((Join-Path $logDir 'summary.json'), ($_ -split "`r?`n"), (New-Object System.Text.UTF8Encoding($false)))
}
exit 0
