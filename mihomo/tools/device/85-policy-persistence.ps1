# P1: the node selected in a select group must survive a kernel restart.
#
# The chain under test (nothing here rewrites the P0 template):
#   1. DevMihomoEntry `dev-config` writes a two-node config to the kernel home
#      (filesDir and applicationContext.filesDir, hilog names both).
#   2. Restarting the kernel loads that persisted config instead of the packaged
#      default: GET /proxies/PROXY lists node-a,node-b and starts at node-a.
#   3. DevMihomoEntry `select` issues PUT /proxies/PROXY {"name":"node-b"}.
#   4. Stop + start again; with profile.store-selected the kernel records the
#      choice in cache.db under its home and re-applies it (hub/executor
#      updateProfile -> cachefile SelectedMap), so PROXY.now stays node-b.
param(
    [string]$HdcPath = '',
    [string]$BundleName = 'com.aquascope.app',
    [string]$EvidenceDir = '',
    [int]$LocalPort = 19090
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. "$PSScriptRoot/lib.ps1"
$hdc = Resolve-Hdc -HdcPath $HdcPath
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root (Resolve-Path "$PSScriptRoot/../..").Path -Label 'p1-policy' }
New-Item -ItemType Directory -Force -Path $EvidenceDir | Out-Null
$targets = @()
if ($hdc) { $targets = Get-HdcTargets -Hdc $hdc }
$code = Assert-DevicePrerequisites -Item 'policy-persistence' -Dir $EvidenceDir -Hdc $hdc -Targets $targets -BundleName $BundleName
if ($code -ne 0) { exit $code }
$homeDir = "/data/app/el2/100/base/$BundleName/haps/entry/files/mihomo"
$group = 'PROXY'
$facts = [ordered]@{
    devConfigApplied = $false
    kernelRestarted = $false
    nowAfterDevConfig = ''
    nowAfterSelect = ''
    nowAfterRestart = ''
    configHashBefore = ''
    configHashAfter = ''
    policyPersisted = $false
}

function Invoke-DevCommand {
    param([string]$Mode, [string]$Target = '')
    $arguments = @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', $Mode)
    if ($Target) { $arguments += @('--ps', 'target', $Target) }
    $result = Invoke-Hdc -Hdc $hdc -Arguments $arguments
    if (($result.Lines -join ' ') -notmatch 'start ability successfully') { throw ($result.Lines -join ' ') }
}

function Wait-KernelDown {
    param([string]$Credential, [int]$Seconds = 10)
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        Start-Sleep -Milliseconds 500
        $response = Invoke-Controller -Port $LocalPort -Path '/version' -Secret $Credential -TimeoutSec 1
    } while ($response.Ok -and (Get-Date) -lt $deadline)
    return (-not $response.Ok)
}

function Wait-FreshLine {
    param([string]$Pattern, [string]$Before, [int]$Seconds = 15)
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        Start-Sleep -Milliseconds 500
        $dump = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'hilog', '-x')
        $line = @($dump.Lines | Where-Object { $_ -match $Pattern } | Select-Object -Last 1) -join ''
        if ($line -and $line -ne $Before) { return $line }
    } while ((Get-Date) -lt $deadline)
    return ''
}

function Get-GroupState {
    param([string]$Credential)
    $response = Invoke-Controller -Port $LocalPort -Path "/proxies/$group" -Secret $Credential -TimeoutSec 3
    if (-not $response.Ok) { throw "GET /proxies/$group failed: $($response.Error)" }
    return (ConvertFrom-Json $response.Body)
}

function Wait-GroupNow {
    param([string]$Credential, [string]$Expected, [int]$Seconds = 10)
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        try { $state = Get-GroupState -Credential $Credential } catch { $state = $null }
        if ($state -ne $null -and $state.now -eq $Expected) { return $state }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    return $null
}

function Config-Hash {
    $text = Get-HdcFileText -Hdc $hdc -Path "$homeDir/config.min.yaml"
    if (-not $text) { throw 'saved configuration unreadable' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

try {
    # A leftover kernel from an earlier item would hide which config the restart
    # actually loaded, so every run starts from a force-stopped app.
    Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'force-stop', $BundleName) | Out-Null
    Start-Sleep -Seconds 1
    $ready = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
    if (-not $ready.Ready) { throw $ready.Reason }
    $credential = $ready.Secret
    Get-ForwardedPort -Hdc $hdc -LocalPort $LocalPort | Out-Null

    # 1. Persist the two-node config the kernel will reload.
    $beforeConfig = @(Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'hilog', '-x')).Lines | Where-Object { $_ -match 'mihomo-dev dev-config written=' } | Select-Object -Last 1
    $beforeConfig = @($beforeConfig) -join ''
    Invoke-DevCommand 'dev-config'
    $written = Wait-FreshLine -Pattern 'mihomo-dev dev-config written=' -Before $beforeConfig
    if (-not $written -or $written -notmatch 'store-selected=true ok=true') { throw "dev-config was not written: $written" }
    $facts.devConfigApplied = $true
    $facts.configHashBefore = Config-Hash
    Write-Output ("POLICY dev-config pass path={0}" -f (($written -split 'written=')[1] -split ' nodes=')[0])

    # 2. Restart so the extension loads the persisted config rather than the default.
    Invoke-DevCommand 'stop'
    if (-not (Wait-KernelDown -Credential $credential)) { throw 'explicit stop did not close the controller' }
    $ready = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
    if (-not $ready.Ready) { throw $ready.Reason }
    $state = Get-GroupState -Credential $credential
    $names = ($state.all -join ',')
    if ($names -ne 'node-a,node-b') { throw "persisted config not loaded (group all=$names)" }
    # The previous run intentionally left cache.db holding the node the user (or the last test)
    # selected. A kernel that starts on that cached node is proving the feature, not breaking
    # the test: accept either node as the starting point, then switch to the other one.
    if ($state.now -ne 'node-a' -and $state.now -ne 'node-b') { throw "select group has an unexpected node (now=$($state.now))" }
    $facts.nowAfterDevConfig = $state.now
    $facts.kernelRestarted = $true
    Write-Output ("POLICY persisted-config pass all={0} now={1}" -f $names, $state.now)

    # 3. Select the other node and prove the kernel accepted it.
    $target = if ($state.now -eq 'node-a') { 'node-b' } else { 'node-a' }
    $beforeSelect = @(Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'hilog', '-x')).Lines | Where-Object { $_ -match 'mihomo-dev select group=' } | Select-Object -Last 1
    $beforeSelect = @($beforeSelect) -join ''
    Invoke-DevCommand 'select' $target
    $selected = Wait-FreshLine -Pattern 'mihomo-dev select group=' -Before $beforeSelect
    if (-not $selected -or $selected -notmatch "target=$target now=$target ok=true") { throw "selection was not applied: $selected" }
    $after = Wait-GroupNow -Credential $credential -Expected $target
    if ($after -eq $null) { throw "PROXY.now did not become $target" }
    $facts.nowAfterSelect = $after.now
    Write-Output ("POLICY select pass now={0}" -f $target)

    # 4. Restart again: the choice must come back from cache.db, not from config order.
    Invoke-DevCommand 'stop'
    if (-not (Wait-KernelDown -Credential $credential)) { throw 'explicit stop before the persistence restart did not close the controller' }
    $ready = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
    if (-not $ready.Ready) { throw $ready.Reason }
    $restored = Wait-GroupNow -Credential $credential -Expected $target
    $facts.nowAfterRestart = if ($restored -eq $null) { 'not-restored' } else { $restored.now }
    $facts.policyPersisted = ($restored -ne $null)
    if (-not $facts.policyPersisted) { throw "selection did not survive the restart (now=$($facts.nowAfterRestart))" }
    $facts.configHashAfter = Config-Hash
    if ($facts.configHashBefore -cne $facts.configHashAfter) { throw 'saved configuration changed during the restart' }
    Write-Output ("POLICY persist pass now={0} after restart" -f $target)

    Write-EvidenceJson -Dir $EvidenceDir -Name 'policy-persistence.json' -Value $facts | Out-Null
    Write-ItemResult -Dir $EvidenceDir -Result (New-ItemResult -Item 'policy-persistence' -Status 'pass' -Evidence @((Join-Path $EvidenceDir 'policy-persistence.json'))) | Out-Null
} catch {
    Write-EvidenceJson -Dir $EvidenceDir -Name 'policy-persistence.json' -Value $facts | Out-Null
    Write-ItemResult -Dir $EvidenceDir -Result (New-ItemResult -Item 'policy-persistence' -Status 'fail' -Reason $_.Exception.Message -Evidence @($EvidenceDir)) | Out-Null
    throw
} finally {
    # Leave the device on the packaged template and a closed kernel.
    try { Invoke-DevCommand 'stop' } catch { }
    try { Invoke-DevCommand 'dev-config-clear' } catch { }
    Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort
}
