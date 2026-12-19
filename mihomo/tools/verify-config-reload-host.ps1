# Verify that a module-style rule / DNS injection can be applied to the pinned kernel
# (mihomo v1.19.35) through the controller API alone - no kernel change, no process restart.
#
# This is the evidence behind the "module rules do not need a kernel hook" finding:
#   * PUT /configs with a full payload re-applies rules and the DNS section (executor.ApplyConfig);
#   * PATCH /rules/disable toggles a single rule by index without any reload;
#   * an invalid payload is rejected with 400 and leaves the running rules untouched;
#   * anonymous writes are rejected with 401;
#   * a payload reload does not modify the persisted config file, so the app must persist the
#     merged document itself if the injection has to survive a restart.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/verify-config-reload-host.ps1
#
# Requires: build\tmp\mcp-kernel\mihomo.exe (vendored kernel build for the host).
param(
    [int]$ControllerPort = 19095,
    [string]$Secret = 'config-reload-host-secret',
    [switch]$KeepEvidence
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$kernelExe = Join-Path $root 'build\tmp\mcp-kernel\mihomo.exe'
if (-not (Test-Path $kernelExe)) {
    Write-Host "CONFIG_RELOAD_HOST_FAIL kernel exe missing: $kernelExe"
    exit 1
}

$workDir = Join-Path $root 'build\tmp\config-reload'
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
        [switch]$Anonymous
    )
    $outFile = Join-Path $workDir ('resp-' + [guid]::NewGuid().ToString('N') + '.json')
    $curlArgs = @('-s', '-o', $outFile, '-w', '%{http_code}', '--max-time', '5', '-X', $Method)
    if (-not $Anonymous) { $curlArgs += @('-H', ('Authorization: Bearer ' + $Secret)) }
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

function New-PayloadJson {
    param([string]$Yaml)
    return (@{ payload = $Yaml } | ConvertTo-Json -Depth 3 -Compress)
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
rules:
  - DOMAIN-SUFFIX,baseline-example.com,DIRECT
  - MATCH,DIRECT
"@

$moduleYaml = @"
external-controller: 127.0.0.1:$ControllerPort
secret: $Secret
mixed-port: 0
allow-lan: false
ipv6: false
mode: rule
log-level: info
dns:
  enable: true
  nameserver:
    - 223.5.5.5
tun:
  enable: false
rules:
  - DOMAIN-SUFFIX,baseline-example.com,DIRECT
  - DOMAIN-SUFFIX,module-example.com,DIRECT
  - MATCH,DIRECT
"@

$invalidYaml = @"
external-controller: 127.0.0.1:$ControllerPort
secret: $Secret
rules:
  - THIS-IS-NOT-A-RULE-TYPE,module-example.com,DIRECT
"@

$configPath = Join-Path $workDir 'config.yaml'
[System.IO.File]::WriteAllText($configPath, $baselineYaml, (New-Object System.Text.UTF8Encoding($false)))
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

    $baselineRules = Get-Rules
    Check -Condition ($null -ne $baselineRules -and $baselineRules.Count -eq 2) -What 'baseline exposes two rules' -Detail ("count " + @($baselineRules).Count)
    if ($baselineRules) {
        Check -Condition ($baselineRules[0].payload -eq 'baseline-example.com') -What 'the baseline rule payload is readable' -Detail $baselineRules[0].payload
        Check -Condition ($baselineRules[1].type -eq 'MATCH') -What 'the baseline ends with MATCH' -Detail $baselineRules[1].type
    }

    $anonymousRead = Invoke-Controller -Method 'GET' -Path '/rules' -Anonymous
    Check -Condition ($anonymousRead.Code -eq '401') -What 'an anonymous read is rejected' -Detail $anonymousRead.Code

    $anonymousWrite = Invoke-Controller -Method 'PUT' -Path '/configs' -Anonymous -JsonBody (New-PayloadJson -Yaml $moduleYaml)
    Check -Condition ($anonymousWrite.Code -eq '401') -What 'an anonymous reload is rejected' -Detail $anonymousWrite.Code
    $afterAnonymous = Get-Rules
    Check -Condition ($null -ne $afterAnonymous -and $afterAnonymous.Count -eq 2) -What 'a rejected anonymous reload changes nothing' -Detail ("count " + @($afterAnonymous).Count)

    $invalid = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PayloadJson -Yaml $invalidYaml)
    Check -Condition ($invalid.Code -eq '400') -What 'an invalid module payload is rejected with 400' -Detail ($invalid.Code + ' ' + $invalid.Body)
    $afterInvalid = Get-Rules
    Check -Condition ($null -ne $afterInvalid -and $afterInvalid.Count -eq 2) -What 'a rejected payload leaves the running rules untouched' -Detail ("count " + @($afterInvalid).Count)

    $applied = Invoke-Controller -Method 'PUT' -Path '/configs' -JsonBody (New-PayloadJson -Yaml $moduleYaml)
    Check -Condition ($applied.Code -eq '204') -What 'a module payload reload returns 204' -Detail ($applied.Code + ' ' + $applied.Body)
    $moduleRules = Get-Rules
    Check -Condition ($null -ne $moduleRules -and $moduleRules.Count -eq 3) -What 'the injected rule joins the running rule list' -Detail ("count " + @($moduleRules).Count)
    if ($moduleRules -and $moduleRules.Count -eq 3) {
        Check -Condition ($moduleRules[1].payload -eq 'module-example.com') -What 'the injected rule keeps its position before MATCH' -Detail $moduleRules[1].payload
        Check -Condition ($moduleRules[2].type -eq 'MATCH') -What 'MATCH stays last after the injection' -Detail $moduleRules[2].type
    }

    $disabled = Invoke-Controller -Method 'PATCH' -Path '/rules/disable' -JsonBody '{"1":true}'
    Check -Condition ($disabled.Code -eq '204') -What 'a single rule can be disabled without a reload' -Detail ($disabled.Code + ' ' + $disabled.Body)
    $afterDisable = Get-Rules
    if ($afterDisable -and $afterDisable.Count -eq 3) {
        Check -Condition ($afterDisable[1].extra.disabled -eq $true) -What 'the disabled flag is visible in /rules' -Detail ("disabled " + $afterDisable[1].extra.disabled)
    } else {
        Check -Condition $false -What 'the rule list survives a disable call'
    }
    $enabled = Invoke-Controller -Method 'PATCH' -Path '/rules/disable' -JsonBody '{"1":false}'
    Check -Condition ($enabled.Code -eq '204') -What 'the rule can be enabled again' -Detail ($enabled.Code + ' ' + $enabled.Body)
    $afterEnable = Get-Rules
    if ($afterEnable -and $afterEnable.Count -eq 3) {
        Check -Condition ($afterEnable[1].extra.disabled -eq $false) -What 'the enabled flag is visible in /rules' -Detail ("disabled " + $afterEnable[1].extra.disabled)
    }

    $forced = Invoke-Controller -Method 'PUT' -Path '/configs?force=true' -JsonBody (New-PayloadJson -Yaml $moduleYaml)
    Check -Condition ($forced.Code -eq '204') -What 'a forced reload with a DNS section returns 204' -Detail ($forced.Code + ' ' + $forced.Body)
    $afterForced = Get-Rules
    Check -Condition ($null -ne $afterForced -and $afterForced.Count -eq 3) -What 'a forced reload keeps the injected rules' -Detail ("count " + @($afterForced).Count)

    $configHashAfter = (Get-FileHash -LiteralPath $configPath -Algorithm SHA256).Hash
    Check -Condition ($configHashBefore -eq $configHashAfter) -What 'a payload reload does not rewrite the persisted config file' -Detail ($configHashBefore + ' -> ' + $configHashAfter)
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
    Write-Host ("CONFIG_RELOAD_HOST_FAILED checks={0} failed={1}" -f $checks, $problems.Count)
    foreach ($problem in $problems) { Write-Host ('  - ' + $problem) }
    exit 1
}
Write-Host ("CONFIG_RELOAD_HOST_OK checks={0} controller={1}" -f $checks, $ControllerPort)
exit 0
