param(
  [Parameter(Mandatory = $true)][string]$Module = "ohos/entry"
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$target = Join-Path $repoRoot $Module
if (-not (Test-Path $target)) {
  Write-Output "Module not found: $target"
  exit 1
}

$patterns = @(
  "FlutterAbility",
  "FlutterPage",
  "MethodChannel",
  "@ohos/flutter_ohos",
  "flutter_assets",
  "GeneratedPluginRegistrant"
)
$hits = @()
Get-ChildItem -Path $target -Recurse -File -Include *.ets,*.ts,*.json5,*.json |
  Where-Object { $_.FullName -notmatch '[\\/](build|oh_modules|\.hvigor|\.cache)[\\/]' } |
  ForEach-Object {
    $file = $_
    $line = 0
    Get-Content -LiteralPath $file.FullName | ForEach-Object {
      $line += 1
      $text = $_
      foreach ($pattern in $patterns) {
        if ($text -match [regex]::Escape($pattern)) {
          $hits += [pscustomobject]@{ File = $file.FullName; Line = $line; Pattern = $pattern; Text = $text.Trim() }
        }
      }
    }
  }

if ($hits.Count -gt 0) {
  Write-Output "Flutter references found in ${Module}:"
  $hits | ForEach-Object { Write-Output ("  {0}:{1} [{2}] {3}" -f $_.File, $_.Line, $_.Pattern, $_.Text) }
  exit 1
}

$pages = Join-Path $target "src/main/ets/pages/Index.ets"
if (-not (Test-Path $pages)) {
  Write-Output "Missing native entry page: pages/Index.ets"
  exit 1
}

Write-Output "Entry check passed: $Module (no Flutter references; pages/Index.ets present)"
exit 0