<#
.SYNOPSIS
  Build Aquascope against a lower compatibleSdkVersion using the installed SDK.

.DESCRIPTION
  Creates an isolated, unsigned copy under build/sdk-compat/. The real root
  build-profile.json5 (which may contain signing material) and local.properties
  are never read or copied. In addition to a successful HAP, every ArkTS warning
  about an API newer than the compatible SDK is treated as a failure.

  This proves compilation/package compatibility only. It does not prove that an
  older SDK was installed, that older native syscalls exist, or that an older
  device passes runtime acceptance.

.PARAMETER Api
  Downlevel compatibility level below the API 26 baseline. Supported range:
  20-25; the product floor is API 20 (HarmonyOS 6.0.0).
  Built-in mappings: 20 -> 6.0.0(20), 21 -> 6.0.1(21), 22 -> 6.0.2(22),
  23 -> 6.1.0(23), 24 -> 6.1.1(24). API 25 is absent from Huawei's public
  all-version list as of 2026-12-12 and therefore has no guessed mapping.
  API 26 uses the normal build; API 27+ belongs to forward adaptation, not
  this downlevel compatibility script.

.PARAMETER SdkVersion
  Explicit compatibleSdkVersion for a custom level without a built-in mapping.
  API 25 requires official version evidence before supplying this override.

.PARAMETER ExpectedMinApiVersion
  Numeric minAPIVersion expected in module.json. Computed from SdkVersion when
  omitted; use this only when a custom toolchain encodes versions differently.

.PARAMETER ArkTsOnly
  Skip externalNativeOptions for a fast UI/API probe. The resulting package is
  not a functional application and is marked arkts-only in its result JSON.
#>
param(
  [ValidateRange(20, 25)][int]$Api = 20,
  [string]$SdkRoot = $env:DEVECO_SDK_HOME,
  [string]$SdkVersion,
  [Nullable[int]]$ExpectedMinApiVersion,
  [ValidateSet('Debug', 'Release')][string]$Configuration = 'Debug',
  [switch]$ArkTsOnly
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot

if (-not $SdkRoot) { throw 'Pass -SdkRoot or set DEVECO_SDK_HOME; local.properties is intentionally not read.' }
if (-not $SdkVersion) {
  $SdkVersion = switch ($Api) {
    20 { '6.0.0(20)' }
    21 { '6.0.1(21)' }
    22 { '6.0.2(22)' }
    23 { '6.1.0(23)' }
    24 { '6.1.1(24)' }
    25 { throw 'API 25 is absent from the official all-version list; pass -SdkVersion only after confirming its exact platform mapping.' }
    default { throw "Pass -SdkVersion for custom API level $Api." }
  }
}
$versionMatch = [regex]::Match($SdkVersion, '^(\d+)\.(\d+)\.(\d+)\((\d+)\)$')
if (-not $versionMatch.Success) { throw "Invalid compatibleSdkVersion: $SdkVersion" }
if (-not $ExpectedMinApiVersion) {
  $ExpectedMinApiVersion = [int]$versionMatch.Groups[1].Value * 10000000 +
    [int]$versionMatch.Groups[2].Value * 100000 +
    [int]$versionMatch.Groups[3].Value * 1000 + [int]$versionMatch.Groups[4].Value
}
if ([int]$versionMatch.Groups[4].Value -ne $Api) {
  throw "SdkVersion API level does not match -Api $Api."
}
if ($ExpectedMinApiVersion -lt 60000020) {
  throw 'The downlevel compatibility floor is HarmonyOS 6.0 / API 20; API 12-19 is outside the product range.'
}
$sdkApiLevel = [int]$versionMatch.Groups[4].Value
if ($sdkApiLevel -ge 26) {
  throw 'This script handles API 20-25 downlevel compatibility only; API 26 is the baseline and API 27+ requires forward adaptation.'
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$workRoot = Join-Path $repoRoot "build/sdk-compat/api$Api-$stamp"
$artifactRoot = Join-Path $repoRoot 'build/sdk-compat/artifacts'
New-Item -ItemType Directory -Force -Path $workRoot, $artifactRoot | Out-Null

function Copy-Tree([string]$Source, [string]$Destination) {
  if (-not (Test-Path -LiteralPath $Source)) { throw "Required source is missing: $Source" }
  Copy-Item -LiteralPath $Source -Destination $Destination -Recurse -Force
}

Copy-Tree (Join-Path $repoRoot 'ohos/AppScope') (Join-Path $workRoot 'AppScope')
Copy-Tree (Join-Path $repoRoot 'ohos/hvigor') (Join-Path $workRoot 'hvigor')
Copy-Tree (Join-Path $repoRoot 'ohos/entry/src') (Join-Path $workRoot 'entry/src')
Copy-Tree (Join-Path $repoRoot 'ohos/entry/libs') (Join-Path $workRoot 'entry/libs')
New-Item -ItemType Directory -Force -Path (Join-Path $workRoot 'entry') | Out-Null
Copy-Item -LiteralPath (Join-Path $repoRoot 'ohos/entry/hvigorfile.ts') -Destination (Join-Path $workRoot 'entry/hvigorfile.ts') -Force
Copy-Item -LiteralPath (Join-Path $repoRoot 'ohos/entry/oh-package.json5') -Destination (Join-Path $workRoot 'entry/oh-package.json5') -Force
Copy-Item -LiteralPath (Join-Path $repoRoot 'ohos/hvigorfile.ts') -Destination (Join-Path $workRoot 'hvigorfile.ts') -Force
Copy-Item -LiteralPath (Join-Path $repoRoot 'ohos/oh-package.json5') -Destination (Join-Path $workRoot 'oh-package.json5') -Force

$product = [ordered]@{
  name = 'default'
  compatibleSdkVersion = $SdkVersion
  targetSdkVersion = '26.0.0'
  compileSdkVersion = '26.0.0'
  runtimeOS = 'HarmonyOS'
}
$projectProfile = [ordered]@{
  app = [ordered]@{
    products = @($product)
    buildModeSet = @([ordered]@{ name = 'debug' }, [ordered]@{ name = 'release' })
  }
  modules = @([ordered]@{
    name = 'entry'
    srcPath = './entry'
    targets = @([ordered]@{ name = 'default'; applyToProducts = @('default') })
  })
}
$json = $projectProfile | ConvertTo-Json -Depth 8
[System.IO.File]::WriteAllText((Join-Path $workRoot 'build-profile.json5'), $json,
  (New-Object System.Text.UTF8Encoding($false)))

$entryProfile = [ordered]@{
  apiType = 'stageMode'
  targets = @([ordered]@{ name = 'default'; runtimeOS = 'HarmonyOS' })
}
if (-not $ArkTsOnly) {
  $entryProfile['buildOption'] = [ordered]@{
    externalNativeOptions = [ordered]@{
      path = './src/main/cpp/CMakeLists.txt'
      arguments = ''
      cppFlags = ''
      abiFilters = @('arm64-v8a')
    }
  }
}
[System.IO.File]::WriteAllText((Join-Path $workRoot 'entry/build-profile.json5'),
  ($entryProfile | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))

# The temporary project is at a different relative depth. Point its generated
# CMake file at the original read-only native sources and prebuilt OpenSSL.
if (-not $ArkTsOnly) {
  $cmakePath = Join-Path $workRoot 'entry/src/main/cpp/CMakeLists.txt'
  $cmake = [System.IO.File]::ReadAllText($cmakePath)
  $repoCmake = $repoRoot.Replace('\', '/')
  $cmake = [regex]::Replace($cmake, 'set\(BRIDGE_ROOT "[^"]+"\)', "set(BRIDGE_ROOT `"$repoCmake/third_party/quickjs-c-bridge/cxx`")")
  $cmake = [regex]::Replace($cmake, 'set\(ZSTD_ROOT "[^"]+"\)', "set(ZSTD_ROOT `"$repoCmake/third_party/zstd`")")
  $cmake = [regex]::Replace($cmake, 'set\(AQUASCOPE_NATIVE "[^"]+"\)', "set(AQUASCOPE_NATIVE `"$repoCmake/native-backend`")")
  $cmake = [regex]::Replace($cmake, 'set\(NATIVE_OPENSSL "[^"]+"\)', "set(NATIVE_OPENSSL `"$repoCmake/build/openssl-src/openssl-openssl-3.0.15`")")
  [System.IO.File]::WriteAllText($cmakePath, $cmake, (New-Object System.Text.UTF8Encoding($false)))
}

$studio = Split-Path -Parent $SdkRoot
$env:DEVECO_SDK_HOME = $SdkRoot
if (-not $env:JAVA_HOME) { $env:JAVA_HOME = Join-Path $studio 'jbr' }
$node = Join-Path $studio 'tools/node/node.exe'
$hvigor = Join-Path $studio 'tools/hvigor/bin/hvigorw.js'
if (-not (Test-Path -LiteralPath $node) -or -not (Test-Path -LiteralPath $hvigor)) {
  throw 'DevEco bundled Node/hvigor not found under the supplied SDK studio directory.'
}
$logPath = Join-Path $repoRoot "build/sdk-compat/api$Api-$stamp.log"
$previousPreference = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
  Push-Location $workRoot
  try {
    & $node $hvigor --mode module -p product=default -p "buildMode=$($Configuration.ToLowerInvariant())" assembleHap --no-daemon *> $logPath
    $buildExit = $LASTEXITCODE
  } finally { Pop-Location }
} finally { $ErrorActionPreference = $previousPreference }

if ($buildExit -ne 0) {
  Write-Output "Compatibility build failed; log: $logPath"
  Select-String -Path $logPath -Pattern 'ERROR|ArkTS:ERROR|CMake Error|FAILED' | Select-Object -Last 40 | ForEach-Object { $_.Line }
  exit $buildExit
}

$logText = [regex]::Replace([System.IO.File]::ReadAllText($logPath), "\x1b\[[0-9;]*m", '')
$warnings = [regex]::Matches($logText, "The '([^']+)' API is supported since SDK version ([0-9.]+)\.")
$apiWarnings = @($warnings | ForEach-Object {
  [pscustomobject]@{ api = $_.Groups[1].Value; since = $_.Groups[2].Value }
} | Sort-Object api, since -Unique)
if ($apiWarnings.Count -gt 0) {
  $apiWarnings | Format-Table -AutoSize | Out-String -Width 240 | Write-Output
  throw "Found $($apiWarnings.Count) high-version API warning(s) at compatibleSdkVersion $SdkVersion. Gate or replace them."
}

$sourceHap = Join-Path $workRoot "entry/build/default/outputs/default/entry-default-signed.hap"
if (-not (Test-Path -LiteralPath $sourceHap)) {
  $sourceHap = Join-Path $workRoot "entry/build/default/outputs/default/entry-default-unsigned.hap"
}
if (-not (Test-Path -LiteralPath $sourceHap)) { throw "Compatibility HAP missing; see $logPath" }

Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [System.IO.Compression.ZipFile]::OpenRead($sourceHap)
try {
  $entry = $archive.GetEntry('module.json')
  if (-not $entry) { throw 'module.json missing from compatibility HAP' }
  $reader = New-Object System.IO.StreamReader($entry.Open())
  try { $module = ($reader.ReadToEnd() | ConvertFrom-Json) } finally { $reader.Dispose() }
  $nativeEntries = @($archive.Entries | Where-Object { $_.FullName -like 'libs/*' })
  $signatureEntries = @($archive.Entries | Where-Object { $_.FullName -match '^META-INF/.*\.(RSA|SF|DSA)$' })
} finally { $archive.Dispose() }

$actualMin = [int]$module.app.minAPIVersion
if ($actualMin -ne $ExpectedMinApiVersion) {
  throw "Unexpected minAPIVersion: expected $ExpectedMinApiVersion, actual $actualMin"
}
$actualTarget = [int]$module.app.targetAPIVersion
if ($actualTarget -ne 260000026) {
  throw "Compatibility builds must retain the API 26.0.0 baseline target 260000026; actual $actualTarget"
}
if ($signatureEntries.Count -gt 0) { throw 'Unexpected signature material in isolated compatibility HAP' }
if (-not $ArkTsOnly -and $nativeEntries.Count -eq 0) { throw 'Full compatibility build contains no native libraries' }

$hapName = "Aquascope-api$Api-$($Configuration.ToLowerInvariant())-unsigned.hap"
$hapDestination = Join-Path $artifactRoot $hapName
Copy-Item -LiteralPath $sourceHap -Destination $hapDestination -Force
$result = [ordered]@{
  api = $Api
  compatibleSdkVersion = $SdkVersion
  minAPIVersion = $actualMin
  targetAPIVersion = $module.app.targetAPIVersion
  compileSdkVersion = $module.app.compileSdkVersion
  configuration = $Configuration
  arkTsOnly = [bool]$ArkTsOnly
  nativeEntryCount = $nativeEntries.Count
  highVersionApiWarnings = $apiWarnings
  log = $logPath
  workRoot = $workRoot
  artifact = $hapDestination
  runtimeVerified = $false
  olderSdkInstalledAndUsed = $false
}
$resultPath = Join-Path $artifactRoot "api$Api-$stamp.json"
[System.IO.File]::WriteAllText($resultPath, ($result | ConvertTo-Json -Depth 6),
  (New-Object System.Text.UTF8Encoding($false)))
Write-Output "COMPAT_OK api=$Api minAPIVersion=$actualMin target=$($module.app.targetAPIVersion) warnings=0 native=$($nativeEntries.Count)"
Write-Output "HAP=$hapDestination"
Write-Output "RESULT=$resultPath"
