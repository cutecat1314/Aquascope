# MITM device acceptance (the twelfth run-all item).
#
# Chain under test, on the device: VPN extension starts the kernel with the
# injected `type: http` outbound and `DOMAIN-SUFFIX,<host>,MITM` rules, starts
# the loopback MITM proxy in its own process, and the proxy decrypts, masks,
# records and lets the UI page export what it captured.
#
# What is decided automatically, and what is not:
#   * automatic (this script): the injected kernel rules (global capture-all
#     rule) and outbound, the loopback listener of the extension process, a
#     decrypted exchange with a masked header and body files, the
#     "kernel -> proxy" hop (a browser request), the exported document, body
#     cleanup, the persisted switch and the port release after a VPN stop;
#   * manual (written to mitm-manual-steps.txt, never counted as passed here):
#     trusting the CA in system settings, opening a page in a browser or app
#     and reading the record in the capture page.
#
# The script never fakes success: without a device (or with the screen locked,
# or without external network for the https exchanges) it is `blocked`, exit 2.
# It restores the capture preferences and the tunnel state it found.
#
# Usage (device):
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\device\96-mitm-device.ps1 `
#       -BundleName com.aquascope.app -Secret <secret>
param(
    [string]$HdcPath = '',
    [string]$BundleName = '',
    [string]$Secret = '',
    [string]$EvidenceDir = '',
    [int]$LocalPort = 19090,
    [int]$MitmLocalPort = 19099,
    [int]$DeviceMitmPort = 8899,
    [string]$MitmHost = 'example.com',
    [string]$ProbeUrl = 'https://example.com/',
    [int]$Exchanges = 3,
    [int]$TimeoutSec = 180
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root $root -Label 'mitm-device' }
New-Item -ItemType Directory -Force -Path $EvidenceDir | Out-Null
$item = 'mitm-device'

$script:checks = New-Object System.Collections.Generic.List[object]
$script:failures = New-Object System.Collections.Generic.List[string]
$script:blockers = New-Object System.Collections.Generic.List[string]
$script:evidence = New-Object System.Collections.Generic.List[string]

function Add-Check([string]$Name, [string]$Status, [string]$Detail) {
    $script:checks.Add([ordered]@{ name = $Name; status = $Status; detail = $Detail })
    Write-Output ('   {0,-36} {1,-7} {2}' -f $Name, $Status, $Detail)
}
function Judge([string]$Name, [string[]]$Problems, [string]$PassDetail) {
    if ($Problems.Count -gt 0) {
        $script:failures.Add(($Name + ': ' + ($Problems -join '; ')))
        Add-Check $Name 'fail' ($Problems -join '; ')
    } else {
        Add-Check $Name 'pass' $PassDetail
    }
}
function Save-Evidence([string]$Name, [string]$Text) {
    $path = Join-Path $EvidenceDir $Name
    [System.IO.File]::WriteAllText($path, $Text, (New-Object System.Text.UTF8Encoding($false)))
    $script:evidence.Add($path)
    return $path
}

# The steps only a person can do. They are written to the evidence directory on
# every run, pass or not, so a later reader sees what is still open.
$manualSteps = @(
    'MITM manual steps (not decided by 96-mitm-device.ps1; record each with a screenshot or pulled file)',
    '',
    'D2  Open the capture page (deep link: aa start -b <bundle> -a EntryAbility -U aquascope://mitm),',
    '    open "证书向导", tap "导出 CA…" and save aquascope-mitm-ca.pem.',
    '    Evidence: the page screenshot and the saved file.',
    'D3  Settings > 隐私和安全 > 证书与凭据 (or search "证书") > 从存储设备安装 > CA 证书, pick the saved',
    '    file and confirm. The app never installs the CA itself.',
    '    Evidence: screenshot of the user CA list showing "Aquascope MITM CA" and the settings confirmation.',
    'D5  With the VPN running, open https://example.com in a browser or an app, then look at the capture page:',
    '    a decrypted record for example.com with "解密", status 200, and a readable response body.',
    '    Evidence: page screenshot of the record and its body preview.',
    'D6  Select the record, tap "导出选中", pull files/mihomo/mitm/exports/<id>.json.',
    '    Evidence: the pulled JSON (exportedAt/record/requestBody/responseBody, no PRIVATE KEY).',
    'D7  Tap "清空 body", confirm older body files are gone and the newest ones remain.',
    '    Evidence: hdc shell ls of files/mihomo/mitm/capture before and after.',
    'D8  Stop the VPN from the app, confirm 127.0.0.1:8899 no longer accepts connections and that the',
    '    capture switch is still set after the next start.',
    'D9  If the browser or an app refuses the certificate, record exactly that ("only works where the user',
    '    CA is trusted"); the scope statement must follow the observation, never the other way round.'
)

function Write-ManualSteps {
    Save-Evidence 'mitm-manual-steps.txt' ($manualSteps -join "`r`n") | Out-Null
}

function Restore-Device($Hdc, $Original, [bool]$WasRunning) {
    $problems = @()
    # $tunnelUp tracks what this script left behind; $WasRunning is what it found.
    $tunnelUp = $script:tunnelUp
    if ($null -ne $Original -and $Original.ContainsKey('enabled')) {
        $hosts = [string]$Original['hosts']
        if ($hosts -eq 'none') { $hosts = '' }
        $mode = 'mitm-off'
        if ([string]$Original['enabled'] -eq 'true') { $mode = 'mitm-on' }
        $restored = Invoke-MihomoDevCommand -Hdc $Hdc -BundleName $BundleName -Mode $mode -AnswerMarkers @('mitm-prefs') -Parameters @{ mitmHosts = $hosts } -TimeoutSec 15
        if (-not $restored.Ok) { $problems += 'the capture preferences could not be restored' }
    }
    if ($WasRunning) {
        # A tunnel that is up still carries the test routes, and one this script
        # stopped has to come back: either way a fresh start applies the
        # restored preferences.
        $again = Start-MihomoDebug -Hdc $Hdc -BundleName $BundleName -TimeoutSec 40
        if (-not $again.Ready) { $problems += ('the tunnel did not come back after the run: ' + $again.Reason) }
    } else {
        if ($tunnelUp) {
            Invoke-Hdc -Hdc $Hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', 'stop') | Out-Null
        }
        Invoke-Hdc -Hdc $Hdc -Arguments @('fport', "tcp:$MitmLocalPort", "tcp:$DeviceMitmPort") | Out-Null
        $deadline = (Get-Date).AddSeconds(20)
        while ((Get-Date) -lt $deadline -and (Test-LoopbackPortOpen -Port $MitmLocalPort -TimeoutMs 1000)) { Start-Sleep -Milliseconds 500 }
        Invoke-Hdc -Hdc $Hdc -Arguments @('fport', 'rm', "tcp:$MitmLocalPort", "tcp:$DeviceMitmPort") | Out-Null
        if (Test-LoopbackPortOpen -Port $MitmLocalPort -TimeoutMs 1000) { $problems += 'the MITM listener is still up after the stop' }
    }
    return ,$problems
}

function Finish([string]$Status, [string]$Reason) {
    $summary = [ordered]@{
        item     = $item
        at       = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')
        host     = $MitmHost
        checks   = $script:checks.ToArray()
        manual   = 'see mitm-manual-steps.txt (CA trust D3, page/UI D5-D8): not decided by this script'
        evidence = $script:evidence.ToArray()
    }
    $checksPath = Write-EvidenceJson -Dir $EvidenceDir -Name 'mitm-checks.json' -Value $summary
    # ToArray(), not @(): Windows PowerShell 5.1 rejects @() around a generic
    # List[object] inside a hashtable with "Argument types do not match".
    $result = New-ItemResult -Item $item -Status $Status -Reason $Reason -Evidence (@($checksPath) + $script:evidence.ToArray())
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
}

$hdc = ''
$original = $null
$wasRunning = $false
# What this script currently leaves running (the restore below relies on it).
$script:tunnelUp = $false
$mitmForward = $false
$fatal = ''
try {
    $hdc = Resolve-Hdc -HdcPath $HdcPath
    $targets = @()
    if ($hdc) { $targets = Get-HdcTargets -Hdc $hdc }
    $prereq = Assert-DevicePrerequisites -Item $item -Dir $EvidenceDir -Hdc $hdc -Targets $targets -BundleName $BundleName
    if ($prereq -ne 0) { exit $prereq }
    if ((Assert-MihomoAbility -Item $item -Dir $EvidenceDir -Hdc $hdc -BundleName $BundleName) -ne 0) { exit 2 }

    Write-Output ("MITM_DEVICE_HOST serial={0} bundle={1} host={2}" -f $targets[0], $BundleName, $MitmHost)
    Write-ManualSteps

    # The host HAP and the installed bundle are recorded, not judged: the
    # fingerprint ties this run to a build, it cannot prove what is installed.
    $hap = Join-Path $repoRoot 'build\native-delivery\Debug\entry-default-signed.hap'
    $artifact = [ordered]@{ hap = ''; bytes = 0; sha256 = ''; installed = @() }
    if (Test-Path -LiteralPath $hap) {
        $artifact.hap = $hap
        $artifact.bytes = (Get-Item -LiteralPath $hap).Length
        $artifact.sha256 = (Get-FileHash -LiteralPath $hap -Algorithm SHA256).Hash.ToLower()
    }
    $dump = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'bm', 'dump', '-n', $BundleName)
    $artifact.installed = @($dump.Lines | Where-Object { $_ -match '"(versionName|versionCode|appIdentifier)"' } | ForEach-Object { $_.Trim() })
    $artifactPath = Write-EvidenceJson -Dir $EvidenceDir -Name 'mitm-artifact.json' -Value $artifact
    $script:evidence.Add($artifactPath)
    Add-Check 'artifact recorded' 'pass' ('hap sha256={0} installed={1}' -f $artifact.sha256, ($artifact.installed -join ' '))

    # Was a tunnel running before this item? 401 means the controller answered.
    Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort -RemotePort 9090 | Out-Null
    Invoke-Hdc -Hdc $hdc -Arguments @('fport', "tcp:$LocalPort", 'tcp:9090') | Out-Null
    $probe = Invoke-Controller -Port $LocalPort -Secret 'not-the-secret' -Path '/version' -TimeoutSec 3
    $wasRunning = $probe.Status -ne 0
    $script:tunnelUp = $wasRunning
    Add-Check 'tunnel state on entry' 'pass' $(if ($wasRunning) { 'a tunnel was running: it is restored afterwards' } else { 'no tunnel was running: it is left stopped' })

    # A fresh kernel start yields the controller secret.
    $started = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
    if (-not $started.Ready) {
        $script:blockers.Add('the debug start produced no ready marker: ' + $started.Reason)
        Add-Check 'debug start' 'blocked' $started.Reason
    } else {
        $Secret = $started.Secret
        $script:tunnelUp = $true
        Invoke-Hdc -Hdc $hdc -Arguments @('fport', "tcp:$LocalPort", 'tcp:9090') | Out-Null
        Add-Check 'debug start' 'pass' 'fresh kernel ready marker seen'

        # --- preferences -----------------------------------------------------------
        $prefs = Invoke-MihomoDevCommand -Hdc $hdc -BundleName $BundleName -Mode 'mitm-prefs' -AnswerMarkers @('mitm-prefs')
        if (-not $prefs.Ok) {
            $script:failures.Add('the debug entry did not answer mitm-prefs')
            Add-Check 'capture preferences read' 'fail' 'no mitm-prefs answer'
        } else {
            $original = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $prefs.Lines -Marker 'mitm-prefs')
            Add-Check 'capture preferences read' 'pass' ('found enabled={0} hosts={1}' -f $original['enabled'], $original['hosts'])
        }

        $on = Invoke-MihomoDevCommand -Hdc $hdc -BundleName $BundleName -Mode 'mitm-on' -AnswerMarkers @('mitm-prefs')
        $onFields = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $on.Lines -Marker 'mitm-prefs')
        $onProblems = @()
        if (-not $on.Ok) { $onProblems += 'no answer to mitm-on' }
        if ([string]$onFields['enabled'] -ne 'true') { $onProblems += ('enabled={0}' -f $onFields['enabled']) }
        Judge 'capture enabled (all hosts)' $onProblems 'enabled=true, no host allow-list needed'

        # The extension reads the preferences when it starts the kernel.
        $restarted = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
        if (-not $restarted.Ready) {
            $script:blockers.Add('the tunnel did not come back with capture enabled: ' + $restarted.Reason)
            Add-Check 'vpn restarted with capture on' 'blocked' $restarted.Reason
        } else {
            $Secret = $restarted.Secret
            $script:tunnelUp = $true
            Add-Check 'vpn restarted with capture on' 'pass' 'fresh kernel ready marker seen'

            # --- kernel rules and outbound ----------------------------------------------
            $rules = Invoke-Controller -Port $LocalPort -Secret $Secret -Path '/rules' -TimeoutSec 8
            if ($rules.Status -ne 200) {
                $script:blockers.Add('the controller did not answer /rules (status={0})' -f $rules.Status)
                Add-Check 'kernel rules' 'blocked' ('GET /rules status={0}' -f $rules.Status)
            } else {
                Save-Evidence 'rules.json' $rules.Body | Out-Null
                $rulesVerdict = Test-MitmRules -Body $rules.Body -MitmHost $MitmHost
                Judge 'kernel rules' $rulesVerdict.Problems ('{0} rules, {1} to MITM, MATCH last={2}' -f $rulesVerdict.Total, $rulesVerdict.MitmRules, $rulesVerdict.MatchLast)
            }
            $proxies = Invoke-Controller -Port $LocalPort -Secret $Secret -Path '/proxies' -TimeoutSec 8
            if ($proxies.Status -ne 200) {
                $script:blockers.Add('the controller did not answer /proxies (status={0})' -f $proxies.Status)
                Add-Check 'kernel outbound' 'blocked' ('GET /proxies status={0}' -f $proxies.Status)
            } else {
                Save-Evidence 'proxies.json' $proxies.Body | Out-Null
                $proxiesVerdict = Test-MitmProxies -Body $proxies.Body
                Judge 'kernel outbound' $proxiesVerdict.Problems ('MITM outbound loaded, type={0}' -f $proxiesVerdict.Type)
            }

            # --- persistence across the restart -------------------------------------------
            $again = Invoke-MihomoDevCommand -Hdc $hdc -BundleName $BundleName -Mode 'mitm-prefs' -AnswerMarkers @('mitm-prefs')
            $againFields = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $again.Lines -Marker 'mitm-prefs')
            $persistProblems = @()
            if ([string]$againFields['enabled'] -ne 'true') {
                $persistProblems += ('after the restart: enabled={0}' -f $againFields['enabled'])
            }
            Judge 'capture switch persisted' $persistProblems 'survived the VPN restart'

            # --- loopback listener of the extension process -------------------------------
            Invoke-Hdc -Hdc $hdc -Arguments @('fport', "tcp:$MitmLocalPort", "tcp:$DeviceMitmPort") | Out-Null
            $mitmForward = $true
            $open = Test-LoopbackPortOpen -Port $MitmLocalPort
            $listenProblems = @()
            if (-not $open) { $listenProblems += ('nothing accepts connections on 127.0.0.1:{0} (forwarded to the device port {1})' -f $MitmLocalPort, $DeviceMitmPort) }
            Judge 'loopback listener up' $listenProblems ('127.0.0.1:{0} accepts connections' -f $DeviceMitmPort)

            # --- the CA the proxy generated ----------------------------------------------
            # The ca directory is 0700 inside the app sandbox, so `hdc shell find/cat`
            # gets Permission denied. Read it through the DEBUG-only dev entry, which
            # runs in the app process and logs the certificate body (never ca.key) in
            # base64 chunks below hilog's line limit.
            $caRun = Invoke-MihomoDevCommand -Hdc $hdc -BundleName $BundleName -Mode 'mitm-ca' -AnswerMarkers @('mitm-ca') -TimeoutSec 20
            Save-Evidence 'mitm-ca.txt' (($caRun.Lines -join "`r`n") + "`r`n") | Out-Null
            $caProblems = @()
            $pem = ''
            if (-not $caRun.Ok) {
                $caProblems += 'the debug entry did not answer mitm-ca'
            } else {
                $caFinal = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $caRun.Lines -Marker 'mitm-ca')
                $caParts = 0
                if ($caFinal.ContainsKey('parts')) { $caParts = [int]$caFinal['parts'] }
                if ([string]$caFinal['exists'] -ne 'true' -or $caParts -le 0) {
                    $caProblems += 'no ca.crt under a mitm/ca directory of the app sandbox'
                } else {
                    $chunks = @{}
                    foreach ($line in $caRun.Lines) {
                        if ($line -match 'mihomo-dev mitm-ca-part=(\d+) data=([^ ]+)') {
                            $chunks[[int]$Matches[1]] = $Matches[2]
                        }
                    }
                    $body = ''
                    for ($ci = 0; $ci -lt $caParts; $ci++) {
                        if ($chunks.ContainsKey($ci)) { $body += $chunks[$ci] }
                    }
                    if ($body.Length -eq 0) {
                        $caProblems += 'the mitm-ca answer carried no PEM chunks'
                    } else {
                        $wrapped = ''
                        for ($wi = 0; $wi -lt $body.Length; $wi += 64) {
                            $wrapped += $body.Substring($wi, [Math]::Min(64, $body.Length - $wi)) + "`n"
                        }
                        $pem = "-----BEGIN CERTIFICATE-----`n" + $wrapped + "-----END CERTIFICATE-----`n"
                        $caVerdict = Test-MitmCaCertificate -Pem $pem
                        $caProblems = @($caVerdict.Problems)
                        if ($caVerdict.Fingerprint.Length -gt 0) {
                            Save-Evidence 'ca-fingerprint.txt' ('sha256 ' + $caVerdict.Fingerprint + ' mitm/ca/ca.crt (debug mitm-ca)') | Out-Null
                        }
                    }
                }
            }
            $caFile = ''
            if ($pem.Length -gt 0) { $caFile = Save-Evidence 'ca.crt' $pem }
            Judge 'ca certificate' $caProblems 'PEM certificate present, no private key'

            # --- decrypted exchanges through the forwarded port -----------------------------
            $exchangeProblem = ''
            $exchangePass = ''
            if ($caProblems.Count -eq 0) {
                $curlLog = New-Object System.Collections.Generic.List[string]
                $bodyFile = Join-Path $EvidenceDir 'exchange-body.html'
                # Native stderr would be a terminating error under EAP=Stop.
                $previousEap = $ErrorActionPreference
                $ErrorActionPreference = 'Continue'
                try {
                for ($i = 1; $i -le $Exchanges; $i++) {
                    $code = & curl.exe -s -x "http://127.0.0.1:$MitmLocalPort" --ssl-no-revoke --cacert $caFile --max-time 40 -H 'Authorization: Bearer mitm-device-acceptance' -o $bodyFile -w '%{http_code}' $ProbeUrl 2>&1
                    $curlExit = $LASTEXITCODE
                    $curlLog.Add(('exchange {0}: http={1} curlExit={2}' -f $i, "$code", $curlExit))
                    if ("$code" -eq '000') { $exchangeProblem = 'blocked'; break }
                    if ("$code" -ne '200') { $exchangeProblem = 'fail'; break }
                }
                }
                finally {
                    $ErrorActionPreference = $previousEap
                }
                Save-Evidence 'exchange-curl.txt' ($curlLog -join "`r`n") | Out-Null
                if ($exchangeProblem -eq 'blocked') {
                    $script:blockers.Add('external https is unavailable through the device (curl could not complete the exchange)')
                    Add-Check 'decrypted exchange (proxy port)' 'blocked' ($curlLog -join ' | ')
                } elseif ($exchangeProblem -eq 'fail') {
                    $detail = $curlLog -join ' | '
                    if (Test-Path -LiteralPath $bodyFile) {
                        $detail += ' body=' + ((Get-Content -LiteralPath $bodyFile -Raw -ErrorAction SilentlyContinue) -replace '\s+', ' ').Substring(0, [Math]::Min(200, ((Get-Content -LiteralPath $bodyFile -Raw) -replace '\s+', ' ').Length))
                    }
                    $script:failures.Add('decrypted exchange (proxy port): ' + $detail)
                    Add-Check 'decrypted exchange (proxy port)' 'fail' $detail
                } else {
                    $script:evidence.Add($bodyFile)
                    Add-Check 'decrypted exchange (proxy port)' 'pass' ('{0} exchanges through the proxy returned 200' -f $Exchanges)
                }
            } else {
                Add-Check 'decrypted exchange (proxy port)' 'fail' 'skipped: no trusted CA to present to curl'
                $script:failures.Add('decrypted exchange (proxy port): skipped, CA unusable')
            }

            # --- the record as the capture page sees it -------------------------------------
            $state = Invoke-MihomoDevCommand -Hdc $hdc -BundleName $BundleName -Mode 'mitm-state' -AnswerMarkers @('mitm-state', 'mitm-record') -Parameters @{ mitmHost = $MitmHost }
            Save-Evidence 'mitm-state.txt' (($state.Lines -join "`r`n") + "`r`n") | Out-Null
            $fields = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $state.Lines -Marker 'mitm-record')
            $firstStartedAt = -1L
            if ($fields.ContainsKey('startedAt')) { $firstStartedAt = [long]$fields['startedAt'] }
            if ($exchangeProblem -eq '') {
                $recordVerdict = Test-MitmRecord -Fields $fields -MitmHost $MitmHost
                Judge 'decrypted record (page view)' $recordVerdict.Problems ('record {0} {1} {2} status={3} masked={4} respBody={5}' -f $fields['id'], $fields['method'], $fields['host'], $fields['status'], $fields['authMasked'], $fields['respBody'])
            } else {
                Add-Check 'decrypted record (page view)' 'blocked' 'not judged: the exchange did not run'
            }

            # --- the kernel -> proxy hop: a third-party https request through the TUN -----------
            # The VPN config excludes this app's own package (`blockedApplications`), so an
            # in-app request never enters the tunnel. A third-party app does: launch the
            # system browser on the probe URL and wait for a NEW record for the host. Without
            # a user-trusted CA the browser refuses the proxy certificate; the proxy still
            # records that refused handshake, which proves the kernel -> proxy hop.
            $beforeHop = Invoke-MihomoDevCommand -Hdc $hdc -BundleName $BundleName -Mode 'mitm-state' -AnswerMarkers @('mitm-state', 'mitm-record') -Parameters @{ mitmHost = $MitmHost }
            $beforeHopFields = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $beforeHop.Lines -Marker 'mitm-record')
            $beforeHopStartedAt = -1L
            if ($beforeHopFields.ContainsKey('startedAt')) { $beforeHopStartedAt = [long]$beforeHopFields['startedAt'] }
            # A unique query string keeps the browser from answering from its
            # cache or reusing an already-open tab: a repeat visit can finish
            # without any network request, which would leave the hop unproven.
            $browserSep = if ($ProbeUrl.Contains('?')) { '&' } else { '?' }
            $browserUrl = $ProbeUrl + $browserSep + 'aquascope_probe=' + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            $browser = Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', 'com.huawei.hmos.browser', '-a', 'MainAbility', '-U', $browserUrl)
            Save-Evidence 'mitm-browser.txt' (@(
                ('browser start url={0} exit={1}' -f $browserUrl, $browser.ExitCode),
                (($browser.Lines -join "`r`n"))
            ) -join "`r`n") | Out-Null
            # Give the browser time to load the page before the first dev command:
            # bringing the app's UIAbility forward immediately can background the
            # browser before it has issued the request.
            Start-Sleep -Seconds 8
            $hopProblems = @()
            $hopDetail = ''
            $fieldsAfter = @{}
            $afterLines = @()
            $hopDeadline = (Get-Date).AddSeconds(35)
            while ((Get-Date) -lt $hopDeadline) {
                Start-Sleep -Milliseconds 1500
                $after = Invoke-MihomoDevCommand -Hdc $hdc -BundleName $BundleName -Mode 'mitm-state' -AnswerMarkers @('mitm-state', 'mitm-record') -Parameters @{ mitmHost = $MitmHost } -TimeoutSec 15
                $afterLines = @($after.Lines)
                $candidate = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $after.Lines -Marker 'mitm-record')
                if ($candidate.ContainsKey('id')) {
                    $candidateStartedAt = -1L
                    if ($candidate.ContainsKey('startedAt')) { $candidateStartedAt = [long]$candidate['startedAt'] }
                    if ($candidateStartedAt -gt $beforeHopStartedAt) {
                        $fieldsAfter = $candidate
                        break
                    }
                }
            }
            Save-Evidence 'mitm-hop.txt' (($afterLines -join "`r`n") + "`r`n") | Out-Null
            if ($fieldsAfter.Count -eq 0) {
                $hopProblems += 'no new record for the host after the browser opened the probe URL: third-party traffic did not reach the proxy'
            } else {
                $hopVerdict = Test-MitmRecord -Fields $fieldsAfter -MitmHost $MitmHost -AllowRefused -AllowUnmasked
                $hopProblems = @($hopVerdict.Problems)
                if ($hopVerdict.Refused) {
                    $hopDetail = 'kernel -> proxy hop proven; the browser refused the proxy certificate (CA not trusted yet - D3 still manual)'
                } else {
                    $hopDetail = 'decrypted through the kernel (the browser trusted the CA)'
                }
            }
            Judge 'kernel -> proxy hop (browser request)' $hopProblems $hopDetail

            # --- export ----------------------------------------------------------------------
            $exportRun = Invoke-MihomoDevCommand -Hdc $hdc -BundleName $BundleName -Mode 'mitm-export' -AnswerMarkers @('mitm-export') -Parameters @{ mitmHost = $MitmHost }
            $exportFields = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $exportRun.Lines -Marker 'mitm-export')
            $exportProblems = @()
            $exportJson = ''
            if (-not $exportRun.Ok -or [string]$exportFields['ok'] -ne 'true') {
                $exportProblems += ('export answered ok={0} error={1}' -f $exportFields['ok'], $exportFields['error'])
            } else {
                # The export file is 0600 in the app sandbox, so `hdc shell cat` gets
                # Permission denied; the dev entry logs the document as base64 chunks.
                $exportParts = 0
                if ($exportFields.ContainsKey('parts')) { $exportParts = [int]$exportFields['parts'] }
                $exportChunks = @{}
                foreach ($line in $exportRun.Lines) {
                    if ($line -match 'mihomo-dev mitm-export-part=(\d+) data=([^ ]+)') {
                        $exportChunks[[int]$Matches[1]] = $Matches[2]
                    }
                }
                $exportB64 = ''
                for ($ei = 0; $ei -lt $exportParts; $ei++) {
                    if ($exportChunks.ContainsKey($ei)) { $exportB64 += $exportChunks[$ei] }
                }
                if ($exportParts -le 0 -or $exportB64.Length -eq 0) {
                    $exportProblems += 'the mitm-export answer carried no document chunks'
                } else {
                    try {
                        $exportJson = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($exportB64))
                    } catch {
                        $exportProblems += 'the exported document chunks are not valid base64'
                    }
                    if ($exportJson.Length -gt 0) {
                        $exportVerdict = Test-MitmExportDocument -Json $exportJson -MitmHost $MitmHost
                        $exportProblems = @($exportVerdict.Problems)
                    }
                }
            }
            if ($exportJson.Length -gt 0) { Save-Evidence 'export.json' ($exportJson + "`n") | Out-Null }
            Judge 'exported document' $exportProblems ('exportedAt/record/requestBody/responseBody present, bytes={0}' -f $exportFields['bytes'])

            # --- body cleanup -------------------------------------------------------------------
            # Sample right before `mitm-clean` instead of reusing the pre-export
            # snapshot: under global capture-all, ring eviction can drop older
            # body files while the export chunks are being transferred.
            $preClean = Invoke-MihomoDevCommand -Hdc $hdc -BundleName $BundleName -Mode 'mitm-state' -AnswerMarkers @('mitm-state') -Parameters @{ mitmHost = $MitmHost } -TimeoutSec 15
            $beforeFields = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $preClean.Lines -Marker 'mitm-state')
            if (-not $beforeFields.ContainsKey('bodies')) {
                $beforeFields = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $after.Lines -Marker 'mitm-state')
            }
            $bodiesBefore = [int]$beforeFields['bodies']
            $clean = Invoke-MihomoDevCommand -Hdc $hdc -BundleName $BundleName -Mode 'mitm-clean' -AnswerMarkers @('mitm-clean') -Parameters @{ mitmKeep = '1' }
            $cleanFields = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $clean.Lines -Marker 'mitm-clean')
            $last = Invoke-MihomoDevCommand -Hdc $hdc -BundleName $BundleName -Mode 'mitm-state' -AnswerMarkers @('mitm-state', 'mitm-record') -Parameters @{ mitmHost = $MitmHost }
            $lastFields = Get-MitmDevFields -Line (Get-MitmDevLine -Lines $last.Lines -Marker 'mitm-state')
            $cleanVerdict = Test-MitmBodyCleanup -Before $bodiesBefore -After ([int]$lastFields['bodies']) -Removed ([int]$cleanFields['removed']) -Keep 1
            Judge 'body cleanup' $cleanVerdict.Problems ('bodies {0} -> {1}, removed={2}' -f $bodiesBefore, $lastFields['bodies'], $cleanFields['removed'])

            # --- stop releases the port ----------------------------------------------------------
            Remove-ForwardedPort -Hdc $hdc -LocalPort $MitmLocalPort -RemotePort $DeviceMitmPort | Out-Null
            $mitmForward = $false
            Invoke-Hdc -Hdc $hdc -Arguments @('shell', 'aa', 'start', '-b', $BundleName, '-a', 'EntryAbility', '--ps', 'mihomoDev', 'stop') | Out-Null
            $deadline = (Get-Date).AddSeconds(25)
            $stillUp = $true
            while ((Get-Date) -lt $deadline) {
                Start-Sleep -Milliseconds 700
                $controller = Invoke-Controller -Port $LocalPort -Secret $Secret -Path '/version' -TimeoutSec 2
                if ($controller.Status -eq 0) { $stillUp = $false; break }
            }
            $stopProblems = @()
            if ($stillUp) { $stopProblems += 'the controller still answers 25 s after the VPN stop' }
            Judge 'vpn stop releases the proxy' $stopProblems 'controller gone after the stop'
            $script:tunnelUp = $stillUp
        }
    }
}
catch {
    $fatal = $_.Exception.Message
    Write-Output ('MITM_DEVICE_ERROR ' + $fatal)
    $script:failures.Add($fatal)
}
finally {
    if ($hdc -ne '' -and $mitmForward) { Remove-ForwardedPort -Hdc $hdc -LocalPort $MitmLocalPort -RemotePort $DeviceMitmPort | Out-Null }
    if ($hdc -and $null -ne $original) {
        try {
            $restoreProblems = Restore-Device $hdc $original $wasRunning
            foreach ($problem in $restoreProblems) { $script:failures.Add('restore: ' + $problem) }
            if ($restoreProblems.Count -eq 0) { Add-Check 'device restored' 'pass' ('preferences enabled={0} hosts={1}; tunnel {2}' -f $original['enabled'], $original['hosts'], $(if ($wasRunning) { 'restarted' } else { 'stopped' })) }
            else { Add-Check 'device restored' 'fail' ($restoreProblems -join '; ') }
        } catch {
            $script:failures.Add('restore: ' + $_.Exception.Message)
            Add-Check 'device restored' 'fail' $_.Exception.Message
        }
    }
    if ($hdc -ne '') { Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort -RemotePort 9090 | Out-Null }
}

$passed = @($script:checks | Where-Object { $_['status'] -eq 'pass' }).Count
$failed = @($script:checks | Where-Object { $_['status'] -eq 'fail' }).Count
$blocked = @($script:checks | Where-Object { $_['status'] -eq 'blocked' }).Count
$summary = 'auto checks: {0} pass / {1} fail / {2} blocked; manual items (CA trust, page UI) are listed in mitm-manual-steps.txt and not decided here' -f $passed, $failed, $blocked
Write-Output ''
Write-Output ('item                 status   detail')
foreach ($check in $script:checks) {
    $detail = [string]$check['detail']
    if ($detail.Length -gt 110) { $detail = $detail.Substring(0, 107) + '...' }
    Write-Output ('{0,-36} {1,-8} {2}' -f $check['name'], $check['status'], $detail)
}
if ($script:failures.Count -gt 0) {
    Finish 'fail' ('MITM_DEVICE_FAILED ' + $summary + ' | ' + ($script:failures -join ' | '))
    Write-Output ('MITM_DEVICE_FAILED failed={0}' -f $script:failures.Count)
    exit 1
}
if ($script:blockers.Count -gt 0 -or $blocked -gt 0) {
    Finish 'blocked' ('MITM_DEVICE_BLOCKED ' + $summary + ' | ' + ($script:blockers -join ' | '))
    Write-Output ('MITM_DEVICE_BLOCKED blocked={0}' -f $blocked)
    exit 2
}
if ($fatal -ne '') {
    Finish 'fail' ('MITM_DEVICE_FAILED ' + $fatal)
    Write-Output ('MITM_DEVICE_FAILED ' + $fatal)
    exit 1
}
Finish 'pass' ('MITM_DEVICE_OK ' + $summary)
Write-Output 'MITM_DEVICE_OK'
exit 0
