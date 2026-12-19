# Official OpenHarmony Go fork: general-dynamic TLS supports dlopen on OHOS musl.
param()
$ErrorActionPreference = 'Stop'
$portRoot = Split-Path -Parent $PSScriptRoot
$source = Join-Path $portRoot '.tools/go-ohos-src'
$revision = '302a5306b6fad2f47196360b82561d1db1f954cf'
$upstream = 'https://gitcode.com/openharmony-sig/ohos_golang_go.git'
if (-not (Test-Path -LiteralPath (Join-Path $source '.git'))) {
    New-Item -ItemType Directory -Force -Path $source | Out-Null
    & git -C $source init --quiet
    if ($LASTEXITCODE -ne 0) { throw 'Go source git init failed' }
    & git -C $source remote add origin $upstream
    & git -C $source fetch --depth 1 origin $revision
    if ($LASTEXITCODE -ne 0) { throw 'Pinned OpenHarmony Go source fetch failed' }
    & git -C $source checkout --detach $revision
    if ($LASTEXITCODE -ne 0) { throw 'Pinned OpenHarmony Go checkout failed' }
}
$head = (& git -C $source rev-parse HEAD | Out-String).Trim()
if ($head -ne $revision) { throw "OpenHarmony Go revision drift: $head" }
$dirty = & git -C $source status --porcelain --untracked-files=no
if ($dirty) { throw 'OpenHarmony Go source has local changes; refusing an unpinned toolchain' }
$go = Join-Path $source 'bin/go.exe'
if (-not (Test-Path -LiteralPath $go)) {
    $bootstrap = Join-Path $portRoot '.tools/go'
    if (-not (Test-Path -LiteralPath (Join-Path $bootstrap 'bin/go.exe'))) {
        throw 'Install pinned bootstrap Go 1.23.11 under mihomo/.tools/go first'
    }
    $saved = @{}
    $values = @{ GOROOT_BOOTSTRAP=$bootstrap; GOROOT=''; GOCACHE=(Join-Path $portRoot '.tools/gocache-ohos-bootstrap');
        GOOS='windows'; GOARCH='amd64'; CGO_ENABLED='0'; GOBUILDEXIT='1';
        TEMP=(Join-Path $portRoot '.tools/tmp'); TMP=(Join-Path $portRoot '.tools/tmp') }
    foreach ($key in $values.Keys) {
        $saved[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
        [Environment]::SetEnvironmentVariable($key, $values[$key], 'Process')
    }
    try {
        Push-Location (Join-Path $source 'src')
        try {
            & cmd.exe /d /c make.bat
            if ($LASTEXITCODE -ne 0) { throw 'OpenHarmony Go bootstrap failed' }
        } finally { Pop-Location }
    } finally {
        foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key], 'Process') }
    }
}
Write-Output "GO_OHOS_READY revision=$head"
