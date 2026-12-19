# Build the NAPI bridge for the MITM proxy (libmihomo_mitm_napi.so).
#
# Mirrors tools/build_napi.ps1: the bridge dlopen()s libmihomo_mitm.so at
# runtime, so a proxy rebuild never needs the bridge relinked and a missing
# library produces a readable ArkTS error instead of a loader crash.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/build_mitm_napi.ps1
param(
    [string]$SdkRoot = $env:DEVECO_SDK_HOME,
    [string]$OutDir = ""
)

$ErrorActionPreference = 'Stop'
$portRoot = Split-Path $PSScriptRoot -Parent          # ...\Aquascope\mihomo
if (-not $OutDir) { $OutDir = Join-Path $portRoot 'build\arm64\mitm' }

function Fail([string]$Message) { throw "BUILD_MITM_NAPI_FAILED: $Message" }

if (-not $SdkRoot) { Fail 'DEVECO_SDK_HOME is empty; pass -SdkRoot or set the variable' }
$ndk = Join-Path $SdkRoot 'default\openharmony\native'
if ($ndk -match ' ') {
    $link = Join-Path $portRoot '.tools\ndk'
    if (-not (Test-Path $link)) { New-Item -ItemType Junction -Path $link -Target $ndk | Out-Null }
    $ndk = $link
}

$clang = Join-Path $ndk 'llvm\bin\clang.exe'
$sysroot = Join-Path $ndk 'sysroot'
$napiInclude = Join-Path $ndk 'sysroot\usr\include'
$nm = Join-Path $ndk 'llvm\bin\llvm-nm.exe'
$readelf = Join-Path $ndk 'llvm\bin\llvm-readelf.exe'
foreach ($p in @($clang, $sysroot, (Join-Path $napiInclude 'napi\native_api.h'), $nm)) {
    if (-not (Test-Path $p)) { Fail "NDK component missing: $p" }
}

New-Item -ItemType Directory -Force $OutDir | Out-Null
$output = Join-Path $OutDir 'libmihomo_mitm_napi.so'
$source = Join-Path $portRoot 'mitm\napi\mitm_bridge.cpp'

$clangArgs = @(
    '--target=aarch64-linux-ohos',
    "--sysroot=$sysroot",
    '-std=c++17', '-O2', '-fPIC', '-shared',
    '-fvisibility=hidden',
    # Same reasoning as the kernel bridge: libc++_shared supplies operator
    # delete, libace_napi.z supplies napi_module_register on the device.
    '-stdlib=libc++',
    '-lc++_shared',
    '-lace_napi.z',
    "-I$napiInclude",
    '-D', 'NODE_GYP_MODULE_NAME=mihomo_mitm_napi',
    $source,
    '-o', $output,
    '-ldl'
)

Write-Host "MITM-NAPI clang=$clang"
Write-Host "MITM-NAPI source=$source"
& $clang @clangArgs
if ($LASTEXITCODE -ne 0) { Fail "clang exited $LASTEXITCODE" }

$info = Get-Item $output
$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $output).Hash.ToLower()
Write-Host ("MITM-NAPI artifact {0} bytes={1} sha256={2}" -f $info.Name, $info.Length, $hash)

$header = & $readelf --file-header $output | Out-String
if ($header -notmatch 'AArch64') { Fail 'artifact is not AArch64' }

$failures = New-Object System.Collections.Generic.List[string]
$undefined = & $nm -D --undefined-only $output | Out-String
if ($undefined -match '(?m)\snapi_module_register\s*$') { Write-Host 'ok imports napi_module_register' }
else { $failures.Add('napi_module_register import'); Write-Host 'FAIL: napi_module_register is not imported' }

$sections = & $readelf --sections $output | Out-String
if ($sections -match '\.init_array') { Write-Host 'ok has .init_array (module registration constructor)' }
else { $failures.Add('.init_array'); Write-Host 'FAIL: no .init_array, the module would never register' }

$dynamic = & $readelf --dynamic $output | Out-String
if ($dynamic -match 'libmihomo_mitm\.so') { $failures.Add('linked against libmihomo_mitm.so'); Write-Host 'FAIL: bridge links the proxy instead of dlopen' }
else { Write-Host 'ok does not link libmihomo_mitm (runtime dlopen)' }
$needed = [regex]::Matches($dynamic, 'NEEDED.*?\[(.*?)\]') | ForEach-Object { $_.Groups[1].Value }
Write-Host ("INFO needed libraries: {0}" -f (($needed | Sort-Object -Unique) -join ', '))
if (($needed | Sort-Object -Unique) -contains 'libc++_shared.so') { Write-Host 'ok depends on libc++_shared.so' }
else { $failures.Add('libc++_shared dependency'); Write-Host 'FAIL: libc++_shared.so missing' }
if (($needed | Sort-Object -Unique) -contains 'libace_napi.z.so') { Write-Host 'ok depends on libace_napi.z.so' }
else { $failures.Add('libace_napi.z dependency'); Write-Host 'FAIL: libace_napi.z.so missing' }

if ($failures.Count -gt 0) { Fail ("bridge verification failed: " + ($failures -join ', ')) }
Write-Host "BUILD_MITM_NAPI_OK bytes=$($info.Length) sha256=$hash"
