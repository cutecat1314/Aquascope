# Verify module `[Rule]` injection against the pinned kernel (mihomo v1.19.35).
#
# The merged document is produced by the ArkTS code itself (mihomo/app/ets/data,
# reached through mihomo/tools/module-rules-cli.cjs), so this gate exercises what
# the device runs. Evidence behind ModuleRules.ets / ModuleRuleSync.ets /
# ModuleRuleApply.ets:
#   * the merged document is accepted by the real kernel through `PUT /configs {path}`
#     (the device flow: candidate file inside the kernel home, promoted after 2xx);
#   * the injected rules appear in `/rules` in kernel spelling (SRC-IP -> SRC-IP-CIDR,
#     DEST-PORT -> DST-PORT, REJECT-TINYGIF -> REJECT), before MATCH, and the user's own
#     rules keep their order;
#   * a payload containing ": " and "#" survives as one YAML scalar;
#   * a disabled module contributes nothing, and a second sync without modules removes
#     exactly the module-owned lines;
#   * a module rule naming an unknown policy is answered with 400 and leaves the running
#     rules untouched - the reason the device promotes a candidate only after 2xx;
#   * a candidate path outside the kernel home is rejected (C.Path.IsSafePath), the
#     reason ConfigReload writes config.candidate.yaml inside <filesDir>/mihomo.
#   * a module `[DNS]` section is merged into the `dns:` mapping beside `[Rule]`, and
#     the running kernel really uses the added `nameserver-policy` entry: a local
#     stub DNS server (mihomo/tools/dns-stub.cjs) answers `/dns/query` for the policy
#     name once the module is applied, the baseline stub answers again after the
#     sync without modules removed the module lines. (`GET /configs` does not
#     expose the dns mapping - it returns general settings only.)
#   * a module `[Host]` section is merged into the top-level `hosts:` mapping and the
#     running kernel answers the mapped name from `hosts` before consulting any
#     nameserver (`dns/middleware.go` consults resolver.DefaultHosts first), which is
#     the per-query DNS rewrite of task item ③. A mapping the user already declared is
#     never overwritten; stripping the modules restores the nameserver answer.
#     The answer is read over real UDP against `dns.listen`, not `/dns/query`: the
#     controller endpoint goes straight to resolver.DefaultResolver and skips the
#     listener middleware chain where withHosts lives (mihomo/tools/dns-query.cjs).
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/verify-module-rules-host.ps1
#
# Requires: build\tmp\mcp-kernel\mihomo.exe, node, curl.
param(
    [int]$ControllerPort = 19096,
    [int]$DnsPort = 15353,
    [int]$KernelDnsPort = 15356,
    [string]$Secret = 'module-rules-host-secret',
    [switch]$KeepEvidence
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$kernelExe = Join-Path $root 'build\tmp\mcp-kernel\mihomo.exe'
if (-not (Test-Path $kernelExe)) {
    Write-Host "MODULE_RULES_HOST_FAIL kernel exe missing: $kernelExe"
    exit 1
}

$workDir = Join-Path $root 'build\tmp\module-rules'
$dataDir = Join-Path $workDir 'kernel-data'
if (Test-Path -LiteralPath $workDir) { Remove-Item -LiteralPath $workDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $dataDir | Out-Null

$problems = New-Object System.Collections.Generic.List[string]
$checks = 0
function Check {
    param([bool]$Condition, [string]$What, [string]$Detail = '')
    $script:checks++
    if ($Condition) {
        Write-Host ("ok   " + $What)
    } else {
        $problems.Add($What + ' ' + $Detail)
        Write-Host ("FAIL " + $What + ' ' + $Detail)
    }
}

function Invoke-Controller {
    param(
        [string]$Method = 'GET',
        [string]$Path,
        [string]$JsonBody = ''
    )
    $outFile = Join-Path $workDir ('resp-' + [guid]::NewGuid().ToString('N') + '.json')
    $curlArgs = @('-s', '-o', $outFile, '-w', '%{http_code}', '--max-time', '5', '-X', $Method,
        '-H', ('Authorization: Bearer ' + $Secret))
    if ($JsonBody) {
        $bodyFile = Join-Path $workDir ('body-' + [guid]::NewGuid().ToString('N') + '.json')
        [System.IO.File]::WriteAllText($bodyFile, $JsonBody, (New-Object System.Text.UTF8Encoding($false)))
        $curlArgs += @('-H', 'Content-Type: application/json', '--data-binary', ('@' + $bodyFile))
    }
    $curlArgs += ('http://127.0.0.1:' + $ControllerPort + $Path)
    $code = & curl.exe @curlArgs
    $text = ''
    if (Test-Path -LiteralPath $outFile) { $text = [System.IO.File]::ReadAllText($outFile) }
    return @{ Code = ("$code").Trim(); Body = $text }
}

function Get-Rules {
    for ($i = 0; $i -lt 10; $i++) {
        $response = Invoke-Controller -Method 'GET' -Path '/rules'
        if ($response.Code -eq '200') {
            return (ConvertFrom-Json -InputObject $response.Body).rules
        }
        Start-Sleep -Milliseconds 400
    }
    return $null
}

function Get-DnsAnswer {
    param([string]$Name)
    $response = Invoke-Controller -Method 'GET' -Path ('/dns/query?name=' + $Name + '&type=A')
    $data = @()
    try {
        $json = ConvertFrom-Json -InputObject $response.Body
        foreach ($answer in @($json.Answer)) {
            if ($null -ne $answer) { $data += [string]$answer.data }
        }
    } catch { }
    return @{ Code = $response.Code; Data = $data; Body = $response.Body }
}

function Get-HostsAnswer {
    param([string]$Name)
    Push-Location $root
    try {
        $json = & node 'mihomo/tools/dns-query.cjs' --port $KernelDnsPort --name $Name
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    return @{ Code = $code; Result = ($json | ConvertFrom-Json); Body = $json }
}

function Read-SharedText {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    try {
        $stream = [System.IO.FileStream]::new($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $reader = [System.IO.StreamReader]::new($stream)
            return $reader.ReadToEnd()
        } finally {
            $stream.Dispose()
        }
    } catch { return '' }
}

function New-PathJson {
    param([string]$Path)
    return (@{ path = $Path } | ConvertTo-Json -Depth 3 -Compress)
}

function Invoke-Merge {
    param([string[]]$Module = @(), [string[]]$ModuleOff = @(), [string]$Out, [string]$Base = '')
    $basePath = if ($Base) { $Base } else { $configPath }
    $cliArgs = @('mihomo/tools/module-rules-cli.cjs', '--base', $basePath, '--out', $Out)
    foreach ($item in $Module) { $cliArgs += @('--module', $item) }
    foreach ($item in $ModuleOff) { $cliArgs += @('--module-off', $item) }
    Push-Location $root
    try {
        $json = & node @cliArgs
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    return @{ Code = $code; Result = ($json | ConvertFrom-Json) }
}

function Find-Rule {
    param($Rules, [string]$Type, [string]$Payload)
    foreach ($rule in $Rules) {
        if ($rule.type -eq $Type -and $rule.payload -eq $Payload) { return $rule }
    }
    return $null
}

$baselineYaml = @"
external-controller: 127.0.0.1:$ControllerPort
secret: $Secret
mixed-port: 0
allow-lan: false
ipv6: false
mode: rule
log-level: info
dns:
  enable: true
  listen: 127.0.0.1:$KernelDnsPort
  nameserver:
    - 127.0.0.1:$DnsPort
  fallback-filter:
    geoip: false
hosts:
  pinned.module.test: 203.0.113.9
tun:
  enable: false
rules:
  - DOMAIN-SUFFIX,baseline-example.com,DIRECT
  - MATCH,DIRECT
"@

$moduleA = @"
#!name=HostModuleA
#!version=1.0.0
[Rule]
DOMAIN-SUFFIX,ads.example,REJECT-TINYGIF
SRC-IP,192.168.1.0/24,DIRECT
DEST-PORT,443,REJECT
DOMAIN-REGEX,^ad: x#y,REJECT
IP-CIDR,1.1.1.1/32,DIRECT,no-resolve
USER-AGENT,SomeBot,REJECT
"@

$moduleB = @"
#!name=HostModuleB
#!version=2.0.0
[Rule]
DOMAIN-SUFFIX,disabled.example,REJECT
"@

$moduleBad = @"
#!name=HostModuleBad
#!version=1.0.0
[Rule]
DOMAIN-SUFFIX,bad.example,NoSuchProxyGroup
"@

$dnsPolicyPort = $DnsPort + 1
$moduleDns = @"
#!name=HostModuleDns
#!version=1.0.0
[DNS]
nameserver-policy:
  "module-dns.test": 127.0.0.1:$dnsPolicyPort
"@

$moduleHost = @"
#!name=HostModuleHosts
#!version=1.0.0
[Host]
probe.module.test = 198.51.100.77
multi.module.test = 198.51.100.78, 198.51.100.79
pinned.module.test = 198.51.100.1
"@

$utf8 = New-Object System.Text.UTF8Encoding($false)
$configPath = Join-Path $workDir 'config.yaml'
[System.IO.File]::WriteAllText($configPath, $baselineYaml, $utf8)
$configHashBefore = (Get-FileHash -LiteralPath $configPath -Algorithm SHA256).Hash
$moduleAPath = Join-Path $workDir 'module-a.sgmodule'
$moduleBPath = Join-Path $workDir 'module-b.sgmodule'
$moduleBadPath = Join-Path $workDir 'module-bad.sgmodule'
$moduleDnsPath = Join-Path $workDir 'module-dns.sgmodule'
$moduleHostPath = Join-Path $workDir 'module-hosts.sgmodule'
[System.IO.File]::WriteAllText($moduleAPath, $moduleA, $utf8)
[System.IO.File]::WriteAllText($moduleBPath, $moduleB, $utf8)
[System.IO.File]::WriteAllText($moduleBadPath, $moduleBad, $utf8)
[System.IO.File]::WriteAllText($moduleDnsPath, $moduleDns, $utf8)
[System.IO.File]::WriteAllText($moduleHostPath, $moduleHost, $utf8)
$outsidePath = Join-Path $workDir 'outside.yaml'
[System.IO.File]::WriteAllText($outsidePath, $baselineYaml, $utf8)

$candidateA = Join-Path $dataDir 'config.candidate.yaml'
$candidateStrip = Join-Path $dataDir 'config.candidate.strip.yaml'
$candidateBad = Join-Path $dataDir 'config.candidate.bad.yaml'
$candidateDns = Join-Path $dataDir 'config.candidate.dns.yaml'
$candidateHosts = Join-Path $dataDir 'config.candidate.hosts.yaml'

$kernelProc = $null
$stubBaseline = $null
$stubPolicy = $null
try {
    $stubScript = Join-Path $root 'mihomo\tools\dns-stub.cjs'
    $stubBaseline = Start-Process -FilePath 'node' -ArgumentList @($stubScript, "$DnsPort", '10.0.0.1') `
        -RedirectStandardOutput (Join-Path $workDir 'dns-stub-baseline.log') `
        -RedirectStandardError (Join-Path $workDir 'dns-stub-baseline.err.log') `
        -WindowStyle Hidden -PassThru
    $stubPolicy = Start-Process -FilePath 'node' -ArgumentList @($stubScript, "$dnsPolicyPort", '10.0.0.2') `
        -RedirectStandardOutput (Join-Path $workDir 'dns-stub-policy.log') `
        -RedirectStandardError (Join-Path $workDir 'dns-stub-policy.err.log') `
        -WindowStyle Hidden -PassThru
    $stubsReady = $false
    for ($i = 0; $i -lt 20; $i++) {
        # The stubs hold their redirected stdout open, so the log must be opened shared.
        $logA = Read-SharedText (Join-Path $workDir 'dns-stub-baseline.log')
        $logB = Read-SharedText (Join-Path $workDir 'dns-stub-policy.log')
        if ($logA -match 'DNS_STUB_READY' -and $logB -match 'DNS_STUB_READY') { $stubsReady = $true; break }
        Start-Sleep -Milliseconds 250
    }
    if (-not $stubsReady) { throw 'DNS stub did not become ready (ports 15353/15354 may be in use)' }

    $kernelProc = Start-Process -FilePath $kernelExe -ArgumentList @('-d', $dataDir, '-f', $configPath) `
        -RedirectStandardOutput (Join-Path $workDir 'kernel.log') `
        -RedirectStandardError (Join-Path $workDir 'kernel.err.log') `
        -WindowStyle Hidden -PassThru
    if (-not $kernelProc) { throw 'kernel start failed' }

    $ready = $false
    for ($i = 0; $i -lt 40; $i++) {
        $version = Invoke-Controller -Method 'GET' -Path '/version'
        if ($version.Code -eq '200') { $ready = $true; break }
        Start-Sleep -Milliseconds 500
    }
    Check -Condition $ready -What 'controller becomes ready with the baseline config'
    if ($ready) {
        $versionBody = (Invoke-Controller -Method 'GET' -Path '/version').Body
        Check -Condition ($versionBody -match '1\.19\.35') -What 'the kernel reports the pinned version' -Detail $versionBody
    }

    $baselineRules = Get-Rules
    Check -Condition ($null -ne $baselineRules -and @($baselineRules).Count -eq 2) -What 'baseline exposes two rules' -Detail ("count " + @($baselineRules).Count)
    $baselinePinned = Get-HostsAnswer 'pinned.module.test'
    Check -Condition ($baselinePinned.Code -eq 0 -and $baselinePinned.Result.ok -and @($baselinePinned.Result.addresses) -contains '203.0.113.9') `
        -What 'the baseline hosts mapping answers before any module' -Detail $baselinePinned.Body
    $baselineDns = Get-DnsAnswer 'baseline-dns.test'
    Check -Condition ($baselineDns.Code -eq '200' -and @($baselineDns.Data) -contains '10.0.0.1') `
        -What 'the baseline resolver answers through the stub nameserver' -Detail $baselineDns.Body

    # 1. merge with one enabled and one disabled module
    $merge = Invoke-Merge -Module @($moduleAPath) -ModuleOff @($moduleBPath) -Out $candidateA
    $result = $merge.Result
    Check -Condition ($merge.Code -eq 0 -and $result.ok) -What 'the ArkTS merge succeeds' -Detail ($result.error)
    Check -Condition ($result.changed -eq $true) -What 'the merge reports a change'
    $expectedAdded = @(
        'DOMAIN-SUFFIX,ads.example,REJECT',
        'SRC-IP-CIDR,192.168.1.0/24,DIRECT',
        'DST-PORT,443,REJECT',
        'DOMAIN-REGEX,^ad: x#y,REJECT',
        'IP-CIDR,1.1.1.1/32,DIRECT,no-resolve'
    )
    Check -Condition (@($result.added).Count -eq 5) -What 'five module rules are added' -Detail ("added " + @($result.added).Count)
    foreach ($expected in $expectedAdded) {
        Check -Condition (@($result.added) -contains $expected) -What ("the merged rule keeps kernel spelling: " + $expected)
    }
    Check -Condition (@($result.skipped).Count -eq 1 -and ($result.skipped[0] -match 'USER-AGENT')) -What 'the Surge-only rule type is skipped with a reason' -Detail (@($result.skipped) -join ' | ')
    Check -Condition (@($result.ids).Count -eq 1) -What 'only the enabled module owns lines' -Detail (@($result.ids) -join ',')
    $candidateText = [System.IO.File]::ReadAllText($candidateA)
    Check -Condition ($candidateText -match "# module:") -What 'the candidate carries module markers'
    Check -Condition ($candidateText -notmatch 'disabled\.example') -What 'the disabled module contributes no rule'

    $applied = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $candidateA)
    Check -Condition ($applied.Code -eq '204') -What 'the kernel accepts the merged candidate by path' -Detail ($applied.Code + ' ' + $applied.Body)

    # `/rules` reports the Go type names (DomainSuffix, SrcIPCIDR, DstPort, DomainRegex,
    # IPCIDR, Match), not the configuration spelling; the merge writes the latter.
    $moduleRules = Get-Rules
    Check -Condition ($null -ne $moduleRules -and @($moduleRules).Count -eq 7) -What 'the running rule list has 2 + 5 entries' -Detail ("count " + @($moduleRules).Count)
    Write-Host ('     /rules = ' + ($moduleRules | ConvertTo-Json -Depth 5 -Compress))
    if ($moduleRules) {
        Check -Condition ($moduleRules[0].payload -eq 'baseline-example.com') -What 'the user rule stays first' -Detail $moduleRules[0].payload
        Check -Condition ($moduleRules[@($moduleRules).Count - 1].type -eq 'Match') -What 'MATCH stays last'
        $translated = Find-Rule -Rules $moduleRules -Type 'DomainSuffix' -Payload 'ads.example'
        Check -Condition ($null -ne $translated -and $translated.proxy -eq 'REJECT') -What 'REJECT-TINYGIF became REJECT in the kernel' -Detail ($translated | ConvertTo-Json -Compress)
        $srcIp = Find-Rule -Rules $moduleRules -Type 'SrcIPCIDR' -Payload '192.168.1.0/24'
        Check -Condition ($null -ne $srcIp -and $srcIp.proxy -eq 'DIRECT') -What 'SRC-IP became SRC-IP-CIDR'
        $dstPort = Find-Rule -Rules $moduleRules -Type 'DstPort' -Payload '443'
        Check -Condition ($null -ne $dstPort -and $dstPort.proxy -eq 'REJECT') -What 'DEST-PORT became DST-PORT'
        $regex = Find-Rule -Rules $moduleRules -Type 'DomainRegex' -Payload '^ad: x#y'
        Check -Condition ($null -ne $regex) -What 'the quoted payload with ": " and "#" survives as one scalar'
        $cidr = Find-Rule -Rules $moduleRules -Type 'IPCIDR' -Payload '1.1.1.1/32'
        Check -Condition ($null -ne $cidr -and $cidr.proxy -eq 'DIRECT') -What 'a rule with params is accepted'
        Check -Condition ($null -eq (Find-Rule -Rules $moduleRules -Type 'DomainSuffix' -Payload 'disabled.example')) -What 'the disabled module rule is absent from /rules'
    }

    # 1b. a module [DNS] section is merged into the dns mapping in the same pass
    $mergeDns = Invoke-Merge -Module @($moduleAPath, $moduleDnsPath) -ModuleOff @($moduleBPath) -Out $candidateDns
    $dnsResult = $mergeDns.Result
    Check -Condition ($mergeDns.Code -eq 0 -and $dnsResult.ok) -What 'the [DNS] merge succeeds' -Detail ($dnsResult.error)
    Check -Condition ($dnsResult.dnsChanged -eq $true) -What 'the [DNS] merge reports a change'
    Check -Condition (@($dnsResult.dnsAdded).Count -eq 2 -and @($dnsResult.dnsRemoved).Count -eq 0) `
        -What 'the two DNS policy lines are added' -Detail ("dnsAdded " + (@($dnsResult.dnsAdded) -join ' | '))
    Check -Condition (@($dnsResult.dnsSkipped).Count -eq 0) -What 'no DNS entry is skipped' -Detail (@($dnsResult.dnsSkipped) -join ' | ')
    Check -Condition (@($dnsResult.added).Count -eq 5) -What 'the rules are merged in the same pass' -Detail ("added " + @($dnsResult.added).Count)
    Check -Condition (@($dnsResult.ids).Count -eq 2) -What 'both enabled modules own lines' -Detail (@($dnsResult.ids) -join ',')
    $dnsText = [System.IO.File]::ReadAllText($candidateDns)
    Check -Condition ($dnsText -match '(?m)^  nameserver-policy: # module-dns:' -and $dnsText -match ('(?m)^ {4}"module-dns\.test": 127\.0\.0\.1:' + $dnsPolicyPort + ' # module-dns:')) `
        -What 'the candidate carries DNS module markers'
    $appliedDns = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $candidateDns)
    Check -Condition ($appliedDns.Code -eq '204') -What 'the kernel accepts the merged [DNS] candidate by path' -Detail ($appliedDns.Code + ' ' + $appliedDns.Body)
    $dnsAnswer = Get-DnsAnswer 'module-dns.test'
    Check -Condition ($dnsAnswer.Code -eq '200' -and @($dnsAnswer.Data) -contains '10.0.0.2' -and @($dnsAnswer.Data) -notcontains '10.0.0.1') `
        -What 'the running kernel resolves through the module nameserver-policy' -Detail $dnsAnswer.Body
    $afterDnsRules = Get-Rules
    Check -Condition ($null -ne $afterDnsRules -and @($afterDnsRules).Count -eq 7) -What 'the rules stay merged after the [DNS] pass' -Detail ("count " + @($afterDnsRules).Count)

    # 1c. a module [Host] section is merged into the top-level hosts mapping
    $mergeHosts = Invoke-Merge -Module @($moduleAPath, $moduleDnsPath, $moduleHostPath) -ModuleOff @($moduleBPath) -Out $candidateHosts
    $hostsResult = $mergeHosts.Result
    Check -Condition ($mergeHosts.Code -eq 0 -and $hostsResult.ok) -What 'the [Host] merge succeeds' -Detail ($hostsResult.error)
    Check -Condition ($hostsResult.hostsChanged -eq $true) -What 'the [Host] merge reports a change'
    Check -Condition (@($hostsResult.hostsAdded).Count -eq 2) -What 'two module Host entries are added' -Detail (@($hostsResult.hostsAdded) -join ' | ')
    Check -Condition (@($hostsResult.hostsSkipped).Count -eq 1 -and ($hostsResult.hostsSkipped[0] -match 'pinned\.module\.test')) `
        -What 'a user Host mapping is not overwritten' -Detail (@($hostsResult.hostsSkipped) -join ' | ')
    Check -Condition (@($hostsResult.ids).Count -eq 3) -What 'all three enabled modules own lines' -Detail (@($hostsResult.ids) -join ',')
    $hostsText = [System.IO.File]::ReadAllText($candidateHosts)
    Check -Condition ($hostsText -match '(?m)^  probe\.module\.test: # module-hosts:' -and $hostsText -match '(?m)^    - 198\.51\.100\.77$' -and $hostsText -match '(?m)^  multi\.module\.test: # module-hosts:' -and $hostsText -match '(?m)^    - 198\.51\.100\.79$') `
        -What 'the candidate carries module Host markers'
    $appliedHosts = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $candidateHosts)
    Check -Condition ($appliedHosts.Code -eq '204') -What 'the kernel accepts the merged [Host] candidate by path' -Detail ($appliedHosts.Code + ' ' + $appliedHosts.Body)
    $hostAnswer = Get-HostsAnswer 'probe.module.test'
    Check -Condition ($hostAnswer.Code -eq 0 -and $hostAnswer.Result.ok -and @($hostAnswer.Result.addresses) -contains '198.51.100.77' -and @($hostAnswer.Result.addresses) -notcontains '10.0.0.1') `
        -What 'the running kernel answers the module Host mapping (per-query rewrite)' -Detail $hostAnswer.Body
    $multiAnswer = Get-HostsAnswer 'multi.module.test'
    Check -Condition ($multiAnswer.Code -eq 0 -and $multiAnswer.Result.ok -and @($multiAnswer.Result.addresses) -contains '198.51.100.78' -and @($multiAnswer.Result.addresses) -contains '198.51.100.79') `
        -What 'a multi-value Host entry answers every address' -Detail $multiAnswer.Body
    $pinnedAnswer = Get-HostsAnswer 'pinned.module.test'
    Check -Condition ($pinnedAnswer.Code -eq 0 -and $pinnedAnswer.Result.ok -and @($pinnedAnswer.Result.addresses) -contains '203.0.113.9' -and @($pinnedAnswer.Result.addresses) -notcontains '198.51.100.1') `
        -What 'the user Host mapping keeps winning over the module' -Detail $pinnedAnswer.Body
    $afterHostsRules = Get-Rules
    Check -Condition ($null -ne $afterHostsRules -and @($afterHostsRules).Count -eq 7) -What 'the rules stay merged after the [Host] pass' -Detail ("count " + @($afterHostsRules).Count)
    $hostsDns = Get-DnsAnswer 'module-dns.test'
    Check -Condition ($hostsDns.Code -eq '200' -and @($hostsDns.Data) -contains '10.0.0.2') -What 'the [DNS] policy stays active after the [Host] pass' -Detail $hostsDns.Body

    # 2. a sync without modules removes exactly the module-owned lines
    $strip = Invoke-Merge -Base $candidateHosts -Out $candidateStrip
    Check -Condition ($strip.Code -eq 0 -and $strip.Result.ok) -What 'the strip sync succeeds' -Detail ($strip.Result.error)
    Check -Condition (@($strip.Result.removed).Count -eq 5) -What 'the strip sync removes the five module rules' -Detail ("removed " + @($strip.Result.removed).Count)
    Check -Condition (@($strip.Result.dnsRemoved).Count -eq 2) -What 'the strip sync removes the two module DNS lines' -Detail ("dnsRemoved " + @($strip.Result.dnsRemoved).Count + ' ' + (@($strip.Result.dnsRemoved) -join ' | '))
    Check -Condition (@($strip.Result.hostsRemoved).Count -eq 2) -What 'the strip sync removes the two module Host entries' -Detail ("hostsRemoved " + @($strip.Result.hostsRemoved).Count + ' ' + (@($strip.Result.hostsRemoved) -join ' | '))
    $stripped = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $candidateStrip)
    Check -Condition ($stripped.Code -eq '204') -What 'the kernel accepts the stripped candidate' -Detail ($stripped.Code + ' ' + $stripped.Body)
    $afterStrip = Get-Rules
    Check -Condition ($null -ne $afterStrip -and @($afterStrip).Count -eq 2) -What 'the rule list is back to the baseline' -Detail ("count " + @($afterStrip).Count)
    if ($afterStrip) {
        Check -Condition ($afterStrip[0].payload -eq 'baseline-example.com' -and $afterStrip[1].type -eq 'Match') -What 'the baseline order is intact after removal'
    }
    $dnsAfterStrip = Get-DnsAnswer 'module-dns.test'
    Check -Condition ($dnsAfterStrip.Code -eq '200' -and @($dnsAfterStrip.Data) -contains '10.0.0.1' -and @($dnsAfterStrip.Data) -notcontains '10.0.0.2') `
        -What 'the module DNS policy is gone after strip (baseline stub answers)' -Detail $dnsAfterStrip.Body
    $hostAfterStrip = Get-HostsAnswer 'probe.module.test'
    Check -Condition ($hostAfterStrip.Code -eq 0 -and $hostAfterStrip.Result.ok -and @($hostAfterStrip.Result.addresses) -contains '10.0.0.1' -and @($hostAfterStrip.Result.addresses) -notcontains '198.51.100.77') `
        -What 'the module Host mapping is gone after strip (nameserver answers)' -Detail $hostAfterStrip.Body
    $pinnedAfterStrip = Get-HostsAnswer 'pinned.module.test'
    Check -Condition ($pinnedAfterStrip.Code -eq 0 -and $pinnedAfterStrip.Result.ok -and @($pinnedAfterStrip.Result.addresses) -contains '203.0.113.9') `
        -What 'the user Host mapping survives the strip' -Detail $pinnedAfterStrip.Body

    # 3. an unknown policy name is rejected by the kernel and changes nothing
    $bad = Invoke-Merge -Module @($moduleBadPath) -Out $candidateBad
    Check -Condition ($bad.Code -eq 0 -and $bad.Result.ok) -What 'the merge keeps an unknown policy name as written'
    $rejected = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $candidateBad)
    Check -Condition ($rejected.Code -eq '400') -What 'the kernel rejects an unknown policy with 400' -Detail ($rejected.Code + ' ' + $rejected.Body)
    $afterBad = Get-Rules
    Check -Condition ($null -ne $afterBad -and @($afterBad).Count -eq 2) -What 'a rejected candidate leaves the running rules untouched' -Detail ("count " + @($afterBad).Count)

    # 4. a candidate outside the kernel home is not a safe path
    $unsafe = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $outsidePath)
    Check -Condition ($unsafe.Code -in @('400', '403')) -What 'a candidate outside the kernel home is rejected' -Detail ($unsafe.Code + ' ' + $unsafe.Body)
    $afterUnsafe = Get-Rules
    Check -Condition ($null -ne $afterUnsafe -and @($afterUnsafe).Count -eq 2) -What 'the rejected outside candidate changes nothing' -Detail ("count " + @($afterUnsafe).Count)

    $configHashAfter = (Get-FileHash -LiteralPath $configPath -Algorithm SHA256).Hash
    Check -Condition ($configHashBefore -eq $configHashAfter) -What 'a path reload does not rewrite the persisted config file' -Detail ($configHashBefore + ' -> ' + $configHashAfter)
} catch {
    $problems.Add('exception: ' + $_.Exception.Message)
    Write-Host ('FAIL exception ' + $_.Exception.Message)
} finally {
    if ($kernelProc) { Stop-Process -Id $kernelProc.Id -Force -ErrorAction SilentlyContinue }
    if ($stubPolicy) { Stop-Process -Id $stubPolicy.Id -Force -ErrorAction SilentlyContinue }
    if ($stubBaseline) { Stop-Process -Id $stubBaseline.Id -Force -ErrorAction SilentlyContinue }
    if (-not $KeepEvidence -and (Test-Path -LiteralPath $workDir)) {
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
if ($problems.Count -gt 0) {
    Write-Host ("MODULE_RULES_HOST_FAILED checks={0} failed={1}" -f $checks, $problems.Count)
    foreach ($problem in $problems) { Write-Host ('  - ' + $problem) }
    exit 1
}
Write-Host ("MODULE_RULES_HOST_OK checks={0} controller={1}" -f $checks, $ControllerPort)
exit 0
