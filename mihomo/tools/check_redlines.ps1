# 五条红线自检（无设备可跑）
#
# 任务书第 2.2 节列出五条不得偏离的约束。这里把它们变成可执行检查，避免"文档说守住了"
# 而代码其实没守。只读，不改任何文件。
#
#   1. 不重写 Go 内核：桥接层只允许是薄适配（本脚本检查 Go 文件数量与总行数上限，
#      以及 go.mod 是否仍依赖上游 mihomo）；
#   2. 不删 gVisor：构建 tags 必须含 with_gvisor，设备配置必须 stack: gvisor；
#   3. ArkTS 禁 eval / new Function / 动态 import；
#   4. 不假设内核有 Surge 式原生脚本段（不得出现相关假设代码）；
#   5. 共用底座：external-controller + secret 只允许一处客户端、MITM/connections 不得重复实现。
param([string]$ProjectRoot = '', [switch]$SelfTest)

$ErrorActionPreference = 'Stop'
# Resolve the project root from the script location *after* the param block: a default
# expression in param() cannot rely on $PSScriptRoot under -File in every PowerShell build.
if (-not $ProjectRoot) { $ProjectRoot = Split-Path -Parent $PSScriptRoot }
Write-Output ("DBG selftest={0} args={1} path={2}" -f $SelfTest, ($args -join ','), $PSCommandPath)

# --- shared-base guards (pure, so -SelfTest can prove they bite) ----------------
# A non-controller HTTP user may exist, but it must never carry the controller
# secret: no Authorization header and no read of the secret store.
function Test-NoControllerSecret([string]$Text) {
    $problems = @()
    if ($Text -match 'Authorization') { $problems += 'sets an Authorization header' }
    if ($Text -match 'loadStoredSecret|loadControllerSecret|controller\.secret') { $problems += 'reads the controller secret' }
    return ,$problems
}

# Whether a source file *sets* an Authorization header, as opposed to reading
# one out of a captured record. A bare word match would flag the MITM record
# inspector, which only reads `reqHeaders['Authorization']`.
function Test-SetsAuthorizationHeader([string]$Text) {
    return ($Text -match '[''"]Authorization[''"]\s*\]?\s*[:=]')
}

# A complete PEM certificate (marker + base64 body + end marker). The marker
# constants the wizard compares against are not certificate material, so a
# check that only looks for "BEGIN CERTIFICATE" reports a false positive.
function Test-EmbedsCertificate([string]$Text) {
    return ($Text -match '-----BEGIN CERTIFICATE-----\s*[A-Za-z0-9+/=\s]{40,}-----END CERTIFICATE-----')
}

# A transport that sets the controller Authorization header itself must gate it
# on the loopback external-controller first: the origin guard call has to come
# before the header assignment, and the guard has to be built on 127.0.0.1.
function Test-SelfAuthTransportGuardsOrigin([string]$Text) {
    $problems = @()
    if ($Text -notmatch '127\.0\.0\.1') { $problems += 'does not name the loopback controller origin' }
    $guardAt = $Text.IndexOf('this.validateWebRequest(')
    $authAt = $Text.IndexOf("headers['Authorization'] = ")
    if ($guardAt -lt 0) { $problems += 'never calls the origin guard' }
    elseif ($authAt -ge 0 -and $authAt -lt $guardAt) { $problems += 'assigns Authorization before the origin guard runs' }
    if ($Text -notmatch 'if \(result\.error\.length === 0\)') { $problems += 'does not skip the request when the guard rejects the url' }
    return ,$problems
}

if ($SelfTest) {
    $selfFailures = @()
    $selfChecks = 0
    function SelfCheck([bool]$Condition, [string]$What) {
        $script:selfChecks++
        if ($Condition) { Write-Output ("ok   {0}" -f $What) }
        else { $script:selfFailures += $What; Write-Output ("FAIL {0}" -f $What) }
    }
    $goodBridge = @'
      const origin = `http://127.0.0.1:${CONTROLLER_ENDPOINT_PORT}`;
      result.error = this.validateWebRequest(url, method, origin);
      if (result.error.length === 0) {
        const headers: Record<string, string> = {};
        headers['Authorization'] = `Bearer ${secret}`;
      }
'@
    SelfCheck ((Test-SelfAuthTransportGuardsOrigin $goodBridge).Count -eq 0) 'a bridge that guards the origin before the header passes'
    $unguarded = $goodBridge.Replace('this.validateWebRequest(', 'this.skipCheck(')
    SelfCheck ((Test-SelfAuthTransportGuardsOrigin $unguarded) -contains 'never calls the origin guard') 'a bridge without the origin guard is rejected'
    $early = "headers['Authorization'] = x;`n" + $goodBridge
    SelfCheck ((Test-SelfAuthTransportGuardsOrigin $early) -contains 'assigns Authorization before the origin guard runs') 'a header set before the guard is rejected'
    $always = $goodBridge.Replace('if (result.error.length === 0)', 'if (true)')
    SelfCheck ((Test-SelfAuthTransportGuardsOrigin $always) -contains 'does not skip the request when the guard rejects the url') 'a bridge that ignores the guard verdict is rejected'
    SelfCheck ((Test-NoControllerSecret 'const c = http.createHttp();').Count -eq 0) 'a plain https fetcher passes the secret-free guard'
    SelfCheck ((Test-NoControllerSecret "h['Authorization'] = 'Bearer ' + s;") -contains 'sets an Authorization header') 'an Authorization header in a fetcher is rejected'
    SelfCheck ((Test-NoControllerSecret 'const s = await loadStoredSecret(ctx);') -contains 'reads the controller secret') 'a fetcher that reads the secret store is rejected'
    SelfCheck (-not (Test-SetsAuthorizationHeader "const a = record.reqHeaders['Authorization'];")) 'reading a captured Authorization header is not a transport'
    SelfCheck (Test-SetsAuthorizationHeader "h['Authorization'] = 'Bearer ' + s;") 'setting an Authorization header is detected'
    SelfCheck (Test-SetsAuthorizationHeader "'Authorization': 'Bearer ' + secret") 'an object-literal Authorization header is detected'
    SelfCheck (-not (Test-EmbedsCertificate "const begin = '-----BEGIN CERTIFICATE-----'; const end = '-----END CERTIFICATE-----';")) 'PEM marker constants are not certificate material'
    SelfCheck (Test-EmbedsCertificate "-----BEGIN CERTIFICATE-----`nMIIBszCCAVmgAwIBAgIUQ2VydGlmaWNhdGVEYXRhMIIBszCCAVmgAwIBAgIUQ2VydGlmaWNhdGVEYXRh`n-----END CERTIFICATE-----") 'an embedded PEM certificate is detected'
    if ($selfFailures.Count -gt 0) {
        Write-Output ("REDLINES_SELFTEST_FAILED checks={0} failed={1}" -f $selfChecks, $selfFailures.Count)
        exit 1
    }
    Write-Output ("REDLINES_SELFTEST_OK checks={0}" -f $selfChecks)
    exit 0
}
$failures = @()
$checks = 0
function Check {
    param([bool]$Condition, [string]$What, [string]$Detail = '')
    $script:checks++
    if ($Condition) { Write-Output ("ok   {0}" -f $What) }
    else { $script:failures += $What; Write-Output ("FAIL {0} {1}" -f $What, $Detail) }
}

function Get-SourceText([string]$Path) {
    return [System.IO.File]::ReadAllText($Path)
}

# --- 1. kernel is not rewritten -------------------------------------------------
# The app-side bridge now also carries the on-demand goja engine (a separate
# shared object, mihomo/core/mihomo-bridge/script*), so the limits describe the
# kernel adapter surface. The MITM proxy is a separate app-side component under
# mihomo/mitm and is checked on its own below (it must not import the kernel).
$goFiles = @(Get-ChildItem -Path (Join-Path $ProjectRoot 'core\mihomo-bridge') -Recurse -Filter *.go)
$goLines = 0
foreach ($file in $goFiles) { $goLines += (Get-Content -LiteralPath $file.FullName).Count }
Check -Condition ($goFiles.Count -le 12) -What 'the Go side is a thin adapter, not a rewritten kernel' -Detail ("files=" + $goFiles.Count)
Check -Condition ($goLines -le 3000) -What 'adapter stays under 3000 lines of Go' -Detail ("lines=" + $goLines)

$goMod = Get-SourceText (Join-Path $ProjectRoot 'core\mihomo-bridge\go.mod')
Check -Condition ($goMod -match 'github\.com/metacubex/mihomo v1\.19\.') -What 'go.mod depends on the pinned upstream mihomo module'
Check -Condition ($goMod -match 'module mihomo-hmos/core/bridge') -What 'go.mod declares only the local adapter module'

# --- 1b. MITM proxy is a separate component, not a kernel fork ------------------
$mitmDir = Join-Path $ProjectRoot 'mitm'
Check -Condition (Test-Path (Join-Path $mitmDir 'go.mod')) -What 'MITM proxy is a standalone Go module'
$mitmMod = Get-SourceText (Join-Path $mitmDir 'go.mod')
Check -Condition ($mitmMod -match 'module aquascope/mitm') -What 'MITM module is named aquascope/mitm'
Check -Condition ($mitmMod -notmatch 'metacubex/mihomo') -What 'MITM module does not depend on the kernel'
$mitmGoFiles = @(Get-ChildItem -Path $mitmDir -Recurse -Filter *.go)
$mitmText = ($mitmGoFiles | ForEach-Object { Get-SourceText $_.FullName }) -join "`n"
Check -Condition ($mitmText -notmatch 'metacubex/mihomo') -What 'MITM sources do not import the kernel'
Check -Condition ($mitmText -match '127\.0\.0\.1') -What 'MITM proxy binds loopback by default'

# The adapter may call upstream packages but must not re-implement them.
$mainGo = Get-SourceText (Join-Path $ProjectRoot 'core\mihomo-bridge\main.go')
Check -Condition ($mainGo -match 'hub\.ApplyConfig') -What 'the adapter applies config through the upstream hub including REST'
Check -Condition ($mainGo -match 'config\.Init') -What 'the adapter uses the upstream config initialiser'
Check -Condition ($mainGo -notmatch 'net/http|gvisor\.go|tun\.go') -What 'the adapter does not re-implement transport or TUN'

# --- 2. gVisor is never removed --------------------------------------------------
$buildScript = Get-SourceText (Join-Path $ProjectRoot 'core\build_so.ps1')
Check -Condition ($buildScript -match "with_gvisor") -What 'build tags include with_gvisor'
$deviceConfig = Get-SourceText (Join-Path $ProjectRoot 'core\config\config.min.yaml')
Check -Condition ($deviceConfig -match '(?m)^\s*stack:\s*gvisor\s*$') -What 'device config pins stack: gvisor'
Check -Condition ($deviceConfig -match '(?m)^\s*file-descriptor:\s*__TUN_FD__\s*$') -What 'device config injects the VpnExtension tun fd'
$versions = Get-SourceText (Join-Path $ProjectRoot 'core\VERSIONS.lock')
Check -Condition ($versions -match 'with_gvisor') -What 'VERSIONS.lock records the gvisor tag'

# --- 3. no dynamic JS in ArkTS ---------------------------------------------------
$etsFiles = @(Get-ChildItem -Path (Join-Path $ProjectRoot 'app') -Recurse -Filter *.ets)
Check -Condition ($etsFiles.Count -ge 6) -What 'ArkTS sources are present' -Detail ("files=" + $etsFiles.Count)
$dynamicHits = @()
foreach ($file in $etsFiles) {
    $text = Get-SourceText $file.FullName
    if ($text -match '\beval\s*\(') { $dynamicHits += ("{0}: eval()" -f $file.Name) }
    if ($text -match 'new\s+Function\s*\(') { $dynamicHits += ("{0}: new Function()" -f $file.Name) }
    if ($text -match 'import\s*\(\s*[^''"]') { $dynamicHits += ("{0}: dynamic import" -f $file.Name) }
}
Check -Condition ($dynamicHits.Count -eq 0) -What 'ArkTS contains no eval / new Function / dynamic import' -Detail ($dynamicHits -join '; ')

# --- 4. scripts are our own engine, not a kernel-native Surge section -------------
# The kernel config must stay clean (no script/rules sections the upstream kernel
# would have to understand); the app owns the engine and the declarations.
$deviceConfig = Get-SourceText (Join-Path $ProjectRoot 'core\config\config.min.yaml')
Check -Condition ($deviceConfig -notmatch '(?m)^\s*script:') -What 'kernel config has no script section'
Check -Condition ($deviceConfig -notmatch '\[Script\]|surge') -What 'kernel config contains no Surge module syntax'
$engineGo = Join-Path $ProjectRoot 'core\mihomo-bridge\scriptengine\main.go'
Check -Condition (Test-Path -LiteralPath $engineGo) -What 'the script engine is a separate app-side Go package'
Check -Condition ((Get-SourceText $engineGo) -match 'goja') -What 'the script engine runs on goja, not on the kernel'
$bridgeMod = Get-SourceText (Join-Path $ProjectRoot 'core\mihomo-bridge\go.mod')
Check -Condition ($bridgeMod -match 'github\.com/dop251/goja ') -What 'goja is pinned in the adapter module'

# --- 5. one shared base ---------------------------------------------------------
$apiFiles = @($etsFiles | Where-Object { $_.Name -eq 'MihomoApi.ets' })
Check -Condition ($apiFiles.Count -eq 1) -What 'exactly one controller client exists' -Detail ("found " + $apiFiles.Count)

$httpUsers = @()
foreach ($file in $etsFiles) {
    if ((Get-SourceText $file.FullName) -match "from '@ohos\.net\.http'") { $httpUsers += $file.Name }
}
# Non-controller users are allowed and must never carry the controller secret:
#   Subscription.ets  - fetches the user's subscription URL
#   ScriptEngine.ets  - runs a script's $httpClient against a loopback/script URL
#   ScriptRemote.ets  - downloads an https:// script-path into the URL cache
#   DevMitmProbe.ets  - DEBUG-only https probe of the MITM device acceptance
# MihomoScripts.ets is the page-side twin of ScriptEngine: the ArkWeb runtime's
# $httpClient, restricted to the loopback external-controller.
$secretFreeHttp = @('Subscription.ets', 'ScriptRemote.ets', 'DevMitmProbe.ets')
$allowedHttp = @('MihomoApi.ets', 'ScriptEngine.ets', 'MihomoScripts.ets') + $secretFreeHttp
$unexpectedHttp = @($httpUsers | Where-Object { $allowedHttp -notcontains $_ })
Check -Condition ($unexpectedHttp.Count -eq 0) -What 'controller HTTP stays inside MihomoApi/Subscription/ScriptEngine/ScriptRemote/MihomoScripts/DevMitmProbe' -Detail ($unexpectedHttp -join ', ')
foreach ($name in $secretFreeHttp) {
    $file = $etsFiles | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    $secretProblems = @()
    if ($file) { $secretProblems = Test-NoControllerSecret (Get-SourceText $file.FullName) }
    Check -Condition ($file -ne $null -and $secretProblems.Count -eq 0) -What ("the non-controller HTTP user never carries the controller secret: " + $name) -Detail ($secretProblems -join '; ')
}
# The device-acceptance probe is acceptable only while it is really DEBUG-only
# and really limited to https: in a release HAP it must answer nothing at all.
$probeFile = $etsFiles | Where-Object { $_.Name -eq 'DevMitmProbe.ets' } | Select-Object -First 1
$probeProblems = @('DevMitmProbe.ets is missing')
if ($probeFile) {
    $probeText = Get-SourceText $probeFile.FullName
    $probeProblems = @()
    if ($probeText -notmatch 'BuildProfile\.DEBUG') { $probeProblems += 'is not gated on BuildProfile.DEBUG' }
    if ($probeText -notmatch "startsWith\('https://'\)") { $probeProblems += 'does not restrict the probe to https' }
}
Check -Condition ($probeProblems.Count -eq 0) -What 'the MITM device probe is DEBUG-only and fetches https only' -Detail ($probeProblems -join '; ')
$authUsers = @()
foreach ($file in $etsFiles) {
    if (Test-SetsAuthorizationHeader (Get-SourceText $file.FullName)) { $authUsers += $file.Name }
}
# Manual transports (TCPSocket for PATCH, WebSocket for /connections) set the same
# header themselves; they receive the secret as a parameter and never read the pref.
# MihomoScripts.ets reads the secret store itself, so its origin guard is checked.
$allowedAuth = @('MihomoApi.ets', 'ConfigPatch.ets', 'ConnectionsModel.ets', 'ConnectionsSocket.ets', 'MihomoScripts.ets')
$unexpectedAuth = @($authUsers | Where-Object { $allowedAuth -notcontains $_ })
Check -Condition ($unexpectedAuth.Count -eq 0) -What 'the controller Authorization header is set only by known transports' -Detail ($unexpectedAuth -join ', ')
$webBridge = $etsFiles | Where-Object { $_.Name -eq 'MihomoScripts.ets' } | Select-Object -First 1
$bridgeProblems = @('MihomoScripts.ets is missing')
if ($webBridge) { $bridgeProblems = Test-SelfAuthTransportGuardsOrigin (Get-SourceText $webBridge.FullName) }
Check -Condition ($bridgeProblems.Count -eq 0) -What 'the ArkWeb $httpClient bridge guards the loopback origin before it attaches the controller secret' -Detail ($bridgeProblems -join '; ')

$secretReaders = @()
foreach ($file in $etsFiles) {
    if ((Get-SourceText $file.FullName) -match 'mihomo\.controller\.secret') { $secretReaders += $file.Name }
}
Check -Condition ($secretReaders.Count -eq 1) -What 'the controller secret is read in one place only' -Detail ($secretReaders -join ', ')

$certHits = @()
foreach ($file in $etsFiles) {
    if (Test-EmbedsCertificate (Get-SourceText $file.FullName)) { $certHits += $file.Name }
}
Check -Condition ($certHits.Count -eq 0) -What 'no ad-hoc certificate material is embedded in ArkTS' -Detail ($certHits -join ', ')

Write-Output ''
if ($failures.Count -gt 0) {
    Write-Output ("REDLINES_FAILED checks={0} failed={1}" -f $checks, $failures.Count)
    foreach ($failure in $failures) { Write-Output ("  - " + $failure) }
    exit 1
}
Write-Output ("REDLINES_OK checks={0}" -f $checks)
exit 0
Write-Output ("DBG selftest={0}" -f $SelfTest)
