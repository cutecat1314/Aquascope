<#
.SYNOPSIS
  Builds the unsigned Release HAP and publishes it through a GitHub Release.

.DESCRIPTION
  GitHub-hosted runners cannot build this app: it needs the HarmonyOS 26.0.0 SDK
  and the DevEco toolchain. This script does the build locally, stages the
  artifact plus its checksum and manifest under dist/unsigned/, commits them,
  tags the release and pushes. The `Publish unsigned HAP` workflow then creates
  the GitHub Release and uploads the artifact for that tag.

.PARAMETER Version
  Release version, defaults to versionName in ohos/AppScope/app.json5.

.PARAMETER SdkRoot
  DevEco SDK root. Defaults to DEVECO_SDK_HOME, then ohos/local.properties.

.PARAMETER SkipBuild
  Reuse the HAP that is already in ohos/entry/build/default/outputs/default/.

.PARAMETER SkipPush
  Stage, commit and tag locally but do not push (the release is not published).

.PARAMETER AllowExistingTag
  Reuse an existing <version> tag instead of failing.
#>
param(
  [string]$Version,
  [string]$SdkRoot = $env:DEVECO_SDK_HOME,
  [switch]$SkipBuild,
  [switch]$SkipPush,
  [switch]$AllowExistingTag
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot

function Read-AppField([string]$Pattern) {
  $path = Join-Path $repoRoot 'ohos/AppScope/app.json5'
  $text = [System.IO.File]::ReadAllText($path)
  $match = [regex]::Match($text, $Pattern)
  if (-not $match.Success) { throw "ohos/AppScope/app.json5 does not contain $Pattern" }
  return $match.Groups[1].Value
}

function Write-Utf8([string]$Path, [string]$Text) {
  $encoding = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($Path, $Text, $encoding)
}

# Windows PowerShell turns native stderr into a terminating error while
# ErrorActionPreference is Stop. git routinely writes harmless warnings to
# stderr, so check exit codes instead.
function Invoke-Git {
  param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments)
  $previous = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $output = & git @Arguments 2>&1
    $code = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $previous
  }
  return [pscustomobject]@{ ExitCode = $code; Output = $output }
}

$bundleName = Read-AppField '"bundleName"\s*:\s*"([^"]+)"'
$versionName = Read-AppField '"versionName"\s*:\s*"([^"]+)"'
$versionCode = Read-AppField '"versionCode"\s*:\s*(\d+)'
if (-not $Version) { $Version = $versionName }

Write-Output "Publishing Aquascope $Version (versionCode $versionCode, bundle $bundleName)"

if (-not $SkipBuild) {
  $buildArguments = @{ Mode = 'FullHap'; Configuration = 'Release' }
  if ($SdkRoot) { $buildArguments['SdkRoot'] = $SdkRoot }
  $previousPreference = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    & (Join-Path $repoRoot 'tool/build_ohos_native.ps1') @buildArguments
    $buildExitCode = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $previousPreference
  }
  if ($buildExitCode -ne 0) { throw 'Release HAP build failed' }
}

$source = Join-Path $repoRoot 'ohos/entry/build/default/outputs/default/entry-default-unsigned.hap'
if (-not (Test-Path -LiteralPath $source)) {
  throw "Unsigned HAP not found at $source. Build with signingConfigs empty or pass -SkipBuild after building."
}

$dist = Join-Path $repoRoot 'dist/unsigned'
New-Item -ItemType Directory -Path $dist -Force | Out-Null
foreach ($file in [System.IO.Directory]::GetFiles($dist)) {
  $extension = [System.IO.Path]::GetExtension($file)
  if ($extension -eq '.hap' -or $extension -eq '.sha256') { [System.IO.File]::Delete($file) }
}
foreach ($name in @('manifest.json', 'RELEASE_NOTES.md')) {
  $path = Join-Path $dist $name
  if ([System.IO.File]::Exists($path)) { [System.IO.File]::Delete($path) }
}

$artifact = "Aquascope-$Version-unsigned.hap"
$target = Join-Path $dist $artifact
Copy-Item -LiteralPath $source -Destination $target -Force

# Read the SDK/version facts from the package itself instead of local build
# configuration, and refuse anything that already carries signature material.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [System.IO.Compression.ZipFile]::OpenRead($target)
try {
  $moduleEntry = $archive.GetEntry('module.json')
  if (-not $moduleEntry) { throw 'module.json is missing from the HAP; the package looks broken' }
  $reader = New-Object System.IO.StreamReader($moduleEntry.Open())
  try { $moduleText = $reader.ReadToEnd() } finally { $reader.Dispose() }
  $signatureEntries = @($archive.Entries | Where-Object { $_.FullName -match '^META-INF/.*\.(RSA|SF|DSA)$' })
  $nativeEntries = @($archive.Entries | Where-Object { $_.FullName -like 'libs/*' })
} finally {
  $archive.Dispose()
}
if ($signatureEntries.Count -gt 0) {
  throw 'Refusing to publish: the HAP already contains signature material. Build with signingConfigs empty.'
}
if ($nativeEntries.Count -eq 0) { throw 'Refusing to publish: the HAP has no native libraries.' }

$module = $moduleText | ConvertFrom-Json
$compatibleSdk = $module.app.compileSdkVersion
$releaseType = $module.app.apiReleaseType

$hash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLower()
$size = (Get-Item -LiteralPath $target).Length
Write-Utf8 (Join-Path $dist "$artifact.sha256") "$hash  $artifact`n"

$commit = 'unknown'
$gitCommit = Invoke-Git -Arguments @('rev-parse', '--short', 'HEAD')
if ($gitCommit.ExitCode -eq 0) { $commit = ([string]$gitCommit.Output).Trim() }
$builtAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')

$manifest = [ordered]@{
  app                  = 'Aquascope'
  bundleName           = $bundleName
  versionName          = $Version
  versionCode          = [int]$versionCode
  compatibleSdkVersion = $compatibleSdk
  apiReleaseType       = $releaseType
  buildMode            = 'release'
  signed               = $false
  artifact             = $artifact
  sizeBytes            = $size
  sha256               = $hash
  builtAtUtc           = $builtAt
  gitCommit            = $commit
}
Write-Utf8 (Join-Path $dist 'manifest.json') ($manifest | ConvertTo-Json -Depth 4)

$templatePath = Join-Path $repoRoot 'tool/templates/unsigned-release-notes.md'
$notes = [System.IO.File]::ReadAllText($templatePath)
$sizeText = '{0:N1} MB' -f ($size / 1MB)
$sdkLabel = "$compatibleSdk ($releaseType)"
$replacements = @{
  '{{VERSION}}'      = $Version
  '{{VERSION_CODE}}' = $versionCode
  '{{BUNDLE}}'       = $bundleName
  '{{SDK}}'          = $sdkLabel
  '{{ARTIFACT}}'     = $artifact
  '{{SIZE}}'         = $sizeText
  '{{SHA256}}'       = $hash
  '{{BUILT_AT}}'     = $builtAt
  '{{COMMIT}}'       = $commit
}
foreach ($key in $replacements.Keys) { $notes = $notes.Replace($key, $replacements[$key]) }
Write-Utf8 (Join-Path $dist 'RELEASE_NOTES.md') $notes

Write-Output "Artifact: $target ($sizeText, sha256 $hash)"

$verifyArgs = @((Join-Path $repoRoot 'tool/verify_unsigned_manifest.py'), '--dir', $dist, '--expected-version', $Version)
if ($commit -and $commit -ne 'unknown') {
  $verifyArgs += @('--expected-commit', $commit)
}
& python @verifyArgs
if ($LASTEXITCODE -ne 0) { throw 'Unsigned manifest verification failed' }

$gitResult = Invoke-Git -Arguments @('add', '--', 'dist/unsigned')
if ($gitResult.ExitCode -ne 0) { throw "git add failed: $($gitResult.Output)" }

$gitResult = Invoke-Git -Arguments @('status', '--porcelain', '--', 'dist/unsigned')
if ($gitResult.Output) {
  $gitResult = Invoke-Git -Arguments @('commit', '-m', "release: unsigned HAP $Version", '--quiet')
  if ($gitResult.ExitCode -ne 0) { throw "git commit failed: $($gitResult.Output)" }
  Write-Output 'Committed dist/unsigned'
} else {
  Write-Output 'dist/unsigned is already up to date'
}

# Release tag is exactly the app versionName (no v-prefix) so GitHub releases
# line up with the version shown by the app itself.
$tag = "$Version"
$gitResult = Invoke-Git -Arguments @('tag', '--list', $tag)
if ($gitResult.Output) {
  if (-not $AllowExistingTag) {
    throw "Tag $tag already exists. Bump versionName or pass -AllowExistingTag."
  }
  Write-Output "Reusing existing tag $tag"
} else {
  $gitResult = Invoke-Git -Arguments @('tag', '-a', $tag, '-m', "Aquascope $Version (unsigned)")
  if ($gitResult.ExitCode -ne 0) { throw "git tag failed: $($gitResult.Output)" }
  Write-Output "Tagged $tag"
}

if ($SkipPush) {
  Write-Output "Skipped push. Run: git push origin HEAD; git push origin refs/tags/$tag"
  exit 0
}

$gitResult = Invoke-Git -Arguments @('push', 'origin', 'HEAD')
if ($gitResult.ExitCode -ne 0) { throw "git push failed: $($gitResult.Output)" }
$gitResult = Invoke-Git -Arguments @('push', 'origin', "refs/tags/$tag")
if ($gitResult.ExitCode -ne 0) { throw "git push of the release tag failed: $($gitResult.Output)" }

$gitResult = Invoke-Git -Arguments @('remote', 'get-url', 'origin')
$remote = ([string]$gitResult.Output).Trim() -replace '\.git$', ''
Write-Output "Pushed $tag. The publish workflow is creating the release:"
Write-Output "  $remote/actions"
Write-Output "  $remote/releases/tag/$tag"
