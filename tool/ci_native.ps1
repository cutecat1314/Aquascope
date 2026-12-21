param(
  [string]$SdkRoot = $env:DEVECO_SDK_HOME,
  [switch]$HostOnly,
  [switch]$Perf,
  [switch]$PerfCheck,
  # Skip the isolated API 20 downlevel-compatibility package only for local
  # debugging; release evidence must keep this gate enabled. API 26 remains
  # the compile/target baseline and API 27+ requires forward adaptation.
  [switch]$SkipCompatBuild,
  # Local exploration only. Release evidence must use the recorded SDK.
  [switch]$AllowSdkMismatch
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot
if ($SdkRoot) { $env:DEVECO_SDK_HOME = $SdkRoot }
# Fail fast on a stale SDK root. A missing path otherwise surfaces as a metadata
# error from deps_inventory after the contracts stage, which reads as a code
# failure instead of an environment one. Accept both supported layouts.
if ($SdkRoot) {
  $sdkMetadata = @(
    (Join-Path $SdkRoot 'default/openharmony/ets/oh-uni-package.json'),
    (Join-Path $SdkRoot 'ets/oh-uni-package.json')
  ) | Where-Object { Test-Path -LiteralPath $_ }
  if (-not $sdkMetadata) {
    throw ("SDK root does not look like a DevEco HarmonyOS SDK: {0}. " -f $SdkRoot) +
      "Expected default/openharmony/ets/oh-uni-package.json or ets/oh-uni-package.json. " +
      "Pass -SdkRoot with the DevEco Studio SDK directory."
  }
}
$ciStarted = [Diagnostics.Stopwatch]::StartNew()
if (-not $env:CTEST_PARALLEL_LEVEL -and -not $env:AQUASCOPE_CTEST_JOBS) {
  $env:CTEST_PARALLEL_LEVEL = '4'
}
if ($env:AQUASCOPE_CTEST_JOBS -match '^\d+$' -and [int]$env:AQUASCOPE_CTEST_JOBS -gt 0) {
  $env:CTEST_PARALLEL_LEVEL = $env:AQUASCOPE_CTEST_JOBS
}
$stageTimings = [System.Collections.Generic.List[object]]::new()
$stageWatch = [Diagnostics.Stopwatch]::new()
$stageName = ''
function Start-CiStage([string]$Name) {
  $script:stageName = $Name
  $script:stageWatch.Restart()
}
function Stop-CiStage() {
  if ($script:stageName.Length -eq 0) { return }
  $script:stageWatch.Stop()
  $script:stageTimings.Add([pscustomobject]@{
    stage = $script:stageName
    seconds = [math]::Round($script:stageWatch.Elapsed.TotalSeconds, 2)
  })
  Write-Output ("CI_STAGE {0} {1:N2}s" -f $script:stageName, $script:stageWatch.Elapsed.TotalSeconds)
  $script:stageName = ''
}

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

Start-CiStage 'contracts'
Invoke-Checked python @('tool/contract_extract.py', '--check')
Invoke-Checked python @('tool/storage_inventory.py', '--check')
# The Surge guide, SKILL.md, README and AGENTS quote contract counts and
# capability statements. Both drift silently otherwise, so the checker's own
# failure modes are proven first and the real documents are checked after.
Invoke-Checked python @('tool/check_surge_docs.py', '--self-test')
Invoke-Checked python @('tool/check_surge_docs.py')
Invoke-Checked python @('tool/check_native_only.py')
# Vendored dependencies must keep their provenance, pins and license material,
# and the build files must not grow an unpinned network fetch.
$dependencyArgs = @('tool/deps_inventory.py', '--check')
if ($SdkRoot) {
  # Pass the resolved root explicitly: CI may call this script with -SdkRoot
  # without exporting DEVECO_SDK_HOME to the child process.
  $dependencyArgs += @('--sdk-root', $SdkRoot)
  if ($AllowSdkMismatch) { $dependencyArgs += '--allow-sdk-mismatch' }
}
Invoke-Checked python $dependencyArgs
Stop-CiStage
Start-CiStage 'hvigor-retry'
# The hvigor lock retry is the only place the gate may retry a failing build.
# Prove the policy with injected runners: one retry on the lock signature, the
# kept first attempt log, and no retry for a real compiler error. This stage is
# fast and needs no SDK, so it runs before anything that can hold a file open.
& (Join-Path $PSScriptRoot 'test_hvigor_retry.ps1')
Stop-CiStage
Start-CiStage 'native-host'
# The native suites create their scratch trees under %TEMP%. A profile whose
# temp path cannot be created (a broken 8.3 short profile name, a locked
# directory) fails dozens of unrelated checks with parent_create_failed, so the
# gate pins its own writable temp root instead of trusting the caller's env.
$nativeTemp = Join-Path $repoRoot 'build/tmp'
New-Item -ItemType Directory -Path $nativeTemp -Force | Out-Null
$env:TEMP = $nativeTemp
$env:TMP = $nativeTemp
& "$PSScriptRoot/build_ohos_native.ps1" -Mode Host
if ($LASTEXITCODE -ne 0) { throw 'Native host build/tests failed' }
Stop-CiStage
Start-CiStage 'go-unit'
# The MITM proxy and the script bridge are Go packages compiled into a
# c-shared library, so neither CMake/CTest nor `node --test` ever executes
# their unit tests. Without this stage a bodypreview/rewrite/script regression
# ships while the rest of the gate stays green; it was a manual step before.
& (Join-Path $PSScriptRoot 'go_unit_tests.ps1')
if ($LASTEXITCODE -ne 0) { throw 'Go unit tests failed' }
Stop-CiStage
Start-CiStage 'arkts-node'
# Every top-level ArkTS test is part of the gate. Discovering them instead of
# listing them keeps new suites from silently dropping out of CI. Obsolete
# Flutter-era suites live in test/legacy and are intentionally not run.
$nodeTests = @(Get-ChildItem -LiteralPath (Join-Path $repoRoot 'test') -Filter 'ohos_*_test.cjs' |
  Sort-Object Name | ForEach-Object { "test/$($_.Name)" })
if ($nodeTests.Count -eq 0) { throw 'No ArkTS test files were found' }
# Run files in one process: the default per-file isolation spawns Node children
# with piped stdio, which confined Windows runners reject with EPERM. The test
# set is unchanged and still reports per-test results.
Invoke-Checked node (@('--test', '--test-isolation=none') + $nodeTests)
Stop-CiStage
Start-CiStage 'material-policy'
# Immersive material is disabled by module metadata, so no application source
# may import the API 26-only uiMaterial module or call systemMaterial.
Invoke-Checked python @('tool/check_material_policy.py', '--self-test')
Invoke-Checked python @('tool/check_material_policy.py')
Stop-CiStage
Start-CiStage 'api26-config'
# API 26 unifies compatible/target/compile into one string baseline and the
# project model follows the IDE version. Keep the template, native probe, SDK
# gate, module config and version-gated source rules in lockstep without an SDK.
Invoke-Checked python @('tool/api26_adaptation_check.py', '--self-test')
Invoke-Checked python @('tool/api26_adaptation_check.py')
Stop-CiStage
Start-CiStage 'unsigned-manifest'
Invoke-Checked python @('test/test_unsigned_manifest.py')
Stop-CiStage
Start-CiStage 'shadow-and-entry'
# Host binaries require the same compiler runtime as the CMake build process.
$compilerBin = 'C:/msys64/ucrt64/bin'
if (Test-Path -LiteralPath $compilerBin) { $env:PATH = "$compilerBin;$env:PATH" }
Invoke-Checked python @('tool/shadow_compare.py')
& "$PSScriptRoot/check_ohos_entry.ps1" -Module ohos/entry
if ($LASTEXITCODE -ne 0) { throw 'Native entry check failed' }
Stop-CiStage
if (-not $HostOnly) {
  Start-CiStage 'harmony-packages'
  $previousHap = $env:AQUASCOPE_TEST_HAP
  try {
    if (-not $SkipCompatBuild) {
      $opensslRoot = Join-Path $repoRoot 'build/openssl-src/openssl-openssl-3.0.15'
      if (-not (Test-Path (Join-Path $opensslRoot 'libssl.a')) -or
        -not (Test-Path (Join-Path $opensslRoot 'libcrypto.a'))) {
        & "$PSScriptRoot/build_openssl_ohos.ps1" -SdkRoot $SdkRoot
        if ($LASTEXITCODE -ne 0) { throw 'OpenSSL OHOS dependency build failed' }
      }
      & "$PSScriptRoot/build_sdk_compat.ps1" -Api 20 -SdkRoot $SdkRoot -Configuration Debug
      if ($LASTEXITCODE -ne 0) { throw 'HarmonyOS 6.0 / API 20 compatibility build failed' }
      $compatHap = Join-Path $repoRoot 'build/sdk-compat/artifacts/Aquascope-api20-debug-unsigned.hap'
      $env:AQUASCOPE_TEST_HAP = $compatHap
      Invoke-Checked python @('test/ohos_native_build_test.py')
      # 每次 API 20 兼容构建都会生成数 GB 的隔离工作树（18:24 曾把系统盘占满）。
      # 默认只保留最新一份；设置 AQUASCOPE_KEEP_SDK_COMPAT=1 可保留全部。
      if ($env:AQUASCOPE_KEEP_SDK_COMPAT -ne '1') {
        $compatRoot = Join-Path $repoRoot 'build/sdk-compat'
        Get-ChildItem -LiteralPath $compatRoot -Directory -Filter 'api*' -ErrorAction SilentlyContinue |
          Sort-Object LastWriteTime -Descending | Select-Object -Skip 1 |
          ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
      }
    }
    foreach ($configuration in @('Debug', 'Release')) {
      & "$PSScriptRoot/build_ohos_native.ps1" -Mode FullHap -SdkRoot $SdkRoot -Configuration $configuration
      if ($LASTEXITCODE -ne 0) { throw "$configuration HAP failed" }
      $folder = Join-Path $repoRoot "build/native-delivery/$configuration"
      $hap = Get-ChildItem -LiteralPath $folder -Filter '*.hap' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
      if (-not $hap) { throw 'Native delivery artifact missing' }
      $env:AQUASCOPE_TEST_HAP = $hap.FullName
      Invoke-Checked python @('test/ohos_native_build_test.py')
      # Non-blocking evidence: hashes are expected to change with timestamps,
      # signing and linker order, so they are never compared to a baseline.
      $previous = $ErrorActionPreference
      $ErrorActionPreference = 'Continue'
      try {
        & python tool/artifact_hashes.py --configuration $configuration --sdk-root $SdkRoot
        if ($LASTEXITCODE -ne 0) {
          Write-Warning "Artifact fingerprint collection failed for $configuration (non-blocking)"
        }
      } finally { $ErrorActionPreference = $previous }
    }
  } finally { $env:AQUASCOPE_TEST_HAP = $previousHap }
  Stop-CiStage
}
Write-Output 'Native build and regression checks completed. Evaluating functional completeness.'
Start-CiStage 'audit'
Invoke-Checked python @('tool/audit_coverage.py')
Stop-CiStage

# Performance stays an independent, non-blocking stage unless -PerfCheck is
# explicit. The first baseline is recorded, never silently retuned.
if ($Perf -or $PerfCheck) {
  Start-CiStage 'performance'
  $previous = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $perfCode = 0
  try {
    foreach ($suite in @('p2', 'p3', 'p3x', 'surge')) {
      $perf = @('tool/bench_native.py', '--suite', $suite, '--iterations', '3',
                '--out', "build/perf/ci/host-$suite.json")
      if ($PerfCheck) { $perf += '--check' }
      & python @perf
      if ($LASTEXITCODE -ne 0 -and $perfCode -eq 0) { $perfCode = $LASTEXITCODE }
    }
  } finally { $ErrorActionPreference = $previous }
  if ($PerfCheck -and $perfCode -ne 0) {
    throw 'Performance baseline check failed'
  }
  if (-not $PerfCheck -and $perfCode -ne 0) {
    Write-Warning 'Performance benchmark failed (non-blocking; rerun with -PerfCheck to gate)'
  }
  Stop-CiStage
}
$ciStarted.Stop()
$slowest = $stageTimings | Sort-Object seconds -Descending | Select-Object -First 5
Write-Output ("CI_TOTAL {0:N2}s" -f $ciStarted.Elapsed.TotalSeconds)
$slowest | Format-Table -AutoSize | Out-String -Width 200 | Write-Output
