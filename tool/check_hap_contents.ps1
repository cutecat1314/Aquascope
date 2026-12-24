param(
  [Parameter(Mandatory = $true)][string]$Hap,
  [string]$ReadElf = "",
  [switch]$ExpectNativeOnly,
  [switch]$Keep
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$hapPath = (Resolve-Path $Hap).Path

function Resolve-SdkRoot {
  $sdk = $env:DEVECO_SDK_HOME
  if ($sdk) { return $sdk }
  $local = Join-Path $repoRoot "ohos/local.properties"
  if (Test-Path $local) {
    $line = Select-String -Path $local -Pattern '^hwsdk.dir=(.+)$' | Select-Object -First 1
    if ($line) { return $line.Matches[0].Groups[1].Value.Replace('\\', '\') }
  }
  return $null
}

if (-not $ReadElf) {
  $sdk = Resolve-SdkRoot
  if ($sdk) {
    $candidate = Join-Path $sdk "default/openharmony/native/llvm/bin/llvm-readelf.exe"
    if (Test-Path $candidate) { $ReadElf = $candidate }
  }
}

$temp = Join-Path $env:TEMP ("pp_hap_check_" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip = [System.IO.Compression.ZipFile]::OpenRead($hapPath)
  try {
    $entries = $zip.Entries | Where-Object { $_.Name } | ForEach-Object { $_.FullName.Replace('\', '/') }
  } finally {
    $zip.Dispose()
  }
  [System.IO.Compression.ZipFile]::ExtractToDirectory($hapPath, $temp)

  $forbidden = $entries | Where-Object {
    $_ -match '(?i)(^|/)(flutter|flutter_assets|libflutter|libdart|libapp\.so|libcode_forge|vm_snapshot|isolate_snapshot|code_forge|dart|libaquascope_core\.so|libfastdev_quickjs_runtime\.so|libaquascope_zstd\.so)|\.dart$'
  }
  if ($forbidden) {
    Write-Output "Forbidden legacy Flutter/Dart or retired C++ stack artifacts found:"
    $forbidden | ForEach-Object { Write-Output "  $_" }
    exit 1
  }

  $required = @("ets/modules.abc", "module.json")
  if ($ExpectNativeOnly) {
    $required += @(
      "libs/arm64-v8a/libmeta.so",
      "libs/arm64-v8a/libentry.so",
      "libs/arm64-v8a/libmihomo_mitm.so",
      "libs/arm64-v8a/libmihomo_script.so",
      "libs/arm64-v8a/libmihomo_mitm_napi.so",
      "libs/arm64-v8a/libc++_shared.so",
      "resources/rawfile/geoip.metadb",
      "resources/rawfile/GeoSite.dat",
      "resources/rawfile/ASN.mmdb",
      "resources/rawfile/BundleMRS.7z",
      "resources/rawfile/zash.zip"
    )
    if (-not $ReadElf -or -not (Test-Path -LiteralPath $ReadElf)) {
      throw "Native-only delivery requires llvm-readelf; dependency verification cannot be skipped."
    }
  }
  foreach ($name in $required) {
    if (-not ($entries -contains $name)) {
      Write-Output "Missing expected HAP entry: $name"
      exit 1
    }
  }

  $libs = $entries | Where-Object { $_ -like "libs/*.so" }
  if (-not $libs) {
    Write-Output "No native libraries found under libs/"
    exit 1
  }

  Write-Output "Native libraries:"
  $probeLib = $null
  foreach ($lib in $libs) {
    $full = Join-Path $temp $lib
    $size = (Get-Item $full).Length
    Write-Output "  $lib ($size bytes)"
    if ($lib -like "*libaquascope_probe.so") { $probeLib = $full }
  }

  if (-not $probeLib) {
    $coreLib = $libs | Where-Object { $_ -like "*libentry.so" } | Select-Object -First 1
    if ($coreLib) { $probeLib = Join-Path $temp $coreLib }
  }

  if ($ReadElf -and $probeLib) {
    $needed = & $ReadElf -d $probeLib | Select-String -Pattern 'NEEDED' | ForEach-Object { $_.Line.Trim() }
    if ($LASTEXITCODE -ne 0) { throw "llvm-readelf failed" }
    Write-Output "DT_NEEDED for $(Split-Path -Leaf $probeLib):"
    $needed | ForEach-Object { Write-Output "  $_" }
    $joined = ($needed -join "`n")
    if ($joined -notmatch "libace_napi\.z\.so") {
      Write-Output "libace_napi.z.so missing from DT_NEEDED"
      exit 1
    }
    if ($ExpectNativeOnly) {
      $allowed = @('libace_napi.z.so', 'libhilog_ndk.z.so', 'libc++_shared.so', 'libc.so', 'libm.so', 'libdl.so')
      foreach ($line in $needed) {
        if ($line -match '\[([^]]+)\]' -and $Matches[1] -notin $allowed) {
          throw "Unexpected native core dependency: $($Matches[1])"
        }
      }
    }
  } else {
    Write-Output "llvm-readelf not available; DT_NEEDED check skipped (mark unverified)"
  }

  if ($ExpectNativeOnly) {
    & python (Join-Path $PSScriptRoot 'check_mihomo_entry.py') --hap $hapPath
    if ($LASTEXITCODE -ne 0) { throw 'Mihomo HAP integration check failed' }
  }
  Write-Output "HAP contents check passed: $hapPath"
  exit 0
} finally {
  if (-not $Keep) {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
  } else {
    Write-Output "Extracted HAP kept at $temp"
  }
}
