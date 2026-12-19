# Proves the hvigor lock retry policy in tool/hvigor_retry.ps1 without running
# hvigor: three injected scenarios cover the only retry the gate is allowed to
# make, the kept first-attempt log, and the two ways a failure must not be
# retried. Wired into tool/ci_native.ps1 as the 'hvigor-retry' stage.
param([switch]$KeepLogs)  # keep build/hvigor-retry-selftest for manual inspection

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'hvigor_retry.ps1')

$root = Join-Path $repoRoot 'build/hvigor-retry-selftest'
if (Test-Path -LiteralPath $root) {
  Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
New-Item -ItemType Directory -Path $root -Force | Out-Null

$failures = New-Object System.Collections.Generic.List[string]
function Assert-That([bool]$Condition, [string]$Name) {
  if ($Condition) {
    Write-Output "ok   $Name"
  } else {
    $failures.Add($Name)
    Write-Output "FAIL $Name"
  }
}
function Get-WarningText($All) {
  return (@($All | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }) |
    ForEach-Object { $_.Message }) -join ' | '
}
function Get-OutputText($All) {
  return (@($All | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] }) |
    ForEach-Object { "$_" }) -join "`n"
}

# Mutable holders, not scalars: GetNewClosure snapshots variables by value, so a
# counter the injected runner must update has to be an object it can mutate.
$attempts = @{ Value = 0 }
$cleared = @{ Value = 0 }
$runLock = {
  param([int]$Attempt)
  $attempts.Value = $Attempt
  if ($Attempt -eq 1) {
    return @{ ExitCode = 1; Lines = @('Failed to delete the file: ohos/entry/build/default/intermediates/default/temp/signConfigCheckJson.json') }
  }
  return @{ ExitCode = 0; Lines = @('BUILD SUCCESSFUL') }
}.GetNewClosure()
$all = @(Invoke-HvigorWithRetry -Run $runLock -Root $root -Clear { $cleared.Value++ } 3>&1)
$firstLog = Join-Path $root 'build/logs/hvigor-attempt1.log'
Assert-That ($attempts.Value -eq 2) 'a locked first attempt is retried exactly once'
Assert-That ($cleared.Value -eq 1) 'the retry clears disposable hvigor temp directories once'
Assert-That ((Get-OutputText $all) -match 'BUILD SUCCESSFUL') 'the retry output reaches the build log'
Assert-That ((Get-WarningText $all) -match 'HVIGOR_ENVIRONMENT_RETRY') 'a successful retry is reported as environment contention'
Assert-That (Test-Path -LiteralPath $firstLog) 'the first attempt log is kept'
Assert-That ((Test-Path -LiteralPath $firstLog) -and ((Get-Content -LiteralPath $firstLog -Raw) -match 'Failed to delete the file')) 'the kept log contains the lock signature'

# Case 2: a real compiler error. No retry, no log to keep, no environment verdict.
$attempts = @{ Value = 0 }
$cleared = @{ Value = 0 }
$runCode = {
  param([int]$Attempt)
  $attempts.Value = $Attempt
  return @{ ExitCode = 1; Lines = @("ets/entry/src/main/ets/pages/Index.ets:12:5 error C2065: 'missing' was not declared") }
}.GetNewClosure()
$thrown = ''
try {
  Invoke-HvigorWithRetry -Run $runCode -Root $root -Clear { $cleared.Value++ } 3>&1 | Out-Null
} catch {
  $thrown = $_.Exception.Message
}
Assert-That ($attempts.Value -eq 1) 'a compiler error is never retried'
Assert-That ($cleared.Value -eq 0) 'a compiler error does not clear temp directories'
Assert-That ($thrown -match 'HAP build failed with exit code 1') 'a compiler error fails with the plain build verdict'
Assert-That ($thrown -notmatch 'HVIGOR_ENVIRONMENT') 'a compiler error is not reported as environment contention'

# Case 3: the lock survives the retry. That is an environment verdict, and both
# attempt logs stay on disk for the operator.
$attempts = @{ Value = 0 }
$cleared = @{ Value = 0 }
$runStuck = {
  param([int]$Attempt)
  $attempts.Value = $Attempt
  return @{ ExitCode = 1; Lines = @('Failed to delete the file: ohos/entry/build/default/intermediates/default/temp/signConfigCheckJson.json') }
}.GetNewClosure()
$thrown = ''
try {
  Invoke-HvigorWithRetry -Run $runStuck -Root $root -Clear { $cleared.Value++ } 3>&1 | Out-Null
} catch {
  $thrown = $_.Exception.Message
}
$secondLog = Join-Path $root 'build/logs/hvigor-attempt2.log'
Assert-That ($attempts.Value -eq 2) 'a persistent lock stops after one retry'
Assert-That ($cleared.Value -eq 1) 'a persistent lock clears temp directories only once'
Assert-That ($thrown -match 'HVIGOR_ENVIRONMENT_BLOCKED') 'a persistent lock is reported as an environment verdict'
Assert-That ((Test-Path -LiteralPath $firstLog) -and (Test-Path -LiteralPath $secondLog)) 'both attempt logs are kept for a persistent lock'

if (-not $KeepLogs) {
  Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failures.Count -gt 0) {
  throw ("HVIGOR_RETRY_SELFTEST failed: " + ($failures -join '; '))
}
Write-Output 'HVIGOR_RETRY_SELFTEST: ok'
