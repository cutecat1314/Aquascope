param(
  [ValidateSet("Host", "ProbeHap", "CoreCross", "FullHap")]
  [string]$Mode = "Host",
  [string]$SdkRoot = $env:DEVECO_SDK_HOME,
  [string]$BuildDir = "build/native-host",
  [string]$ProbeProject = "test/native_probe/ohos",
  [ValidateSet("Debug", "Release")][string]$Configuration = "Debug"
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot
. (Join-Path $PSScriptRoot 'hvigor_retry.ps1')

function Resolve-SdkRoot {
  if ($SdkRoot) { return $SdkRoot }
  $local = Join-Path $repoRoot "ohos/local.properties"
  if (Test-Path $local) {
    $line = Select-String -Path $local -Pattern '^hwsdk.dir=(.+)$' | Select-Object -First 1
    if ($line) { return $line.Matches[0].Groups[1].Value.Replace('\\', '\') }
  }
  throw "Set DEVECO_SDK_HOME or pass -SdkRoot."
}

function Resolve-Tool([string]$Name, [string[]]$Candidates) {
  $command = Get-Command $Name -ErrorAction SilentlyContinue
  if ($command) { return $command.Source }
  foreach ($candidate in $Candidates) {
    if ($candidate -and (Test-Path $candidate)) { return $candidate }
  }
  throw "Required tool '$Name' was not found."
}

function Invoke-Hvigor([string]$Node, [string]$Hvigor, [string[]]$Arguments, [string]$Root) {
  # The lock/retry policy itself lives in tool/hvigor_retry.ps1 so
  # tool/test_hvigor_retry.ps1 can prove it with injected runners.
  # hvigor prints compiler warnings on stderr. Windows PowerShell turns any
  # native stderr line into a terminating error while ErrorActionPreference is
  # Stop, which aborts a build that actually succeeded. Judge by exit code only.
  $previous = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $run = {
      param([int]$Attempt)
      $lines = @(& $Node $Hvigor @Arguments 2>&1 | ForEach-Object { "$_" })
      return @{ ExitCode = $LASTEXITCODE; Lines = $lines }
    }.GetNewClosure()
    Invoke-HvigorWithRetry -Run $run -Root $Root -Clear { Clear-HvigorTemp -Root $Root }
  } finally {
    $ErrorActionPreference = $previous
  }
}

function Clear-HvigorTemp([string]$Root) {
  # Only the intermediate temp directories are disposable; the rest of the
  # build tree is reused to keep incremental builds fast.
  $intermediates = Join-Path $Root 'ohos/entry/build/default/intermediates'
  if (-not (Test-Path -LiteralPath $intermediates)) { return }
  $directories = @(Get-ChildItem -LiteralPath $intermediates -Directory -Recurse -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -eq 'temp' })
  foreach ($directory in $directories) {
    try {
      Remove-Item -LiteralPath $directory.FullName -Recurse -Force -ErrorAction Stop
    } catch {
      Write-Warning ("HVIGOR_TEMP_CLEANUP_FAILED: {0} ({1})" -f $directory.FullName, $_.Exception.Message)
    }
  }
}

switch ($Mode) {
  "FullHap" {
    $sdk = Resolve-SdkRoot
    $env:DEVECO_SDK_HOME = $sdk
    $cxxRuntime = Join-Path $sdk 'default/openharmony/native/llvm/lib/aarch64-linux-ohos/libc++_shared.so'
    if (Test-Path -LiteralPath $cxxRuntime) {
      $libsDir = Join-Path $repoRoot 'ohos/entry/libs/arm64-v8a'
      New-Item -ItemType Directory -Path $libsDir -Force | Out-Null
      Copy-Item -LiteralPath $cxxRuntime -Destination (Join-Path $libsDir 'libc++_shared.so') -Force
    }
    $studio = Split-Path -Parent $sdk
    if (-not $env:JAVA_HOME) { $env:JAVA_HOME = Join-Path $studio 'jbr' }
    $bundledNode = Join-Path $studio 'tools/node/node.exe'
    if (Test-Path -LiteralPath $bundledNode) { $node = $bundledNode }
    else { $node = Resolve-Tool 'node' @() }
    $hvigor = Resolve-Tool "hvigorw.js" @((Join-Path $studio 'tools/hvigor/bin/hvigorw.js'))
    $arguments = @('--mode', 'module', '-p', 'product=default')
    if ($Configuration -eq 'Release') { $arguments += @('-p', 'buildMode=release') }
    else { $arguments += @('-p', 'buildMode=debug') }
    $arguments += @('assembleHap', '--no-daemon')
    Push-Location (Join-Path $repoRoot 'ohos')
    try {
      Clear-HvigorTemp -Root $repoRoot
      Invoke-Hvigor $node $hvigor $arguments $repoRoot
    } finally { Pop-Location }
    $source = Join-Path $repoRoot 'ohos/entry/build/default/outputs/default/entry-default-signed.hap'
    if (-not (Test-Path -LiteralPath $source)) {
      $source = Join-Path $repoRoot 'ohos/entry/build/default/outputs/default/entry-default-unsigned.hap'
    }
    if (-not (Test-Path -LiteralPath $source)) { throw 'No HAP was produced' }
    $output = Join-Path $repoRoot "build/native-delivery/$Configuration"
    New-Item -ItemType Directory -Path $output -Force | Out-Null
    $hap = Join-Path $output (Split-Path -Leaf $source)
    Copy-Item -LiteralPath $source -Destination $hap -Force
    & (Join-Path $PSScriptRoot 'check_hap_contents.ps1') -Hap $hap -ExpectNativeOnly
    if ($LASTEXITCODE -ne 0) { throw 'Native-only package check failed' }
    Write-Output "Native HAP: $hap"
  }
  "Host" {
    $cmake = Resolve-Tool "cmake" @("C:\msys64\ucrt64\bin\cmake.exe")
    $ctest = Resolve-Tool "ctest" @("C:\msys64\ucrt64\bin\ctest.exe")
    $ninja = Resolve-Tool "ninja" @("C:\msys64\ucrt64\bin\ninja.exe")
    $env:PATH = "$(Split-Path $cmake -Parent);$(Split-Path $ninja -Parent);$env:PATH"
    if (Test-Path "C:\msys64\ucrt64\bin\libcrypto-3-x64.dll") {
      $env:PATH = "C:\msys64\ucrt64\bin;$env:PATH"
    }
    & $cmake -S native-backend -B $BuildDir -G Ninja -DCMAKE_BUILD_TYPE=Debug
    if ($LASTEXITCODE -ne 0) { throw "cmake configure failed" }
    & $cmake --build $BuildDir
    if ($LASTEXITCODE -ne 0) { throw "cmake build failed" }
    & $ctest --test-dir $BuildDir --output-on-failure --output-junit regression.xml
    if ($LASTEXITCODE -ne 0) { throw "ctest failed" }
  }
  "ProbeHap" {
    $sdk = Resolve-SdkRoot
    $env:DEVECO_SDK_HOME = $sdk
    $studio = Split-Path -Parent $sdk
    if (-not $env:JAVA_HOME) { $env:JAVA_HOME = Join-Path $studio 'jbr' }
    $node = Resolve-Tool "node" @((Join-Path $studio 'tools/node/node.exe'))
    $hvigor = Resolve-Tool "hvigorw.js" @((Join-Path $studio 'tools/hvigor/bin/hvigorw.js'))
    Push-Location $ProbeProject
    try {
      Invoke-Hvigor $node $hvigor @('--mode', 'module', '-p', 'product=default', 'assembleHap', '--no-daemon') $repoRoot
    } finally {
      Pop-Location
    }
    $hap = Join-Path $ProbeProject "entry/build/default/outputs/default/entry-default-unsigned.hap"
    if (-not (Test-Path $hap)) { throw "probe HAP not produced: $hap" }
    Write-Output "Probe HAP: $hap"
  }
  "CoreCross" {
    $sdk = Resolve-SdkRoot
    $ndk = Join-Path $sdk "default/openharmony/native"
    $cmake = Resolve-Tool "cmake" @((Join-Path $ndk "build-tools/cmake/bin/cmake.exe"),
      "C:\msys64\ucrt64\bin\cmake.exe")
    $ninja = Resolve-Tool "ninja" @((Join-Path $ndk "build-tools/cmake/bin/ninja.exe"),
      "C:\msys64\ucrt64\bin\ninja.exe")
    $env:PATH = "$(Split-Path $cmake -Parent);$(Split-Path $ninja -Parent);$env:PATH"
    $crossBuild = "build/native-ohos"
    & $cmake -S native-backend -B $crossBuild -G Ninja `
      -DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/ohos.toolchain.cmake" `
      -DOHOS_ARCH=arm64-v8a -DAQUASCOPE_CROSS_OHOS=ON -DAQUASCOPE_BUILD_QUICKJS=ON -DBUILD_TESTING=OFF `
      -DCMAKE_BUILD_TYPE=Release
    if ($LASTEXITCODE -ne 0) { throw "OHOS cross configure failed" }
    & $cmake --build $crossBuild
    if ($LASTEXITCODE -ne 0) { throw "OHOS cross build failed" }
    Write-Output "OHOS cross core: $crossBuild/libaquascope_core.a"
  }
}

exit 0
