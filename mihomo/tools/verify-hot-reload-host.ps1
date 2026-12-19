# Verify the whole-config hot-reload guards against the pinned kernel (mihomo v1.19.35).
#
# The device persists `config.min.yaml` with the runtime placeholders `__SECRET__` and
# `__TUN_FD__` and renders them in memory right before `mihomo_start`. A whole-config
# reload (module rules, subscription, DNS edit) therefore cannot hand that text to
# `PUT /configs {path}` as-is. This gate is the kernel-side evidence for the guards in
# `mihomo/app/ets/config/ConfigReload.ets` and for `mihomo/app/ets/data/RuntimeRecord.ets`:
#   * a candidate that still carries `__TUN_FD__` is answered with 400 and the running
#     configuration is untouched (the reason UNRENDERED_PLACEHOLDER_ERROR exists);
#   * a rendered candidate is accepted with 204 and its `tun.file-descriptor` becomes the
#     running value - which is why the app must render the *live* fd the VPN extension
#     recorded, not any number (listener.ReCreateTun compares FileDescriptor);
#   * a candidate without a `tun:` section is accepted with 204 as well, and the running
#     tun section silently reverts to defaults - on the device that is a closed TUN
#     (the reason MISSING_TUN_SECTION_ERROR exists);
#   * a candidate with a different `secret` does not change the controller's
#     authorization, so rendering the current secret into the candidate is safe;
#   * a reload by path never rewrites the persisted file, so the app has to promote the
#     candidate itself.
#   * a subscription update goes through the app's own merge (SubscriptionMerge.ets via
#     mihomo/tools/subscription-merge-cli.cjs): the rendered merged candidate is accepted,
#     the running tun section survives and the subscription proxies/rules are loaded -
#     which is what a whole replacement would have destroyed (see the tun-less case).
#   * MITM capture survives that merge (MitmRoutes.ets via mihomo/tools/mitm-routes-cli.cjs):
#     the merged document carries the subscription's block-style `proxies` list, which is
#     extended instead of refused, and the injected candidate is accepted by the kernel
#     with the MITM rules ahead of the subscription rules.
#   * a later subscription update replaces `proxies` and `rules` again and drops those
#     routes; the app restores exactly what was running before the update and nothing else
#     (MitmRestore.ets via mihomo/tools/mitm-restore-cli.cjs): a snapshot without running
#     MITM routes, or a loopback port nothing listens on, restores nothing.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/verify-hot-reload-host.ps1
#
# Requires: build\tmp\mcp-kernel\mihomo.exe, curl, node.
# Boundary: the host has no TUN device, so `tun.enable` stays false here. The gate proves
# the *configuration-level* replacement of the tun section; the teardown itself is read
# from listener/listener.go ReCreateTun and is only observable on the device.
param(
    [int]$ControllerPort = 19097,
    [string]$Secret = 'hot-reload-host-secret',
    [switch]$KeepEvidence
)

$ErrorActionPreference = 'Stop'
# The app CLIs print UTF-8 and their messages are Chinese. Native output is
# decoded with the console's code page: under a GBK console the last byte of a
# message swallows the closing quote of its JSON string, and the result line
# then fails to parse and its check fails for the wrong reason. Decode as UTF-8
# whatever the console is set to.
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$kernelExe = Join-Path $root 'build\tmp\mcp-kernel\mihomo.exe'
if (-not (Test-Path $kernelExe)) {
    Write-Host "HOT_RELOAD_HOST_FAIL kernel exe missing: $kernelExe"
    exit 1
}

$workDir = Join-Path $root 'build\tmp\hot-reload'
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
        [string]$JsonBody = '',
        [string]$Bearer = $Secret
    )
    $outFile = Join-Path $workDir ('resp-' + [guid]::NewGuid().ToString('N') + '.json')
    $curlArgs = @('-s', '-o', $outFile, '-w', '%{http_code}', '--max-time', '5', '-X', $Method,
        '-H', ('Authorization: Bearer ' + $Bearer))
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

function Get-Tun {
    for ($i = 0; $i -lt 10; $i++) {
        $response = Invoke-Controller -Method 'GET' -Path '/configs'
        if ($response.Code -eq '200') {
            return (ConvertFrom-Json -InputObject $response.Body).tun
        }
        Start-Sleep -Milliseconds 400
    }
    return $null
}

function New-PathJson {
    param([string]$Path)
    return (@{ path = $Path } | ConvertTo-Json -Depth 3 -Compress)
}

function Write-Candidate {
    param([string]$Name, [string]$Text)
    $path = Join-Path $dataDir $Name
    [System.IO.File]::WriteAllText($path, $Text, (New-Object System.Text.UTF8Encoding($false)))
    return $path
}

function Describe-Tun {
    param($Tun)
    if ($null -eq $Tun) { return 'tun=<null>' }
    return ('enable={0} stack={1} mtu={2} fd={3}' -f $Tun.enable, $Tun.stack, $Tun.mtu, $Tun.'file-descriptor')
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
  enable: false
tun:
  enable: false
  stack: gvisor
  mtu: 1400
rules:
  - DOMAIN-SUFFIX,baseline-example.com,DIRECT
  - MATCH,DIRECT
"@

# The device's persisted shape: placeholders in both the secret and the tun fd.
$unrenderedYaml = @"
external-controller: 127.0.0.1:$ControllerPort
secret: "__SECRET__"
mixed-port: 0
allow-lan: false
ipv6: false
mode: rule
log-level: info
dns:
  enable: false
tun:
  enable: false
  stack: gvisor
  mtu: 1400
  file-descriptor: __TUN_FD__
rules:
  - DOMAIN-SUFFIX,baseline-example.com,DIRECT
  - DOMAIN-SUFFIX,module-example.com,DIRECT
  - MATCH,DIRECT
"@

# The device's persisted main config as the app sees it before a subscription update.
$deviceMainYaml = @"
external-controller: 127.0.0.1:$ControllerPort
secret: "__SECRET__"
mixed-port: 0
allow-lan: false
ipv6: false
mode: rule
log-level: info
dns:
  enable: false
tun:
  enable: false
  stack: gvisor
  mtu: 1400
  file-descriptor: __TUN_FD__
proxies: []
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - DIRECT
rules:
  - DOMAIN-SUFFIX,baseline-example.com,DIRECT
  - MATCH,DIRECT
"@

# A typical subscription: its own ports and dns, no tun block, no controller.
$subscriptionYaml = @"
mixed-port: 7890
dns:
  enable: true
  nameserver:
    - 1.1.1.1
proxies:
  - name: merge-node
    type: socks5
    server: 127.0.0.1
    port: 1080
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - merge-node
      - DIRECT
rules:
  - DOMAIN-SUFFIX,merge-example.com,PROXY
  - MATCH,DIRECT
"@

function New-RenderedYaml {
    param([int]$Fd, [string]$CandidateSecret = $Secret, [switch]$NoTun)
    $tunBlock = @"
tun:
  enable: false
  stack: gvisor
  mtu: 1400
  file-descriptor: $Fd
"@
    if ($NoTun) { $tunBlock = '' }
    $text = @"
external-controller: 127.0.0.1:$ControllerPort
secret: $CandidateSecret
mixed-port: 0
allow-lan: false
ipv6: false
mode: rule
log-level: info
dns:
  enable: false
$tunBlock
rules:
  - DOMAIN-SUFFIX,baseline-example.com,DIRECT
  - DOMAIN-SUFFIX,module-example.com,DIRECT
  - MATCH,DIRECT
"@
    return $text
}

$utf8 = New-Object System.Text.UTF8Encoding($false)
$configPath = Join-Path $workDir 'config.yaml'
[System.IO.File]::WriteAllText($configPath, $baselineYaml, $utf8)
$configHashBefore = (Get-FileHash -LiteralPath $configPath -Algorithm SHA256).Hash

$kernelProc = $null
try {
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

    $baselineTun = Get-Tun
    Check -Condition ($null -ne $baselineTun) -What 'the running tun section is readable'
    if ($baselineTun) {
        Check -Condition ($baselineTun.stack -eq 'gvisor' -and $baselineTun.mtu -eq 1400) `
            -What 'the baseline tun keeps stack gvisor and mtu 1400' -Detail (Describe-Tun $baselineTun)
        Check -Condition ($baselineTun.'file-descriptor' -eq 0) `
            -What 'the baseline tun has no file descriptor' -Detail (Describe-Tun $baselineTun)
    }
    $baselineRules = Get-Rules
    Check -Condition ($null -ne $baselineRules -and @($baselineRules).Count -eq 2) `
        -What 'baseline exposes two rules' -Detail ("count " + @($baselineRules).Count)

    # 1. the persisted device text must never reach the kernel unrendered
    $unrenderedPath = Write-Candidate -Name 'config.candidate.unrendered.yaml' -Text $unrenderedYaml
    $unrendered = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $unrenderedPath)
    Check -Condition ($unrendered.Code -eq '400') `
        -What 'a candidate with an unrendered tun fd is rejected with 400' `
        -Detail ($unrendered.Code + ' ' + $unrendered.Body)
    $afterUnrendered = Get-Tun
    Check -Condition ($null -ne $afterUnrendered -and $afterUnrendered.'file-descriptor' -eq 0 -and
        $afterUnrendered.stack -eq 'gvisor') `
        -What 'the rejected candidate leaves the running tun untouched' -Detail (Describe-Tun $afterUnrendered)
    $rulesAfterUnrendered = Get-Rules
    Check -Condition ($null -ne $rulesAfterUnrendered -and @($rulesAfterUnrendered).Count -eq 2) `
        -What 'the rejected candidate leaves the running rules untouched' `
        -Detail ("count " + @($rulesAfterUnrendered).Count)

    # 2. a rendered candidate is accepted and its fd becomes the running value
    $rendered42 = Write-Candidate -Name 'config.candidate.42.yaml' -Text (New-RenderedYaml -Fd 42)
    $applied = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $rendered42)
    Check -Condition ($applied.Code -eq '204') -What 'a rendered candidate is accepted with 204' `
        -Detail ($applied.Code + ' ' + $applied.Body)
    $tunAfter42 = Get-Tun
    Check -Condition ($null -ne $tunAfter42 -and $tunAfter42.'file-descriptor' -eq 42) `
        -What 'the rendered file descriptor becomes the running value' -Detail (Describe-Tun $tunAfter42)
    Check -Condition ($null -ne $tunAfter42 -and $tunAfter42.stack -eq 'gvisor' -and $tunAfter42.mtu -eq 1400) `
        -What 'the rendered candidate keeps stack and mtu' -Detail (Describe-Tun $tunAfter42)
    $rulesAfter42 = Get-Rules
    Check -Condition ($null -ne $rulesAfter42 -and @($rulesAfter42).Count -eq 3) `
        -What 'the rendered candidate joins the running rules' -Detail ("count " + @($rulesAfter42).Count)
    if ($rulesAfter42 -and @($rulesAfter42).Count -eq 3) {
        Check -Condition ($rulesAfter42[1].payload -eq 'module-example.com') `
            -What 'the added rule keeps its position before MATCH' -Detail $rulesAfter42[1].payload
        Check -Condition ($rulesAfter42[2].type -eq 'MATCH') -What 'MATCH stays last' -Detail $rulesAfter42[2].type
    }

    # 3. a different fd is accepted too: the running tun follows the candidate, which is
    #    why the app renders the fd the VPN extension recorded instead of any number
    $rendered43 = Write-Candidate -Name 'config.candidate.43.yaml' -Text (New-RenderedYaml -Fd 43)
    $applied43 = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $rendered43)
    Check -Condition ($applied43.Code -eq '204') -What 'a candidate with another fd is accepted with 204' `
        -Detail ($applied43.Code + ' ' + $applied43.Body)
    $tunAfter43 = Get-Tun
    Check -Condition ($null -ne $tunAfter43 -and $tunAfter43.'file-descriptor' -eq 43) `
        -What 'the running tun follows a changed file descriptor' -Detail (Describe-Tun $tunAfter43)

    # 4. a candidate without a tun section is accepted and silently replaces the section
    $noTun = Write-Candidate -Name 'config.candidate.notun.yaml' -Text (New-RenderedYaml -Fd 42 -NoTun)
    $appliedNoTun = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $noTun)
    Check -Condition ($appliedNoTun.Code -eq '204') -What 'a candidate without a tun section is accepted with 204' `
        -Detail ($appliedNoTun.Code + ' ' + $appliedNoTun.Body)
    $tunAfterNoTun = Get-Tun
    Check -Condition ($null -ne $tunAfterNoTun -and
        ($tunAfterNoTun.stack -ne 'gvisor' -or $tunAfterNoTun.mtu -ne 1400 -or
         $tunAfterNoTun.'file-descriptor' -ne 42)) `
        -What 'the running tun section no longer matches the persisted one' -Detail (Describe-Tun $tunAfterNoTun)
    Check -Condition ($tunAfterNoTun -and $tunAfterNoTun.enable -eq $false) `
        -What 'the tun-less candidate leaves tun disabled' -Detail (Describe-Tun $tunAfterNoTun)
    $rulesAfterNoTun = Get-Rules
    Check -Condition ($null -ne $rulesAfterNoTun -and @($rulesAfterNoTun).Count -eq 3) `
        -What 'the tun-less candidate still applies its rules' -Detail ("count " + @($rulesAfterNoTun).Count)

    # 5. the app can restore the persisted tun section by reloading the rendered candidate
    $restored = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $rendered42)
    Check -Condition ($restored.Code -eq '204') -What 'the rendered candidate can be applied again' `
        -Detail ($restored.Code + ' ' + $restored.Body)
    $tunRestored = Get-Tun
    Check -Condition ($null -ne $tunRestored -and $tunRestored.stack -eq 'gvisor' -and
        $tunRestored.mtu -eq 1400 -and $tunRestored.'file-descriptor' -eq 42) `
        -What 'the running tun section matches the persisted one again' -Detail (Describe-Tun $tunRestored)

    # 6. a candidate with another secret does not change the controller authorization
    $otherSecret = Write-Candidate -Name 'config.candidate.secret.yaml' `
        -Text (New-RenderedYaml -Fd 42 -CandidateSecret 'another-secret')
    $appliedSecret = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PathJson -Path $otherSecret)
    Check -Condition ($appliedSecret.Code -eq '204') -What 'a candidate with another secret is accepted with 204' `
        -Detail ($appliedSecret.Code + ' ' + $appliedSecret.Body)
    $stillAuthorized = Invoke-Controller -Method 'GET' -Path '/version'
    Check -Condition ($stillAuthorized.Code -eq '200') `
        -What 'the original secret still authorizes the controller' -Detail ($stillAuthorized.Code + ' ' + $stillAuthorized.Body)
    $newSecretRejected = Invoke-Controller -Method 'GET' -Path '/version' -Bearer 'another-secret'
    Check -Condition ($newSecretRejected.Code -eq '401') `
        -What 'the candidate secret does not authorize the controller' -Detail $newSecretRejected.Code

    # 8. a subscription update goes through the app's own merge (SubscriptionMerge.ets),
    #    so the device-only sections survive instead of being replaced by the subscription
    $deviceMainPath = Write-Candidate -Name 'subscription-main.yaml' -Text $deviceMainYaml
    $subscriptionPath = Write-Candidate -Name 'subscription.yaml' -Text $subscriptionYaml
    $mergedPath = Join-Path $dataDir 'config.candidate.merged.yaml'
    $mergeOut = & node (Join-Path $root 'mihomo\tools\subscription-merge-cli.cjs') `
        --main $deviceMainPath --subscription $subscriptionPath --out $mergedPath
    $mergeExit = $LASTEXITCODE
    $mergeJson = $null
    try { $mergeJson = ConvertFrom-Json -InputObject ("$mergeOut") } catch { $mergeJson = $null }
    Check -Condition ($mergeExit -eq 0 -and $null -ne $mergeJson -and $mergeJson.ok -and $mergeJson.merged) `
        -What 'the app merge produces a merged candidate' -Detail ("$mergeOut")
    if ($mergeJson -and $mergeJson.ok) {
        Check -Condition ((@($mergeJson.replaced) -join ',') -eq 'proxies,proxy-groups,rules') `
            -What 'the merge replaces proxies, proxy-groups and rules' `
            -Detail (@($mergeJson.replaced) -join ',')
    }
    $mergedText = ''
    if (Test-Path -LiteralPath $mergedPath) { $mergedText = [System.IO.File]::ReadAllText($mergedPath) }
    Check -Condition ($mergedText -match '__TUN_FD__' -and $mergedText -match '__SECRET__') `
        -What 'the merged candidate keeps both placeholders for the renderer'
    Check -Condition ($mergedText -match [regex]::Escape("external-controller: 127.0.0.1:$ControllerPort")) `
        -What 'the merged candidate keeps the controller endpoint of the main config'
    Check -Condition ($mergedText -notmatch 'nameserver' -and $mergedText -notmatch 'mixed-port: 7890') `
        -What 'the subscription ports and dns are not imported'
    $mergedRendered = $mergedText.Replace('__SECRET__', $Secret).Replace('__TUN_FD__', '42')
    $mergedRenderedPath = Write-Candidate -Name 'config.candidate.merged.rendered.yaml' -Text $mergedRendered
    $appliedMerged = Invoke-Controller -Method 'PUT' -Path '/configs' `
        -JsonBody (New-PathJson -Path $mergedRenderedPath)
    Check -Condition ($appliedMerged.Code -eq '204') `
        -What 'the rendered merged candidate is accepted with 204' `
        -Detail ($appliedMerged.Code + ' ' + $appliedMerged.Body)
    $tunAfterMerge = Get-Tun
    Check -Condition ($null -ne $tunAfterMerge -and $tunAfterMerge.stack -eq 'gvisor' -and
        $tunAfterMerge.mtu -eq 1400 -and $tunAfterMerge.'file-descriptor' -eq 42) `
        -What 'the merged candidate keeps the running tun section' -Detail (Describe-Tun $tunAfterMerge)
    $rulesAfterMerge = Get-Rules
    Check -Condition ($null -ne $rulesAfterMerge -and @($rulesAfterMerge).Count -eq 2) `
        -What 'the merged candidate applies the subscription rules' `
        -Detail ("count " + @($rulesAfterMerge).Count)
    if ($rulesAfterMerge -and @($rulesAfterMerge).Count -eq 2) {
        Check -Condition ($rulesAfterMerge[0].payload -eq 'merge-example.com' -and
            $rulesAfterMerge[1].type -eq 'MATCH') `
            -What 'the subscription rules replace the previous ones in order' `
            -Detail ($rulesAfterMerge[0].payload + ' / ' + $rulesAfterMerge[1].type)
    }
    $proxiesAfterMerge = Invoke-Controller -Method 'GET' -Path '/proxies'
    Check -Condition ($proxiesAfterMerge.Code -eq '200' -and $proxiesAfterMerge.Body -match 'merge-node') `
        -What 'the subscription proxy is loaded' -Detail $proxiesAfterMerge.Code

    # 9. MITM capture survives a subscription merge: the merged document carries the
    #    subscription's block-style proxies, and the app extends that list instead of
    #    refusing it, so the injected routes still reach the kernel
    $mitmPath = Join-Path $dataDir 'config.candidate.merged.mitm.yaml'
    $mitmOut = & node (Join-Path $root 'mihomo\tools\mitm-routes-cli.cjs') `
        --config $mergedPath --out $mitmPath --enabled true `
        --hosts 'mitm-example.com, api.mitm.test' --port 8899
    $mitmExit = $LASTEXITCODE
    $mitmJson = $null
    try { $mitmJson = ConvertFrom-Json -InputObject ("$mitmOut") } catch { $mitmJson = $null }
    Check -Condition ($mitmExit -eq 0 -and $null -ne $mitmJson -and $mitmJson.ok -and $mitmJson.applied) `
        -What 'MITM routes are injected into the merged candidate' -Detail ("$mitmOut")
    if ($mitmJson -and $mitmJson.ok) {
        Check -Condition ($mitmJson.proxies -eq 1 -and $mitmJson.rules -eq 2) `
            -What 'exactly one MITM proxy and two MITM rules are injected' `
            -Detail ('proxies ' + $mitmJson.proxies + ' rules ' + $mitmJson.rules)
    }
    $mitmText = ''
    if (Test-Path -LiteralPath $mitmPath) { $mitmText = [System.IO.File]::ReadAllText($mitmPath) }
    Check -Condition ($mitmText -match 'merge-node' -and $mitmText -match '__TUN_FD__' -and
        $mitmText -match '__SECRET__') `
        -What 'the injected candidate keeps the subscription proxy and both placeholders'
    $mitmRendered = $mitmText.Replace('__SECRET__', $Secret).Replace('__TUN_FD__', '42')
    $mitmRenderedPath = Write-Candidate -Name 'config.candidate.merged.mitm.rendered.yaml' -Text $mitmRendered
    $appliedMitm = Invoke-Controller -Method 'PUT' -Path '/configs' `
        -JsonBody (New-PathJson -Path $mitmRenderedPath)
    Check -Condition ($appliedMitm.Code -eq '204') `
        -What 'the rendered injected candidate is accepted with 204' `
        -Detail ($appliedMitm.Code + ' ' + $appliedMitm.Body)
    $rulesAfterMitm = Get-Rules
    Check -Condition ($null -ne $rulesAfterMitm -and @($rulesAfterMitm).Count -eq 4) `
        -What 'the injected candidate applies four rules' -Detail ("count " + @($rulesAfterMitm).Count)
    if ($rulesAfterMitm -and @($rulesAfterMitm).Count -eq 4) {
        Check -Condition ($rulesAfterMitm[0].payload -eq 'mitm-example.com' -and
            $rulesAfterMitm[1].payload -eq 'api.mitm.test') `
            -What 'the MITM rules come before the subscription rules' `
            -Detail ($rulesAfterMitm[0].payload + ' / ' + $rulesAfterMitm[1].payload)
        Check -Condition ($rulesAfterMitm[3].type -eq 'MATCH') `
            -What 'MATCH stays last after injection' -Detail $rulesAfterMitm[3].type
    }
    $proxiesAfterMitm = Invoke-Controller -Method 'GET' -Path '/proxies'
    Check -Condition ($proxiesAfterMitm.Code -eq '200' -and $proxiesAfterMitm.Body -match 'MITM' -and
        $proxiesAfterMitm.Body -match 'merge-node') `
        -What 'both the MITM proxy and the subscription proxy are loaded' -Detail $proxiesAfterMitm.Code
    $tunAfterMitm = Get-Tun
    Check -Condition ($null -ne $tunAfterMitm -and $tunAfterMitm.stack -eq 'gvisor' -and
        $tunAfterMitm.mtu -eq 1400 -and $tunAfterMitm.'file-descriptor' -eq 42) `
        -What 'the injected candidate keeps the running tun section' -Detail (Describe-Tun $tunAfterMitm)

    # 10. the next subscription update drops the MITM routes; the app restores exactly what
    #     was running before the update (snapshot first), and nothing when capture was off
    $rulesBefore = Invoke-Controller -Method 'GET' -Path '/rules'
    $proxiesBefore = Invoke-Controller -Method 'GET' -Path '/proxies'
    $rulesSnapshot = Join-Path $dataDir 'running-rules.before.json'
    $proxiesSnapshot = Join-Path $dataDir 'running-proxies.before.json'
    [System.IO.File]::WriteAllText($rulesSnapshot, $rulesBefore.Body)
    [System.IO.File]::WriteAllText($proxiesSnapshot, $proxiesBefore.Body)
    $planOut = & node (Join-Path $root 'mihomo\tools\mitm-restore-cli.cjs') --mode plan `
        --rules $rulesSnapshot --proxies $proxiesSnapshot --listener-up true
    $planExit = $LASTEXITCODE
    $planJson = $null
    try { $planJson = ConvertFrom-Json -InputObject ("$planOut") } catch { $planJson = $null }
    Check -Condition ($planExit -eq 0 -and $null -ne $planJson -and $planJson.ok -and $planJson.restore) `
        -What 'the running MITM routes are recognised before the update' -Detail ("$planOut")
    if ($planJson -and $planJson.ok) {
        Check -Condition ((@($planJson.hosts) -join ',') -eq 'mitm-example.com,api.mitm.test') `
            -What 'the snapshot keeps the running hosts in running order' `
            -Detail (@($planJson.hosts) -join ',')
    }
    $planDownOut = & node (Join-Path $root 'mihomo\tools\mitm-restore-cli.cjs') --mode plan `
        --rules $rulesSnapshot --proxies $proxiesSnapshot --listener-up false
    $planDownJson = $null
    try { $planDownJson = ConvertFrom-Json -InputObject ("$planDownOut") } catch { $planDownJson = $null }
    Check -Condition ($null -ne $planDownJson -and $planDownJson.ok -and $planDownJson.hadRoutes -and
        -not $planDownJson.restore) `
        -What 'nothing is restored while the loopback MITM port has no listener' -Detail ("$planDownOut")

    $appliedUpdate = Invoke-Controller -Method 'PUT' -Path '/configs' `
        -JsonBody (New-PathJson -Path $mergedRenderedPath)
    Check -Condition ($appliedUpdate.Code -eq '204') `
        -What 'a subscription update without MITM routes is accepted with 204' `
        -Detail ($appliedUpdate.Code + ' ' + $appliedUpdate.Body)
    $rulesAfterUpdate = Get-Rules
    Check -Condition ($null -ne $rulesAfterUpdate -and @($rulesAfterUpdate).Count -eq 2) `
        -What 'the update drops the MITM rules' -Detail ("count " + @($rulesAfterUpdate).Count)
    $proxiesAfterUpdate = Invoke-Controller -Method 'GET' -Path '/proxies'
    Check -Condition ($proxiesAfterUpdate.Code -eq '200' -and $proxiesAfterUpdate.Body -notmatch 'MITM') `
        -What 'the update drops the MITM proxy' -Detail $proxiesAfterUpdate.Code

    $rulesNow = Invoke-Controller -Method 'GET' -Path '/rules'
    $proxiesNow = Invoke-Controller -Method 'GET' -Path '/proxies'
    $rulesNowSnapshot = Join-Path $dataDir 'running-rules.after.json'
    $proxiesNowSnapshot = Join-Path $dataDir 'running-proxies.after.json'
    [System.IO.File]::WriteAllText($rulesNowSnapshot, $rulesNow.Body)
    [System.IO.File]::WriteAllText($proxiesNowSnapshot, $proxiesNow.Body)
    $planNowOut = & node (Join-Path $root 'mihomo\tools\mitm-restore-cli.cjs') --mode plan `
        --rules $rulesNowSnapshot --proxies $proxiesNowSnapshot --listener-up true
    $planNowJson = $null
    try { $planNowJson = ConvertFrom-Json -InputObject ("$planNowOut") } catch { $planNowJson = $null }
    Check -Condition ($null -ne $planNowJson -and $planNowJson.ok -and -not $planNowJson.hadRoutes -and
        -not $planNowJson.restore) `
        -What 'a snapshot without running MITM routes restores nothing' -Detail ("$planNowOut")

    $restoredPath = Join-Path $dataDir 'config.candidate.restored.yaml'
    $restoreOut = & node (Join-Path $root 'mihomo\tools\mitm-restore-cli.cjs') --mode restore `
        --main $mergedPath --out $restoredPath --hosts 'mitm-example.com,api.mitm.test' --port 8899 `
        --render-secret $Secret --render-fd 42
    $restoreExit = $LASTEXITCODE
    $restoreJson = $null
    try { $restoreJson = ConvertFrom-Json -InputObject ("$restoreOut") } catch { $restoreJson = $null }
    Check -Condition ($restoreExit -eq 0 -and $null -ne $restoreJson -and $restoreJson.ok -and
        $restoreJson.applied -and $restoreJson.changed -and $restoreJson.promoted) `
        -What 'the app restores the routes into the persisted main config' -Detail ("$restoreOut")
    $restoredText = ''
    if (Test-Path -LiteralPath $restoredPath) { $restoredText = [System.IO.File]::ReadAllText($restoredPath) }
    Check -Condition ($restoredText -notmatch '__TUN_FD__' -and $restoredText -notmatch '__SECRET__') `
        -What 'the kernel-facing candidate is rendered'
    $appliedRestore = Invoke-Controller -Method 'PUT' -Path '/configs' `
        -JsonBody (New-PathJson -Path $restoredPath)
    Check -Condition ($appliedRestore.Code -eq '204') `
        -What 'the restored candidate is accepted with 204' `
        -Detail ($appliedRestore.Code + ' ' + $appliedRestore.Body)
    $rulesAfterRestore = Get-Rules
    Check -Condition ($null -ne $rulesAfterRestore -and @($rulesAfterRestore).Count -eq 4) `
        -What 'the restored candidate applies four rules again' `
        -Detail ("count " + @($rulesAfterRestore).Count)
    if ($rulesAfterRestore -and @($rulesAfterRestore).Count -eq 4) {
        Check -Condition ($rulesAfterRestore[0].payload -eq 'mitm-example.com' -and
            $rulesAfterRestore[1].payload -eq 'api.mitm.test' -and $rulesAfterRestore[3].type -eq 'MATCH') `
            -What 'the restored MITM rules come first and MATCH stays last' `
            -Detail ($rulesAfterRestore[0].payload + ' / ' + $rulesAfterRestore[1].payload + ' / ' +
                $rulesAfterRestore[3].type)
    }
    $proxiesAfterRestore = Invoke-Controller -Method 'GET' -Path '/proxies'
    Check -Condition ($proxiesAfterRestore.Code -eq '200' -and $proxiesAfterRestore.Body -match 'MITM' -and
        $proxiesAfterRestore.Body -match 'merge-node') `
        -What 'both the restored MITM proxy and the subscription proxy are loaded' `
        -Detail $proxiesAfterRestore.Code
    $tunAfterRestore = Get-Tun
    Check -Condition ($null -ne $tunAfterRestore -and $tunAfterRestore.stack -eq 'gvisor' -and
        $tunAfterRestore.mtu -eq 1400 -and $tunAfterRestore.'file-descriptor' -eq 42) `
        -What 'the restored candidate keeps the running tun section' -Detail (Describe-Tun $tunAfterRestore)
    $promotedMain = ''
    if (Test-Path -LiteralPath $mergedPath) { $promotedMain = [System.IO.File]::ReadAllText($mergedPath) }
    Check -Condition ($promotedMain -match '__TUN_FD__' -and $promotedMain -match '__SECRET__' -and
        $promotedMain -match 'DOMAIN-SUFFIX,mitm-example\.com,MITM') `
        -What 'the promoted main file keeps the placeholders and carries the restored routes'
    $previousPath = Join-Path $dataDir 'config.previous.yaml'
    $previousText = ''
    if (Test-Path -LiteralPath $previousPath) { $previousText = [System.IO.File]::ReadAllText($previousPath) }
    Check -Condition ($previousText.Length -gt 0 -and $previousText -notmatch 'MITM') `
        -What 'the pre-restore main file is kept as the rollback backup'

    # 13. allow-list hot update (MITM T3.3): saving the host list replaces the
    #     running MITM rules without a kernel restart - the page runs the same
    #     reconciliation (MitmRoutes.ets via mitm-routes-cli.cjs) on the current
    #     document and hands the candidate to PUT /configs - and a candidate the
    #     kernel rejects leaves the previous rules running, which is what lets the
    #     page put the old list back (MitmAllowFile.ets).
    $hotPath = Join-Path $dataDir 'config.candidate.mitm.hot.yaml'
    $hotOut = & node (Join-Path $root 'mihomo\tools\mitm-routes-cli.cjs') `
        --config $mergedPath --out $hotPath --enabled true `
        --hosts 'hot-new.example' --port 8899
    $hotExit = $LASTEXITCODE
    $hotJson = $null
    try { $hotJson = ConvertFrom-Json -InputObject ("$hotOut") } catch { $hotJson = $null }
    Check -Condition ($hotExit -eq 0 -and $null -ne $hotJson -and $hotJson.ok -and $hotJson.applied) `
        -What 'the saved list is reconciled into a candidate' -Detail ("$hotOut")
    if ($hotJson -and $hotJson.ok) {
        Check -Condition ($hotJson.proxies -eq 1 -and $hotJson.rules -eq 1) `
            -What 'the candidate carries exactly one MITM proxy and one MITM rule: the previous rules are replaced, not accumulated' `
            -Detail ('proxies ' + $hotJson.proxies + ' rules ' + $hotJson.rules)
    }
    $hotText = ''
    if (Test-Path -LiteralPath $hotPath) { $hotText = [System.IO.File]::ReadAllText($hotPath) }
    Check -Condition ($hotText -match 'DOMAIN-SUFFIX,hot-new\.example,MITM' -and
        $hotText -notmatch 'mitm-example\.com,MITM' -and $hotText -notmatch 'api\.itm\.test,MITM' -and
        $hotText -notmatch 'api\.mitm\.test,MITM') `
        -What 'the candidate carries the new host and none of the removed ones'
    $hotRendered = $hotText.Replace('__SECRET__', $Secret).Replace('__TUN_FD__', '42')
    $hotRenderedPath = Write-Candidate -Name 'config.candidate.mitm.hot.rendered.yaml' -Text $hotRendered
    $appliedHot = Invoke-Controller -Method 'PUT' -Path '/configs' `
        -JsonBody (New-PathJson -Path $hotRenderedPath)
    Check -Condition ($appliedHot.Code -eq '204') `
        -What 'the running kernel accepts the new list without a restart' `
        -Detail ($appliedHot.Code + ' ' + $appliedHot.Body)
    $rulesAfterHot = Get-Rules
    Check -Condition ($null -ne $rulesAfterHot -and @($rulesAfterHot).Count -eq 3) `
        -What 'three rules run after the update: the new MITM rule and the two subscription rules' `
        -Detail ("count " + @($rulesAfterHot).Count)
    if ($rulesAfterHot -and @($rulesAfterHot).Count -eq 3) {
        Check -Condition ($rulesAfterHot[0].type -eq 'DomainSuffix' -and $rulesAfterHot[0].payload -eq 'hot-new.example' -and
            $rulesAfterHot[0].proxy -eq 'MITM' -and $rulesAfterHot[2].type -eq 'MATCH') `
            -What 'the new MITM rule leads and MATCH stays last' `
            -Detail ($rulesAfterHot[0].payload + ' / ' + $rulesAfterHot[2].type)
    }
    Check -Condition (@($rulesAfterHot | Where-Object { $_.payload -eq 'mitm-example.com' -or $_.payload -eq 'api.mitm.test' }).Count -eq 0) `
        -What 'the rules of the removed hosts no longer run'
    $tunAfterHot = Get-Tun
    Check -Condition ($null -ne $tunAfterHot -and $tunAfterHot.stack -eq 'gvisor' -and
        $tunAfterHot.mtu -eq 1400 -and $tunAfterHot.'file-descriptor' -eq 42) `
        -What 'the update keeps the running tun section' -Detail (Describe-Tun $tunAfterHot)

    # A candidate the kernel cannot parse is refused before anything is applied,
    # so the previous list keeps running and the page can roll back to it.
    $badText = $hotRendered.Replace('DOMAIN-SUFFIX,hot-new.example,MITM', 'NOT-A-RULE,hot-new.example,MITM')
    Check -Condition ($badText -ne $hotRendered) -What 'the rejected candidate really differs from the accepted one'
    $badRenderedPath = Write-Candidate -Name 'config.candidate.mitm.hot.bad.rendered.yaml' -Text $badText
    $appliedBad = Invoke-Controller -Method 'PUT' -Path '/configs' `
        -JsonBody (New-PathJson -Path $badRenderedPath)
    Check -Condition ($appliedBad.Code -eq '400') `
        -What 'a candidate with an unknown rule type is answered with 400' `
        -Detail ($appliedBad.Code + ' ' + $appliedBad.Body)
    $rulesAfterBad = Get-Rules
    Check -Condition ($null -ne $rulesAfterBad -and @($rulesAfterBad).Count -eq 3 -and
        $rulesAfterBad[0].payload -eq 'hot-new.example') `
        -What 'the refused update leaves the previous list running' `
        -Detail ("count " + @($rulesAfterBad).Count)
    $tunAfterBad = Get-Tun
    Check -Condition ($null -ne $tunAfterBad -and $tunAfterBad.'file-descriptor' -eq 42) `
        -What 'the refused update does not touch the tun section' -Detail (Describe-Tun $tunAfterBad)

    # 7. a reload by path never rewrites the persisted file
    $configHashAfter = (Get-FileHash -LiteralPath $configPath -Algorithm SHA256).Hash
    Check -Condition ($configHashBefore -eq $configHashAfter) `
        -What 'a reload by path does not rewrite the persisted config file' `
        -Detail ($configHashBefore + ' -> ' + $configHashAfter)
} catch {
    $problems.Add('exception: ' + $_.Exception.Message)
    Write-Host ('FAIL exception ' + $_.Exception.Message)
} finally {
    if ($kernelProc) { Stop-Process -Id $kernelProc.Id -Force -ErrorAction SilentlyContinue }
    if (-not $KeepEvidence -and (Test-Path -LiteralPath $workDir)) {
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
if ($problems.Count -gt 0) {
    Write-Host ("HOT_RELOAD_HOST_FAILED checks={0} failed={1}" -f $checks, $problems.Count)
    foreach ($problem in $problems) { Write-Host ('  - ' + $problem) }
    exit 1
}
Write-Host ("HOT_RELOAD_HOST_OK checks={0} controller={1}" -f $checks, $ControllerPort)
exit 0
