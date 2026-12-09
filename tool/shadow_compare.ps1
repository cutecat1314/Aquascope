param(
  [string]$Fixture = 'test/fixtures/ohos_native_compat',
  [string]$Out = '.codeartsdoer/specs/ohos_native_backend/reports/native-compat.json'
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $repoRoot
try {
  & python tool/shadow_compare.py --fixture $Fixture --out $Out
  if ($LASTEXITCODE -ne 0) { throw 'Native compatibility verification failed' }
} finally { Pop-Location }
