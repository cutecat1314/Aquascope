param(
  [string[]]$Roots = @("native-backend/include", "native-backend/src"),
  [string]$Allow = "node_api.h"
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$forbidden = @(
  'ohos/',
  '<ohos',
  'flutter/',
  'dart_api',
  'jni.h',
  'ace_',
  'native_window'
)
$failures = @()
$files = @()
foreach ($root in $Roots) {
  $full = Join-Path $repoRoot $root
  if (-not (Test-Path $full)) { continue }
  $files += Get-ChildItem -Path $full -Recurse -Include *.h, *.hpp, *.c, *.cc, *.cpp
}

foreach ($file in $files) {
  $relative = $file.FullName.Substring($repoRoot.Length + 1)
  $inBinding = $relative -match 'src[\\/]binding[\\/]napi_'
  $lines = Get-Content -LiteralPath $file.FullName
  for ($i = 0; $i -lt $lines.Count; $i++) {
    $line = $lines[$i]
    if ($line -notmatch '^\s*#\s*include') { continue }
    if ($inBinding -and $line.Contains($Allow)) { continue }
    foreach ($token in $forbidden) {
      if ($line.Contains($token)) {
        $failures += "${relative}:$($i + 1): $($line.Trim())"
      }
    }
  }
}

if ($failures.Count -gt 0) {
  Write-Output "Forbidden platform headers found:"
  $failures | ForEach-Object { Write-Output "  $_" }
  exit 1
}

Write-Output "Native header check passed ($($files.Count) files scanned)."
exit 0