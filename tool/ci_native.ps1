param(
  [string]$SdkRoot = $env:DEVECO_SDK_HOME,
  [switch]$HostOnly,
  # Skip the isolated API 20 downlevel-compatibility package only for local
  # debugging; release evidence must keep this gate enabled. API 26 remains
  # the compile/target baseline and API 27+ requires forward adaptation.
  [switch]$SkipCompatBuild
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot
if ($SdkRoot) { $env:DEVECO_SDK_HOME = $SdkRoot }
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
  $previous = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    & $Program @Arguments
  } finally {
    $ErrorActionPreference = $previous
  }
  if ($LASTEXITCODE -ne 0) { throw "Native check failed: $Program $($Arguments -join ' ')" }
}

Start-CiStage 'static-checks'
Invoke-Checked python @('tool/check_native_only.py')
Invoke-Checked python @('tool/check_mihomo_entry.py')
Invoke-Checked python @('test/test_mihomo_entry.py')
Invoke-Checked python @('test/test_unsigned_manifest.py')
Stop-CiStage

Start-CiStage 'hvigor-retry'
& (Join-Path $PSScriptRoot 'test_hvigor_retry.ps1')
Stop-CiStage

Start-CiStage 'go-unit'
& (Join-Path $PSScriptRoot 'go_unit_tests.ps1')
if ($LASTEXITCODE -ne 0) { throw 'Go unit tests failed' }
Stop-CiStage

Start-CiStage 'mcp-build'
Push-Location (Join-Path $repoRoot 'mcp')
try {
  Invoke-Checked npm.cmd @('run', 'build')
} finally {
  Pop-Location
}
Stop-CiStage

Start-CiStage 'arkts-node'
$nodeTests = @(Get-ChildItem -LiteralPath (Join-Path $repoRoot 'test') -Filter 'ohos_*_test.cjs' |
  Sort-Object Name | ForEach-Object { "test/$($_.Name)" })
if ($nodeTests.Count -eq 0) { throw 'No ArkTS test files were found' }
Invoke-Checked node (@('--test', '--test-isolation=none') + $nodeTests)
Stop-CiStage

Start-CiStage 'material-policy'
Invoke-Checked python @('tool/check_material_policy.py', '--self-test')
Invoke-Checked python @('tool/check_material_policy.py')
Stop-CiStage

Start-CiStage 'api26-config'
Invoke-Checked python @('tool/api26_adaptation_check.py', '--self-test')
Invoke-Checked python @('tool/api26_adaptation_check.py')
Stop-CiStage

Start-CiStage 'entry-check'
& "$PSScriptRoot/check_ohos_entry.ps1" -Module ohos/entry
if ($LASTEXITCODE -ne 0) { throw 'Native entry check failed' }
Stop-CiStage

if (-not $HostOnly) {
  Start-CiStage 'harmony-packages'
  $previousHap = $env:AQUASCOPE_TEST_HAP
  try {
    if (-not $SkipCompatBuild) {
      & "$PSScriptRoot/build_sdk_compat.ps1" -Api 20 -SdkRoot $SdkRoot -Configuration Debug
      if ($LASTEXITCODE -ne 0) { throw 'HarmonyOS 6.0 / API 20 compatibility build failed' }
      $compatHap = Join-Path $repoRoot 'build/sdk-compat/artifacts/Aquascope-api20-debug-unsigned.hap'
      $env:AQUASCOPE_TEST_HAP = $compatHap
      Invoke-Checked python @('test/ohos_native_build_test.py')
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

$ciStarted.Stop()
$slowest = $stageTimings | Sort-Object seconds -Descending | Select-Object -First 5
Write-Output ("CI_TOTAL {0:N2}s" -f $ciStarted.Elapsed.TotalSeconds)
$slowest | Format-Table -AutoSize | Out-String -Width 200 | Write-Output
exit 0
