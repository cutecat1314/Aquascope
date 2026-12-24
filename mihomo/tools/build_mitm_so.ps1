# Build the Aquascope MITM proxy as an arm64 c-shared library for HarmonyOS.
#
# The proxy is a standalone Go module (mihomo/mitm, module aquascope/mitm). It
# deliberately does not import or link the mihomo kernel: the kernel talks to it
# through the HTTP proxy protocol on loopback.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/build_mitm_so.ps1
#   powershell ... -File mihomo/tools/build_mitm_so.ps1 -Release
#
# Every run prints the artifact size and hash and verifies the ELF machine type
# plus the exported mitm_* C symbols.
param(
    [string]$SdkRoot = $env:DEVECO_SDK_HOME,
    [string]$OutDir = "",
    [switch]$Release,
    [switch]$SkipVerify
)

$ErrorActionPreference = 'Stop'
$portRoot = Split-Path $PSScriptRoot -Parent          # ...\Aquascope\mihomo
$repoRoot = Split-Path $portRoot -Parent              # ...\Aquascope
$flavor = if ($Release) { 'release' } else { 'debug' }
if (-not $OutDir) { $OutDir = Join-Path $portRoot ("build\arm64\mitm\" + $flavor) }

function Fail([string]$Message) { throw "BUILD_MITM_SO_FAILED: $Message" }

& (Join-Path $portRoot 'tools/prepare_go_ohos.ps1')
$goExe = Join-Path $portRoot '.tools\go-ohos-src\bin\go.exe'
if (-not (Test-Path $goExe)) { Fail "Go toolchain missing at $goExe" }

if (-not $SdkRoot) { Fail 'DEVECO_SDK_HOME is empty; pass -SdkRoot or set the variable' }
$ndk = Join-Path $SdkRoot 'default\openharmony\native'
if ($ndk -match ' ') {
    $link = Join-Path $portRoot '.tools\ndk'
    if (-not (Test-Path $link)) { New-Item -ItemType Junction -Path $link -Target $ndk | Out-Null }
    Write-Host "BUILD ndk junction $link -> $ndk"
    $ndk = $link
}

$clang = Join-Path $ndk 'llvm\bin\clang.exe'
$sysroot = Join-Path $ndk 'sysroot'
$readelf = Join-Path $ndk 'llvm\bin\llvm-readelf.exe'
$nm = Join-Path $ndk 'llvm\bin\llvm-nm.exe'
foreach ($path in @($clang, $sysroot, $readelf, $nm)) {
    if (-not (Test-Path $path)) { Fail "NDK component missing: $path" }
}

$target = 'aarch64-linux-ohos'
$tmpRoot = Join-Path $portRoot '.tools\tmp'
New-Item -ItemType Directory -Force $tmpRoot | Out-Null

$env:GOROOT = Join-Path $portRoot '.tools\go-ohos-src'
$env:GOPATH = Join-Path $portRoot '.tools\gopath'
$env:GOMODCACHE = Join-Path $env:GOPATH 'pkg\mod'
$env:GOCACHE = Join-Path $portRoot '.tools\gocache-ohos'
$env:GOPROXY = if ($env:GOPROXY) { $env:GOPROXY } else { 'https://goproxy.cn,direct' }
$env:GOTOOLCHAIN = 'local'
$env:GOFLAGS = ''
$env:GOTMPDIR = $tmpRoot
$env:TEMP = $tmpRoot
$env:TMP = $tmpRoot
$env:PATH = "$env:GOROOT\bin;$($env:PATH)"

# General-dynamic TLS comes from the openharmony GOOS; stock linux/arm64
# c-shared uses initial-exec TLS, which OHOS rejects during dlopen.
$env:GOOS = 'openharmony'
$env:GOARCH = 'arm64'
$env:CGO_ENABLED = '1'
$env:CC = $clang
$env:CGO_CFLAGS = "-target $target --sysroot $sysroot -O2"
$env:CGO_LDFLAGS = "-target $target --sysroot $sysroot"
$env:AR = Join-Path $ndk 'llvm\bin\llvm-ar.exe'

New-Item -ItemType Directory -Force $OutDir | Out-Null
$output = Join-Path $OutDir 'libmihomo_mitm.so'
$workDir = Join-Path $portRoot 'mitm'

$ldflags = "-w -buildid="
if ($Release) { $ldflags = "-w -s -buildid=" }

Push-Location $workDir
$sw = [System.Diagnostics.Stopwatch]::StartNew()
try {
    Write-Host "MITM mode=$flavor target=$target"
    Write-Host "MITM clang=$clang"
    Write-Host "MITM go=$(& $goExe version)"
    & $goExe build -buildvcs=false -trimpath -buildmode=c-shared -ldflags $ldflags -o $output .
    $exit = $LASTEXITCODE
} finally {
    Pop-Location
}
$elapsed = $sw.Elapsed
if ($exit -ne 0) { Fail "go build exited $exit" }
if (-not (Test-Path $output)) { Fail 'go build produced no artifact' }

$info = Get-Item $output
$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $output).Hash.ToLower()
Write-Host ("ARTIFACT {0} bytes={1} sha256={2} buildSeconds={3:N1}" -f $info.Name, $info.Length, $hash, $elapsed.TotalSeconds)
if (Test-Path (Join-Path $OutDir 'libmihomo_mitm.h')) { Write-Host 'ARTIFACT libmihomo_mitm.h present' }

if ($SkipVerify) { Write-Host 'VERIFY skipped by request'; exit 0 }

$machine = (& $readelf -h $output | Select-String 'Machine:').Line.Trim()
if ($machine -notmatch 'AArch64') { Fail "wrong machine: $machine" }
$required = @(
    'mitm_start', 'mitm_stop', 'mitm_status_json', 'mitm_recent_json',
    'mitm_ca_path', 'mitm_ensure_ca', 'mitm_clean_bodies', 'mitm_body_preview_json',
    'mitm_last_error', 'mitm_free_string'
)
$exports = (& $nm -D $output | Out-String)
$missing = @($required | Where-Object { $exports -notmatch ('(?m)\s' + [regex]::Escape($_) + '\s*$') })
if ($missing.Count -gt 0) { Fail "missing exports: $($missing -join ', ')" }
$dynamic = (& $readelf -d $output | Out-String)
if ($dynamic -match 'libmihomo\.so') { Fail 'MITM proxy links the kernel; it must stay standalone' }
Write-Host "ARTIFACT $($info.Name) machine=arm64 exports=$($required -join ',')"
Write-Host "BUILD_MITM_SO_OK mode=$flavor bytes=$($info.Length) sha256=$hash"
