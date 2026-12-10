param(
  [string]$SdkRoot = $env:DEVECO_SDK_HOME,
  [switch]$HostOnly,
  [switch]$Perf,
  [switch]$PerfCheck
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot

function Invoke-Checked([string]$Program, [string[]]$Arguments) {
  # Python and node write progress and warnings to stderr. Windows PowerShell
  # turns any native stderr line into a terminating error while
  # ErrorActionPreference is Stop, so the exit code is the only verdict here.
  $previous = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    & $Program @Arguments
  } finally {
    $ErrorActionPreference = $previous
  }
  if ($LASTEXITCODE -ne 0) { throw "Native check failed: $Program $($Arguments -join ' ')" }
}

Invoke-Checked python @('tool/contract_extract.py', '--check')
Invoke-Checked python @('tool/storage_inventory.py', '--check')
Invoke-Checked python @('tool/check_native_only.py')
# Vendored dependencies must keep their provenance, pins and license material,
# and the build files must not grow an unpinned network fetch.
Invoke-Checked python @('tool/deps_inventory.py', '--check')
& "$PSScriptRoot/build_ohos_native.ps1" -Mode Host
if ($LASTEXITCODE -ne 0) { throw 'Native host build/tests failed' }
# Every top-level ArkTS test is part of the gate. Discovering them instead of
# listing them keeps new suites from silently dropping out of CI. Obsolete
# Flutter-era suites live in test/legacy and are intentionally not run.
$nodeTests = @(Get-ChildItem -LiteralPath (Join-Path $repoRoot 'test') -Filter 'ohos_*_test.cjs' |
  Sort-Object Name | ForEach-Object { "test/$($_.Name)" })
if ($nodeTests.Count -eq 0) { throw 'No ArkTS test files were found' }
Invoke-Checked node (@('--test') + $nodeTests)
# Host binaries require the same compiler runtime as the CMake build process.
$compilerBin = 'C:/msys64/ucrt64/bin'
if (Test-Path -LiteralPath $compilerBin) { $env:PATH = "$compilerBin;$env:PATH" }
Invoke-Checked python @('tool/shadow_compare.py')
& "$PSScriptRoot/check_ohos_entry.ps1" -Module ohos/entry
if ($LASTEXITCODE -ne 0) { throw 'Native entry check failed' }
if (-not $HostOnly) {
  $previousHap = $env:AQUASCOPE_TEST_HAP
  try {
    foreach ($configuration in @('Debug', 'Release')) {
      & "$PSScriptRoot/build_ohos_native.ps1" -Mode FullHap -SdkRoot $SdkRoot -Configuration $configuration
      if ($LASTEXITCODE -ne 0) { throw "$configuration HAP failed" }
      $folder = Join-Path $repoRoot "build/native-delivery/$configuration"
      $hap = Get-ChildItem -LiteralPath $folder -Filter '*.hap' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
      if (-not $hap) { throw 'Native delivery artifact missing' }
      $env:AQUASCOPE_TEST_HAP = $hap.FullName
      Invoke-Checked python @('test/ohos_native_build_test.py')
    }
  } finally { $env:AQUASCOPE_TEST_HAP = $previousHap }
}
Write-Output 'Native build and regression checks completed. Evaluating functional completeness.'
Invoke-Checked python @('tool/audit_coverage.py')

# Performance stays an independent, non-blocking stage unless -PerfCheck is
# explicit. The first baseline is recorded, never silently retuned.
if ($Perf -or $PerfCheck) {
  $perf = @('tool/bench_native.py', '--suite', 'p2', '--iterations', '3',
            '--out', 'build/perf/ci/host-p2.json')
  if ($PerfCheck) { $perf += '--check' }
  $previous = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & python @perf } finally { $ErrorActionPreference = $previous }
  $perfCode = $LASTEXITCODE
  if ($PerfCheck -and $perfCode -ne 0) {
    throw 'Performance baseline check failed'
  }
  if (-not $PerfCheck -and $perfCode -ne 0) {
    Write-Warning 'Performance benchmark failed (non-blocking; rerun with -PerfCheck to gate)'
  }
}
