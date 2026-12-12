param(
  [string]$Version = "3.0.15",
  [string]$SdkRoot = $env:DEVECO_SDK_HOME,
  [string]$WorkDir = "build/openssl-src",
  [string]$CacheDir = "build/deps-cache",
  [switch]$AllowDownload,
  [switch]$PrepareOnly,
  [switch]$Verify
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot
# OpenSSL Configure rejects a relative --prefix, so anchor the work directory to
# the repository root before deriving the source directory and prefix from it.
if (-not [System.IO.Path]::IsPathRooted($WorkDir)) { $WorkDir = Join-Path $repoRoot $WorkDir }

$expectedSha256 = "9f823ef7168cd78315fe61f2147b6d65bb344a32755f4fe76b3002af91a1bb0b"

function Resolve-SdkRoot {
  if ($SdkRoot) { return $SdkRoot }
  $local = Join-Path $repoRoot "ohos/local.properties"
  if (Test-Path $local) {
    $line = Select-String -Path $local -Pattern '^hwsdk.dir=(.+)$' | Select-Object -First 1
    if ($line) { return $line.Matches[0].Groups[1].Value.Replace('\\', '\') }
  }
  throw "Set DEVECO_SDK_HOME or pass -SdkRoot."
}

$sdk = Resolve-SdkRoot
# Windows PowerShell 5.1 + dash cannot carry quoted spaces in CC/AR/RANLIB;
# resolve the SDK through a space-free junction and use forward slashes.
if ($sdk -match ' ') {
  $junction = "C:\aquascope-ohos-sdk"
  if (Test-Path -LiteralPath $junction) {
    $existing = (Get-Item -LiteralPath $junction).Target
    if ($existing -ne $sdk) { Remove-Item -LiteralPath $junction -Force }
  }
  if (-not (Test-Path -LiteralPath $junction)) {
    New-Item -ItemType Junction -Path $junction -Target $sdk | Out-Null
  }
  $sdk = $junction
}
$ndk = Join-Path $sdk "default/openharmony/native"
$llvm = Join-Path $ndk "llvm/bin"
$sysroot = Join-Path $ndk "sysroot"
$clang = Join-Path $llvm "clang.exe"
$ar = Join-Path $llvm "llvm-ar.exe"
$ranlib = Join-Path $llvm "llvm-ranlib.exe"
$readelf = Join-Path $llvm "llvm-readelf.exe"

$perl = "C:\msys64\usr\bin\perl.exe"
$make = "C:\msys64\usr\bin\make.exe"
$dash = "C:\msys64\usr\bin\dash.exe"
foreach ($tool in @($perl, $make, $dash)) {
  if (-not (Test-Path $tool)) { throw "Missing MSYS2 tool: $tool" }
}
foreach ($tool in @($clang, $ar, $ranlib, $readelf)) {
  if (-not (Test-Path $tool)) { throw "Missing OHOS tool: $tool" }
}

$archive = Join-Path $WorkDir "openssl-$Version.tar.gz"
$sourceDir = Join-Path $WorkDir "openssl-openssl-$Version"
# Forward slashes keep OpenSSL's generated ENGINESDIR/MODULESDIR macros valid C strings.
$prefix = (Join-Path $sourceDir "ohos-prefix").Replace('\','/')
$env:PATH = "C:\msys64\usr\bin;$env:PATH"

if ($Verify) {
  foreach ($artifact in @("libcrypto.a", "libssl.a")) {
    $path = Join-Path $sourceDir $artifact
    if (-not (Test-Path $path)) { throw "Missing artifact: $path" }
    $machine = & $readelf -h $path | Select-String -Pattern 'Machine:' | Select-Object -First 1
    Write-Output "$artifact : $($machine.Line.Trim())"
  }
  exit 0
}

New-Item -ItemType Directory -Force $WorkDir | Out-Null
if (-not [System.IO.Path]::IsPathRooted($CacheDir)) {
  $CacheDir = Join-Path $repoRoot $CacheDir
}
$cachedArchive = Join-Path $CacheDir "openssl-$Version.tar.gz"
if (-not (Test-Path $archive) -and (Test-Path $cachedArchive)) {
  Copy-Item -LiteralPath $cachedArchive -Destination $archive -Force
  Write-Output "Using cached OpenSSL archive: $cachedArchive"
}
if (-not (Test-Path $archive)) {
  if (-not $AllowDownload) {
    throw "OpenSSL archive missing. Offline build requires $cachedArchive with SHA-256 $expectedSha256 (or pass -AllowDownload once to fetch it)."
  }
  $url = "https://codeload.github.com/openssl/openssl/tar.gz/refs/tags/openssl-$Version"
  # Windows PowerShell 5.1 aliases `curl` to Invoke-WebRequest, which rejects curl flags.
  # Resolve the native binary explicitly so the download works under both pwsh and 5.1.
  $curlExe = (Get-Command curl.exe -ErrorAction SilentlyContinue).Source
  if ($curlExe) {
    & $curlExe -L --max-time 300 -o $archive $url
    if ($LASTEXITCODE -ne 0) { throw "OpenSSL download failed" }
  } else {
    Invoke-WebRequest -Uri $url -OutFile $archive -UseBasicParsing
  }
}
$hash = (Get-FileHash -Algorithm SHA256 $archive).Hash.ToLower()
if ($hash -ne $expectedSha256) {
  throw "OpenSSL archive hash mismatch: $hash"
}
if (-not (Test-Path $cachedArchive)) {
  New-Item -ItemType Directory -Force $CacheDir | Out-Null
  Copy-Item -LiteralPath $archive -Destination $cachedArchive -Force
  Write-Output "Cached verified OpenSSL archive: $cachedArchive"
}

if (-not (Test-Path $sourceDir)) {
  & tar xzf "$($archive.Replace('\','/'))" --force-local -C "$($WorkDir.Replace('\','/'))"
  if ($LASTEXITCODE -ne 0) { throw "OpenSSL extract failed" }
}
if ($PrepareOnly) {
  Write-Output "OpenSSL archive verified and source prepared: $sourceDir"
  exit 0
}

Push-Location $sourceDir
try {
  if (-not (Test-Path "Makefile")) {
    # Windows PowerShell 5.1 splits `--prefix="$value"` into two arguments, which
    # leaves Configure with an empty prefix. Build the argument first so both
    # Windows PowerShell 5.1 and pwsh pass `--prefix=<dir>` as a single token.
    $prefixArgument = "--prefix=$prefix"
    & $perl ./Configure linux-aarch64 no-shared no-tests no-asm $prefixArgument
    if ($LASTEXITCODE -ne 0) { throw "OpenSSL configure failed" }
  }

  $cc = "$($clang.Replace('\','/')) -target aarch64-linux-ohos --sysroot=$($sysroot.Replace('\','/')) -D__MUSL__"
  & $make "SHELL=$($dash.Replace('\','/'))" -j4 build_libs "CC=$cc" "AR=$($ar.Replace('\','/'))" "RANLIB=$($ranlib.Replace('\','/'))"
  if ($LASTEXITCODE -ne 0) { throw "OpenSSL build failed" }
} finally {
  Pop-Location
}

$env:DEVECO_SDK_HOME = $sdk
& $PSCommandPath -Version $Version -SdkRoot $sdk -WorkDir $WorkDir -Verify