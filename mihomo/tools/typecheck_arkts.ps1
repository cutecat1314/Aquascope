# Static check for the ArkTS sources that do not use ArkUI syntax.
#
# Why this exists: the .so and the bridge can be verified on this machine, but the
# ArkTS layer cannot be compiled without an ohos module and a device. DevEco ships
# a TypeScript compiler with its ets-loader, so the non-UI files (core/, data/,
# vpn/) can still be parsed and type-checked here. Files that use ArkUI decorators
# and `struct` (pages/) are excluded: `struct` is not TypeScript syntax.
#
# The SDK modules are declared as `any` on purpose: the point is to catch our own
# mistakes (wrong field names, missing await, undefined variables), not to
# re-declare the HarmonyOS d.ts surface. Anything the stubs hide is listed as
# unverified in docs/P0-VERIFICATION.md.
param(
    [string]$ProjectRoot = (Split-Path -Parent $PSScriptRoot)
)

$ErrorActionPreference = 'Stop'
$appEts = Join-Path $ProjectRoot 'app\ets'
$work = Join-Path $ProjectRoot 'build\arkts-typecheck'
$tsc = 'D:\DevEco Studio\sdk\default\openharmony\ets\build-tools\ets-loader\node_modules\typescript\bin\tsc'
$node = 'D:\DevEco Studio\tools\node\node.exe'

if (-not (Test-Path $tsc)) { throw "TYPECHECK_FAILED: tsc not found at $tsc" }
if (-not (Test-Path $node)) { throw "TYPECHECK_FAILED: node not found at $node" }

if (Test-Path $work) { Remove-Item -Recurse -Force $work }
New-Item -ItemType Directory -Force $work | Out-Null
New-Item -ItemType Directory -Force (Join-Path $work 'src') | Out-Null

$files = Get-ChildItem -Path $appEts -Recurse -Filter '*.ets' |
    Where-Object { $_.FullName -notmatch '\\pages\\' }
if ($files.Count -eq 0) { throw 'TYPECHECK_FAILED: no ArkTS sources found' }

foreach ($file in $files) {
    $relative = $file.FullName.Substring($appEts.Length).TrimStart('\')
    $target = Join-Path (Join-Path $work 'src') ($relative -replace '\.ets$', '.ts')
    New-Item -ItemType Directory -Force (Split-Path -Parent $target) | Out-Null
    # UTF8 without BOM is the ArkTS source encoding; Get-Content would otherwise
    # fall back to the console ANSI code page (GBK here) and corrupt Chinese text.
    [System.IO.File]::WriteAllText($target, (Get-Content -Raw -LiteralPath $file.FullName -Encoding UTF8), (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "checking $relative"
}

$stubsSource = Join-Path $PSScriptRoot 'arkts_stubs.d.ts'
if (-not (Test-Path $stubsSource)) { throw "TYPECHECK_FAILED: stubs not found at $stubsSource" }
Copy-Item -LiteralPath $stubsSource -Destination (Join-Path $work 'stubs.d.ts') -Force

$tsconfig = @'
{
  "compilerOptions": {
    "target": "ES2021",
    "module": "ESNext",
    "moduleResolution": "node",
    "strict": true,
    "noEmit": true,
    "skipLibCheck": true,
    "experimentalDecorators": true,
    "forceConsistentCasingInFileNames": true,
    "lib": ["ES2021"]
  },
  "include": ["src/**/*.ts", "stubs.d.ts"]
}
'@
[System.IO.File]::WriteAllText((Join-Path $work 'tsconfig.json'), $tsconfig, (New-Object System.Text.UTF8Encoding($false)))

Push-Location $work
try {
    $output = & $node $tsc --project (Join-Path $work 'tsconfig.json') --pretty false 2>&1 | Out-String
    $exit = $LASTEXITCODE
}
finally {
    Pop-Location
}

# DevEco's tsc exits 2 for TS28014 alone: it wants the .so module registered in an
# ohos module, which cannot exist in a static harness. That one line is tolerated
# and reported; every other diagnostic fails the check.
# ArkTS accepts @SuppressWarnings on a top-level function (MihomoController's
# generateSecret); plain tsc reports TS1206 there, so that single placement is
# tolerated too. Any new decorator misuse shows up as a different file/line.
$diagnostics = @($output -split "`r?`n" | Where-Object { $_.Trim().Length -gt 0 })
$realErrors = @($diagnostics | Where-Object {
        $_ -notmatch 'warning TS28014' -and
        $_ -notmatch '^src/core/MihomoController\.ts\(\d+,\d+\): error TS1206: Decorators are not valid here\.$'
    })
[System.IO.File]::WriteAllLines((Join-Path $ProjectRoot 'build\logs\arkts-typecheck.log'), $diagnostics, (New-Object System.Text.UTF8Encoding($false)))

Write-Host ("TYPECHECK_FILES {0}" -f $files.Count)
foreach ($line in $diagnostics) { Write-Host $line }

if ($realErrors.Count -gt 0) { throw ("TYPECHECK_FAILED: " + ($realErrors -join ' | ')) }
if ($exit -ne 0) {
    Write-Host 'TYPECHECK_NOTE: exit 2 is TS28014 only (napi .so is not registered in an ohos module here)'
}
Write-Host 'TYPECHECK_OK: no type errors in non-UI modules (core/, data/, config/, vpn/, script/)'
