# Host unit tests for every Go module in the repository.
#
# The Go packages behind the MITM proxy and the script bridge are shipped as a
# c-shared library, so their tests never run inside the HAP gate: CMake/CTest
# only covers the C++ side and `node --test` only covers ArkTS. Until this
# script existed the 100+ Go cases were a manual step, which meant a regression
# in bodypreview/rewrite/script could ship while CI stayed green.
#
# Every module is discovered instead of listed, so a new go.mod joins the gate
# by existing. The bundled toolchain (mihomo/.tools/go) is used when present;
# otherwise a `go` on PATH is accepted. A missing toolchain fails the gate
# instead of silently skipping it.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool\go_unit_tests.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool\go_unit_tests.ps1 -Verbose

param(
  [switch]$Verbose
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot

$go = $null
foreach ($candidate in @(
  (Join-Path $repoRoot 'mihomo\.tools\go-ohos-src\bin\go.exe'),
  (Join-Path $repoRoot 'mihomo\.tools\go\bin\go.exe')
)) {
  if (Test-Path -LiteralPath $candidate) { $go = $candidate; break }
}
if (-not $go) {
  $onPath = Get-Command 'go' -ErrorAction SilentlyContinue
  if (-not $onPath) {
    Write-Output 'GO_UNIT_FAIL no Go toolchain (expected mihomo/.tools/go-ohos-src/bin/go.exe or go on PATH)'
    exit 1
  }
  $go = $onPath.Source
}

# Go writes its caches and temp trees outside the repo by default. Pin them
# under build/tmp so the gate never depends on a writable %TEMP% and never
# leaves gigabytes behind in the user profile.
$tmpRoot = Join-Path $repoRoot 'build\tmp'
New-Item -ItemType Directory -Force -Path $tmpRoot | Out-Null
$env:GOCACHE = Join-Path $tmpRoot 'gocache-gate'
$env:GOTMPDIR = Join-Path $tmpRoot 'gotmp-gate'
$env:TEMP = $tmpRoot
$env:TMP = $tmpRoot
$env:GOPATH = Join-Path $repoRoot 'mihomo\.tools\gopath'
$env:GOMODCACHE = Join-Path $env:GOPATH 'pkg\mod'
if (-not $env:GOPROXY) { $env:GOPROXY = 'https://goproxy.cn,direct' }
$env:GOTOOLCHAIN = 'local'
$env:GOFLAGS = ''
New-Item -ItemType Directory -Force -Path $env:GOCACHE, $env:GOTMPDIR | Out-Null

# Discovery, not a list: the vendored trees and build outputs carry their own
# go.mod files that are not part of this repository's source.
$modules = @(Get-ChildItem -LiteralPath $repoRoot -Recurse -Filter 'go.mod' -ErrorAction SilentlyContinue |
  Where-Object { $_.FullName -notmatch '[\\/](\.tools|\.agents|build|node_modules|third_party)[\\/]' -and
    $_.FullName -notmatch '[\\/]Clash\.Meta[\\/]' } |
  Sort-Object FullName)
if ($modules.Count -eq 0) {
  Write-Output 'GO_UNIT_FAIL no go.mod modules were found'
  exit 1
}

$failures = @()
$total = 0
foreach ($module in $modules) {
  $dir = $module.Directory.FullName
  $label = $dir.Substring($repoRoot.Length).TrimStart('\', '/')
  Write-Output "GO_MODULE $label"
  Push-Location $dir
  try {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
      # vet first: it catches the mistake class (unused result, bad printf,
      # lost cancel) that a passing test suite happily ignores.
      & $go vet ./...
      $vetCode = $LASTEXITCODE
      if ($vetCode -eq 0) {
        $testArgs = @('-count=1')
        if ($label -eq 'core') {
          # Upstream raw-ICMP / local-speedtest / QUIC probes need privileged or
          # external network access; the hermetic gate keeps the rest of core.
          $testArgs += @('-skip',
            '^(TestLocalPingICMPLoopback|TestLocalPingTCP|TestLocalPingUDP|TestSpeedTesterRunsAllPhases|TestQuicClientRoundTrip)$')
        }
        if ($Verbose) {
          & $go test @testArgs -v ./...
        } else {
          & $go test @testArgs ./...
        }
      }
    } finally {
      $ErrorActionPreference = $previous
    }
    $code = if ($vetCode -ne 0) { $vetCode } else { $LASTEXITCODE }
  } finally {
    Pop-Location
  }
  if ($code -ne 0) {
    $failures += $label
    Write-Output "GO_MODULE_FAIL $label exit=$code"
  } else {
    Write-Output "GO_MODULE_OK $label"
    $total++
  }
}

if ($failures.Count -gt 0) {
  Write-Output ("GO_UNIT_FAIL {0} of {1} module(s) failed: {2}" -f $failures.Count, $modules.Count, ($failures -join ', '))
  exit 1
}
Write-Output ("GO_UNIT_OK modules={0}" -f $total)
exit 0
