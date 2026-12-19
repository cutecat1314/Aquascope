param()
$ErrorActionPreference = 'Stop'
$portRoot = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent $portRoot
$env:GOROOT = Join-Path $portRoot '.tools/go'
$env:GOPATH = Join-Path $portRoot '.tools/gopath'
$env:GOMODCACHE = Join-Path $env:GOPATH 'pkg/mod'
$env:GOCACHE = Join-Path $portRoot '.tools/gocache'
$env:GOTOOLCHAIN = 'local'
$env:GOOS = 'windows'; $env:GOARCH = 'amd64'; $env:CGO_ENABLED = '1'
$env:CC = 'C:/msys64/ucrt64/bin/gcc.exe'
$env:TEMP = Join-Path $portRoot '.tools/tmp'; $env:TMP = $env:TEMP
$env:PATH = "C:/msys64/ucrt64/bin;$env:PATH"
$output = Join-Path $portRoot 'build/bridge-host'
New-Item -ItemType Directory -Force -Path $output | Out-Null
$dll = Join-Path $output 'mihomo.dll'
& (Join-Path $env:GOROOT 'bin/go.exe') -C (Join-Path $portRoot 'core/mihomo-bridge') build -buildmode=c-shared -tags with_gvisor -o $dll .
if ($LASTEXITCODE -ne 0) { throw 'Host c-shared adapter build failed' }
& python (Join-Path $repo 'test/test_mihomo_bridge.py') $dll
if ($LASTEXITCODE -ne 0) { throw 'Host c-shared adapter lifecycle failed' }
