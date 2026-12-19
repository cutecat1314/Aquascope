# Shared hvigor retry policy, dot-sourced by tool/build_ohos_native.ps1.
#
# hvigor deletes a temporary signConfigCheckJson.json during the signing step.
# A concurrent IDE, another agent session or a leftover hvigor process can hold
# that file open, which aborts the build with
# "Failed to delete the file: ...\intermediates\default\temp\signConfigCheckJson.json".
# That is environment contention, not a code failure, so the policy clears the
# stale temp directories and retries exactly once. The first attempt log is
# always kept, and a lock that survives the retry is reported as an environment
# verdict instead of a generic build failure. Every other failure throws on the
# first attempt so a real compiler error can never hide behind a retry.
#
# The policy lives here instead of inside the build script so
# tool/test_hvigor_retry.ps1 can drive it with injected runners.

$script:HvigorLockPattern = 'Failed to delete the file'

function Test-HvigorLockFailure([string]$Log) {
  if (-not $Log) { return $false }
  return ($Log -match $script:HvigorLockPattern)
}

function Save-HvigorAttemptLog([string]$Root, [int]$Attempt, [string]$Log) {
  $path = Join-Path $Root ('build/logs/hvigor-attempt{0}.log' -f $Attempt)
  New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
  Set-Content -LiteralPath $path -Value $Log -Encoding UTF8
  return $path
}

# Runs $Run until it reports exit code 0. $Run receives the attempt number
# (1 or 2) and must return @{ ExitCode = <int>; Lines = <string[]> }. It must not
# write its own output: the policy echoes the captured lines so the build log
# stays in order no matter who supplies the runner. $Clear runs between the two
# attempts and is expected to drop only disposable hvigor temp directories.
function Invoke-HvigorWithRetry {
  param(
    [Parameter(Mandatory = $true)][scriptblock]$Run,
    [Parameter(Mandatory = $true)][string]$Root,
    [scriptblock]$Clear = $null
  )
  for ($attempt = 1; $attempt -le 2; $attempt++) {
    $result = & $Run $attempt
    if ($null -eq $result) { throw 'hvigor runner returned no result' }
    $lines = @($result.Lines)
    foreach ($line in $lines) { Write-Output $line }
    $exitCode = [int]$result.ExitCode
    if ($exitCode -eq 0) {
      if ($attempt -eq 2) {
        Write-Warning 'HVIGOR_ENVIRONMENT_RETRY: the retry after clearing a locked hvigor temp file succeeded. The first attempt failed on environment contention, not on code.'
      }
      return
    }
    $log = $lines -join [Environment]::NewLine
    if (-not (Test-HvigorLockFailure $log)) {
      throw "HAP build failed with exit code $exitCode"
    }
    $logPath = Save-HvigorAttemptLog -Root $Root -Attempt $attempt -Log $log
    if ($attempt -eq 2) {
      throw ("HVIGOR_ENVIRONMENT_BLOCKED: hvigor still could not delete a temporary file after clearing hvigor temp directories and one retry (exit code {0}). " -f $exitCode) +
        ("Attempt logs: {0}. " -f $logPath) +
        'Verdict: environment contention (an IDE or another hvigor/agent process holding ohos/entry/build), not a code failure. ' +
        'If those logs also contain compiler diagnostics, treat them as the real failure and fix the code; otherwise close the other builder and rerun the gate.'
    }
    Write-Warning ("HVIGOR_ENVIRONMENT_RETRY: first attempt failed on a locked temporary file; first attempt log kept at {0}. Clearing hvigor temp directories and retrying once." -f $logPath)
    if ($Clear) { & $Clear }
  }
}
