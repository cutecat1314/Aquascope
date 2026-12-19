# Build the NAPI bridge (libmihomo_napi.so) for HarmonyOS arm64.
#
# The bridge deliberately does not link against the kernel: it dlopen()s
# libmihomo.so at runtime so a kernel rebuild never needs the bridge relinked,
# and a missing/failed kernel produces a readable ArkTS error instead of a
# loader crash.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/build_napi.ps1
#
param(
    [string]$SdkRoot = $env:DEVECO_SDK_HOME,
    [string]$OutDir = ""
)

$ErrorActionPreference = 'Stop'
$portRoot = Split-Path $PSScriptRoot -Parent          # ...\Aquascope\mihomo
$repoRoot = Split-Path $portRoot -Parent              # ...\Aquascope
if (-not $OutDir) { $OutDir = Join-Path $portRoot 'build\arm64' }

function Fail([string]$Message) { throw "BUILD_NAPI_FAILED: $Message" }

if (-not $SdkRoot) { Fail 'DEVECO_SDK_HOME is empty; pass -SdkRoot or set the variable' }
$ndk = Join-Path $SdkRoot 'default\openharmony\native'
if ($ndk -match ' ') {
    # Same space-free junction trick as core/build_so.ps1.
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
$output = Join-Path $OutDir 'libmihomo_napi.so'
$source = Join-Path $portRoot 'bridge\napi\mihomo_bridge.cpp'

$clangArgs = @(
    '--target=aarch64-linux-ohos',
    "--sysroot=$sysroot",
    '-std=c++17', '-O2', '-fPIC', '-shared',
    '-fvisibility=hidden',
    # The bridge is C++ and calls into the shared C++ runtime. Without -lc++_shared
    # the artifact links with an undefined operator delete (_ZdlPv); the device then
    # refuses to relocate it:
    #   MUSL-LDSO: relocating failed: symbol not found. s=_ZdlPv
    # and every NAPI call fails with "export objects of native so is undefined".
    '-stdlib=libc++',
    '-lc++_shared',
    # NAPI functions live in the ArkTS runtime, not in libc. Without this the
    # device reports: relocating failed: symbol not found. s=napi_module_register
    '-lace_napi.z',
    "-I$napiInclude",
    '-D', 'NODE_GYP_MODULE_NAME=mihomo_napi',
    $source,
    '-o', $output,
    '-ldl'
)

Write-Host "NAPI clang=$clang"
Write-Host "NAPI source=$source"
& $clang @clangArgs
if ($LASTEXITCODE -ne 0) { Fail "clang exited $LASTEXITCODE" }

$info = Get-Item $output
$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $output).Hash.ToLower()
Write-Host ("NAPI artifact {0} bytes={1} sha256={2}" -f $info.Name, $info.Length, $hash)

$header = & $readelf --file-header $output | Out-String
if ($header -notmatch 'AArch64') { Fail 'artifact is not AArch64' }
# NAPI_MODULE registers the module from a load-time constructor, so the right
# signature is: napi_module_register is an *imported* symbol and the ELF carries
# an .init_array entry that runs it. Exporting InitModule is not how OHOS loads a
# native module, so assert the real mechanism instead.
$failures = New-Object System.Collections.Generic.List[string]
$undefined = & $nm -D --undefined-only $output | Out-String
if ($undefined -match '(?m)\snapi_module_register\s*$') { Write-Host 'ok imports napi_module_register' }
else { $failures.Add('napi_module_register import'); Write-Host 'FAIL: napi_module_register is not imported' }

$sections = & $readelf --sections $output | Out-String
if ($sections -match '\.init_array') { Write-Host 'ok has .init_array (module registration constructor)' }
else { $failures.Add('.init_array'); Write-Host 'FAIL: no .init_array, the module would never register' }

# The bridge must reach the kernel through dlopen, never through a link-time dependency.
$dynamic = & $readelf --dynamic $output | Out-String
if ($dynamic -match 'libmihomo') { $failures.Add('linked against libmihomo'); Write-Host 'FAIL: bridge links libmihomo instead of dlopen' }
else { Write-Host 'ok does not link libmihomo (runtime dlopen)' }
$needed = [regex]::Matches($dynamic, 'NEEDED.*?\[(.*?)\]') | ForEach-Object { $_.Groups[1].Value }
Write-Host ("INFO needed libraries: {0}" -f (($needed | Sort-Object -Unique) -join ', '))
# The device loader only supplies libc and libc++_shared: anything else has to be
# an explicit, reviewed dependency.
if (($needed | Sort-Object -Unique) -contains 'libc++_shared.so') { Write-Host 'ok depends on libc++_shared.so (C++ runtime)' }
else { $failures.Add('libc++_shared dependency'); Write-Host 'FAIL: libc++_shared.so is not a NEEDED entry; operator delete would be unresolved' }
if (($needed | Sort-Object -Unique) -contains 'libace_napi.z.so') { Write-Host 'ok depends on libace_napi.z.so (NAPI runtime)' }
else { $failures.Add('libace_napi.z dependency'); Write-Host 'FAIL: libace_napi.z.so is not a NEEDED entry; napi_module_register would be unresolved' }

if ($failures.Count -gt 0) { Fail ("bridge verification failed: " + ($failures -join ', ')) }
Write-Host "BUILD_NAPI_OK bytes=$($info.Length) sha256=$hash"
