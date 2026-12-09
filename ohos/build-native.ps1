param(
  [string]$SdkRoot = $env:DEVECO_SDK_HOME,
  [ValidateSet('Debug', 'Release')][string]$Configuration = 'Debug'
)
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '../tool/build_ohos_native.ps1') `
  -Mode FullHap -Configuration $Configuration -SdkRoot $SdkRoot
exit $LASTEXITCODE
