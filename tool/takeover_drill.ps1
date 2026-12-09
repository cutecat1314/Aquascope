param(
  [string]$Mode = "Isolated",
  [string]$Out = ".codeartsdoer/specs/ohos_native_backend/reports/P6-takeover.json"
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$work = Join-Path $repoRoot "build/p6-takeover"
$exe = Join-Path $repoRoot "build/native-host/aquascope_test_takeover.exe"
$outPath = Join-Path $repoRoot $Out

function Get-TreeHash([string[]]$paths) {
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $builder = New-Object System.Text.StringBuilder
  foreach ($path in $paths) {
    if (-not (Test-Path $path)) { continue }
    Get-ChildItem -LiteralPath $path -Recurse -File |
      Sort-Object FullName |
      ForEach-Object {
        [void]$builder.Append($_.FullName)
        [void]$builder.Append('|')
        [void]$builder.Append($_.Length)
        [void]$builder.Append('|')
        [void]$builder.Append($_.LastWriteTimeUtc.Ticks)
        [void]$builder.Append("`n")
      }
  }
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($builder.ToString())
  return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLower()
}

if (Test-Path -LiteralPath $work) {
  $resolvedWork = (Resolve-Path -LiteralPath $work).Path
  $expectedWork = [System.IO.Path]::GetFullPath((Join-Path $repoRoot 'build/p6-takeover'))
  if ($resolvedWork -ne $expectedWork) { throw 'Takeover cleanup target escaped the workspace.' }
  Remove-Item -LiteralPath $resolvedWork -Recurse -Force
}
New-Item -ItemType Directory -Path $work | Out-Null

$productionPaths = @(
  (Join-Path $repoRoot "contracts"),
  (Join-Path $repoRoot ".codeartsdoer/specs/ohos_native_backend")
)
$before = Get-TreeHash $productionPaths

if (-not (Test-Path $exe)) {
  Write-Output "Missing takeover test binary: $exe"
  exit 1
}

$runs = @()
for ($index = 1; $index -le 2; $index++) {
  $output = & $exe 2>&1 | Out-String
  $code = $LASTEXITCODE
  $runs += [pscustomobject]@{ run = $index; exit = $code; output = $output.Trim() }
  if ($code -ne 0) {
    break
  }
}

$after = Get-TreeHash $productionPaths
$unchanged = ($before -eq $after)
$stable = ($runs.Count -eq 2) -and ($runs[0].output -eq $runs[1].output) -and ($runs[0].exit -eq 0) -and ($runs[1].exit -eq 0)
$result = [pscustomobject]@{
  generated = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
  mode = $Mode
  isolation_dir = $work
  production_hash_before = $before
  production_hash_after = $after
  production_unchanged = $unchanged
  runs = $runs
  repeatable = $stable
  steps = @(
    "stop_accepting",
    "drain",
    "close_writers",
    "acquire_lease",
    "load_data",
    "start_core",
    "confirm"
  )
  faults = @(
    "old_writer_late",
    "port_in_use",
    "new_core_start_failed",
    "config_conflict",
    "rollback_failed",
    "legacy_readback",
    "dual_access"
  )
  conclusion = if ($unchanged -and $stable) { "passed_host_isolated" } else { "failed" }
  device = "unverified/P7"
}

$outDir = Split-Path -Parent $outPath
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
$jsonText = $result | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText($outPath, $jsonText, (New-Object System.Text.UTF8Encoding($false)))
Write-Output ("Takeover drill: " + $result.conclusion)
Write-Output ("production_unchanged=" + $unchanged + " repeatable=" + $stable)
if ($result.conclusion -ne "passed_host_isolated") { exit 1 }
exit 0
