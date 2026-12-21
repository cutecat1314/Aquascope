# Build the mihomo kernel as an arm64 c-shared library for HarmonyOS.
#
# Reproducible by contract: the versions, tags, compiler and flags are pinned in
# core/VERSIONS.lock and never derived from the environment beyond the SDK root.
# Every run prints the exact command line, the artifact size and hash, and then
# verifies the ELF machine type plus the exported bridge symbols.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File core/build_so.ps1
#   powershell ... -File core/build_so.ps1 -Release      # strip debug info
#
param(
    [string]$SdkRoot = $env:DEVECO_SDK_HOME,
    [string]$OutDir = "",
    [switch]$Release,
    [switch]$SkipVerify
)
$ExplicitOutDir = [bool]$OutDir

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
# One output directory per flavour so a debug and a release kernel can coexist.
if (-not $OutDir) { $OutDir = Join-Path $repoRoot 'build\arm64' } # refined below once flavour is known

function Fail([string]$Message) { throw "BUILD_SO_FAILED: $Message" }

# --- toolchain ---------------------------------------------------------------
& (Join-Path $repoRoot 'tools/prepare_go_ohos.ps1')
$goExe = Join-Path $repoRoot '.tools\go-ohos-src\bin\go.exe'
if (-not (Test-Path $goExe)) { Fail "Go toolchain missing at $goExe (see docs/BUILD.md)" }

if (-not $SdkRoot) { Fail 'DEVECO_SDK_HOME is empty; pass -SdkRoot or set the variable' }
$ndk = Join-Path $SdkRoot 'default\openharmony\native'

# Go splits CC on spaces, and the DevEco SDK lives under "...\DevEco Studio\...".
# Expose the same directory once through a junction whose path has no spaces.
if ($ndk -match ' ') {
    $link = Join-Path $repoRoot '.tools\ndk'
    if (-not (Test-Path $link)) {
        New-Item -ItemType Junction -Path $link -Target $ndk | Out-Null
    }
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

# --- pinned build inputs -----------------------------------------------------
$kernelVersion = 'v1.19.35'
$buildTime = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
$tags = 'with_gvisor'

if ($Release) {
    # -s strips the symbol table; only safe once the exported C symbols below are
    # verified, which the check at the end of this script does on every run.
    $ldflags = "-w -s -buildid= -X github.com/metacubex/mihomo/constant.Version=$kernelVersion -X github.com/metacubex/mihomo/constant.BuildTime=$buildTime"
    $flavor = 'release'
} else {
    # Debug keeps the symbol table so addr2line can resolve panic stacks.
    $ldflags = "-w -buildid= -X github.com/metacubex/mihomo/constant.Version=$kernelVersion -X github.com/metacubex/mihomo/constant.BuildTime=$buildTime"
    $flavor = 'debug'
}

$env:GOROOT = Join-Path $repoRoot '.tools\go-ohos-src'
$env:GOPATH = Join-Path $repoRoot '.tools\gopath'
$env:GOMODCACHE = Join-Path $env:GOPATH 'pkg\mod'
$env:GOCACHE = Join-Path $repoRoot '.tools\gocache-ohos'
$env:GOPROXY = if ($env:GOPROXY) { $env:GOPROXY } else { 'https://goproxy.cn,direct' }
$env:GOTOOLCHAIN = 'local'
$env:GOFLAGS = ''
# The default %TEMP% on this host is an unwritable 8.3 profile path, which makes
# both the Go work dir and clang's temp files fail. Pin temp into the repo so the
# build does not depend on the machine profile.
$tmpRoot = Join-Path $repoRoot '.tools\tmp'
New-Item -ItemType Directory -Force $tmpRoot | Out-Null
$env:GOTMPDIR = $tmpRoot
$env:TEMP = $tmpRoot
$env:TMP = $tmpRoot
$env:PATH = "$env:GOROOT\bin;$($env:PATH)"

# c-shared always needs CGO, and CGO needs the OHOS clang as the C compiler.
# The official fork's openharmony target selects general-dynamic TLS. Stock
# linux/arm64 c-shared uses initial-exec TLS, which OHOS rejects during dlopen.
$env:GOOS = 'openharmony'
$env:GOARCH = 'arm64'
$env:CGO_ENABLED = '1'
$env:CC = $clang
# Go vets cgo flags: "-target" and "--sysroot" are whitelisted, but only in their
# two-token form; "--target=x" and "--sysroot=x" are rejected as unsafe.
$env:CGO_CFLAGS = "-target $target --sysroot $sysroot -O2"
$env:CGO_LDFLAGS = "-target $target --sysroot $sysroot"
$env:AR = Join-Path $ndk 'llvm\bin\llvm-ar.exe'

if (-not $ExplicitOutDir) { $OutDir = Join-Path $repoRoot ("build\arm64\" + $flavor) }
New-Item -ItemType Directory -Force $OutDir | Out-Null
$output = Join-Path $OutDir 'libmihomo.so'

$workDir = Join-Path $repoRoot 'core\mihomo-bridge'
& $goExe -C $workDir mod download github.com/metacubex/gvisor
if ($LASTEXITCODE -ne 0) { Fail 'Pinned gVisor download failed' }
$overlay = & python (Join-Path $repoRoot 'tools/prepare_ohos_overlay.py') --module-cache $env:GOMODCACHE --output (Join-Path $repoRoot 'build/ohos-overlay')
if ($LASTEXITCODE -ne 0) { Fail 'OHOS compatibility overlay failed' }
Push-Location $workDir
$sw = [System.Diagnostics.Stopwatch]::StartNew()
try {
    Write-Host "BUILD mode=$flavor target=$target tags=$tags"
    Write-Host "BUILD clang=$clang"
    Write-Host "BUILD go=$(& $goExe version)"
    & $goExe build -overlay $overlay -buildvcs=false -trimpath -buildmode=c-shared `
        -tags $tags -ldflags $ldflags -o $output .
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

# The header go generates next to a c-shared library is needed by the NAPI bridge.
if (Test-Path (Join-Path $OutDir 'libmihomo.h')) { Write-Host 'ARTIFACT libmihomo.h present' }

# Script engine: built as its own shared object and packaged as an app-signed
# native library under ohos/entry/libs. HarmonyOS refuses to dlopen a .so copied
# into private storage or rawfile; the loader maps this packaged name directly.
# See docs/P4-SCRIPT-ENGINE-20261217.md §8.
$engineOutput = Join-Path $OutDir 'libmihomo_script.so'
Push-Location $workDir
try {
    $engineSw = [System.Diagnostics.Stopwatch]::StartNew()
    & $goExe build -overlay $overlay -buildvcs=false -trimpath -buildmode=c-shared `
        -tags $tags -ldflags $ldflags -o $engineOutput ./scriptengine
    $engineExit = $LASTEXITCODE
} finally {
    Pop-Location
}
if ($engineExit -ne 0) { Fail "script engine build exited $engineExit" }
if (-not (Test-Path $engineOutput)) { Fail 'script engine build produced no artifact' }
$engineInfo = Get-Item $engineOutput
$engineHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $engineOutput).Hash.ToLower()
Write-Host ("ARTIFACT {0} bytes={1} sha256={2} buildSeconds={3:N1}" -f $engineInfo.Name, $engineInfo.Length, $engineHash, $engineSw.Elapsed.TotalSeconds)

$machine = (& $readelf -h $engineOutput | Select-String 'Machine:').Line.Trim()
if ($machine -notmatch 'AArch64') { Fail "script engine has wrong machine: $machine" }
$engineSymbols = (& $nm -D $engineOutput | Select-String 'MihomoScriptExecJSON|MihomoScriptFreeString') | ForEach-Object { $_.Line.Trim() }
if ($engineSymbols.Count -lt 2) { Fail "script engine missing exports: $($engineSymbols -join '; ')" }
Write-Host "ARTIFACT $($engineInfo.Name) machine=arm64 exports=MihomoScriptExecJSON,MihomoScriptFreeString"

# Keep the HAP's bundled copy in step with the flavor that was just built.
# The HAP project is not always the child of this directory's parent: in the
# Aquascope workspace this port lives in `mihomo/` beside `ohos/`, so the
# entry is recognised by its `module.json5` rather than by one fixed layout.
$entryDir = ''
foreach ($candidate in @(
    (Join-Path (Split-Path $repoRoot -Parent) 'ohos\entry'),
    (Join-Path $repoRoot 'ohos\entry')
)) {
    if (Test-Path (Join-Path $candidate 'src\main\module.json5')) { $entryDir = $candidate; break }
}
if (-not $entryDir) { Fail "HAP entry not found beside $repoRoot (no ohos\entry\src\main\module.json5)" }
$enginePackage = Join-Path $entryDir 'libs\arm64-v8a\libmihomo_script.so'
New-Item -ItemType Directory -Force (Split-Path -Parent $enginePackage) | Out-Null
Copy-Item -LiteralPath $engineOutput -Destination $enginePackage -Force
Write-Host ("ARTIFACT packaged {0} bytes={1} sha256={2}" -f $enginePackage, $engineInfo.Length, $engineHash)

if ($SkipVerify) { Write-Host 'VERIFY skipped by request'; exit 0 }

& (Join-Path $repoRoot 'tools\verify_so.ps1') -SoPath $output -SdkRoot $SdkRoot -Release:$Release
if ($LASTEXITCODE -ne 0) { Fail 'artifact verification failed' }
Write-Host "BUILD_SO_OK mode=$flavor bytes=$($info.Length) sha256=$hash"
