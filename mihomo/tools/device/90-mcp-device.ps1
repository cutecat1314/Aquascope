# P5 acceptance (device): the Aquascope MCP server drives the on-device kernel.
#
# Chain under test: MCP client -> mcp/dist/index.js (stdio JSON-RPC) ->
# loopback controller forward -> device 127.0.0.1:9090 -> kernel.
#
# The script never fakes success: without a device (and its controller secret) the
# item is reported `blocked`. `-ControllerUrl` switches to host self-test mode:
# the same driver runs against any loopback controller (used to validate this
# script on the PC with the vendored kernel build).
#
# Usage (device):
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\device\90-mcp-device.ps1 `
#       -BundleName com.aquascope.app -Secret <secret>
# Usage (host self-test):
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\device\90-mcp-device.ps1 `
#       -ControllerUrl http://127.0.0.1:9199 -Secret mcp-verify-secret
param(
    [string]$HdcPath = '',
    [string]$BundleName = 'com.aquascope.app',
    [string]$Secret = '',
    [string]$EvidenceDir = '',
    [int]$LocalPort = 19090,
    [int]$DevicePort = 9090,
    [int]$LocalMitmAdminPort = 18898,
    [int]$DeviceMitmAdminPort = 8898,
    [string]$ControllerUrl = '',
    [string]$Subscription = '',
    [string]$DelayUrl = '',
    [int]$TimeoutSec = 180,
    [switch]$Manual
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
if (-not $EvidenceDir) { $EvidenceDir = New-EvidenceDir -Root $root -Label 'mcp-device' }
New-Item -ItemType Directory -Force -Path $EvidenceDir | Out-Null
$item = 'mcp-device'
$hostMode = -not [string]::IsNullOrWhiteSpace($ControllerUrl)

function Write-Item([string]$Status, [string]$Reason) {
    $evidence = @((Join-Path $EvidenceDir 'result-mcp-tools.json'))
    $result = New-ItemResult -Item $item -Status $Status -Reason $Reason -Evidence $evidence
    Write-ItemResult -Dir $EvidenceDir -Result $result | Out-Null
}

try {
    if (-not (Test-Path (Join-Path $repoRoot 'mcp/dist/index.js'))) {
        throw 'mcp/dist/index.js is missing; run npm run build in mcp/ first'
    }
    $node = (Get-Command node.exe -ErrorAction SilentlyContinue)
    if (-not $node) { throw 'node.exe not found on PATH' }

    $hdc = $null
    if ($hostMode) {
        Write-Output ("MCP_DEVICE_MODE host controller={0}" -f $ControllerUrl)
        $version = Invoke-Controller -Port (([uri]$ControllerUrl).Port) -Secret $Secret -Path '/version'
        if (-not $version -or $version.status -ne 200) { throw "host controller unreachable at $ControllerUrl" }
        Write-Output ("MCP_DEVICE_CONTROLLER {0} {1}" -f $ControllerUrl, ($version.summary -as [string]))
    }
    else {
        $hdc = Resolve-Hdc -HdcPath $HdcPath
        if (-not $hdc) {
            Write-Item 'blocked' 'hdc not found; pass -HdcPath or install DevEco'
            exit 2
        }
        if ((Get-HdcTargets -Hdc $hdc).Count -eq 0) {
            Write-Item 'blocked' 'no device attached'
            exit 2
        }
        if ([string]::IsNullOrWhiteSpace($Secret) -and -not $Manual) {
            $started = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
            if ($started.Ready -and -not [string]::IsNullOrWhiteSpace($started.Secret)) { $Secret = $started.Secret }
            else { Write-Output ("DEBUG_START_FAILED " + $started.Reason) }
        }
        if ([string]::IsNullOrWhiteSpace($Secret)) {
            Write-Item 'blocked' 'controller secret missing (pass -Secret or -Manual after reading it in the app)'
            exit 2
        }
        Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort -RemotePort $DevicePort | Out-Null
        $forward = Invoke-Hdc -Hdc $hdc -Arguments @('fport', "tcp:$LocalPort", "tcp:$DevicePort")
        Write-Output ("MCP_DEVICE_FPORT tcp:{0} -> tcp:{1}: {2}" -f $LocalPort, $DevicePort, (($forward.Lines -join ' ').Trim()))
        Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalMitmAdminPort -RemotePort $DeviceMitmAdminPort | Out-Null
        Invoke-Hdc -Hdc $hdc -Arguments @('fport', "tcp:$LocalMitmAdminPort", "tcp:$DeviceMitmAdminPort") | Out-Null
        $version = Invoke-Controller -Port $LocalPort -Secret $Secret -Path '/version'
        # Policy-persistence stops the kernel on purpose, so an earlier item can
        # leave the VPN down; bring it back instead of blaming the operator.
        if ((-not $version -or $version.status -ne 200) -and -not $Manual) {
            $restarted = Start-MihomoDebug -Hdc $hdc -BundleName $BundleName
            if ($restarted.Ready -and -not [string]::IsNullOrWhiteSpace($restarted.Secret)) {
                $Secret = $restarted.Secret
                Remove-ForwardedPort -Hdc $hdc -LocalPort $LocalPort -RemotePort $DevicePort | Out-Null
                Invoke-Hdc -Hdc $hdc -Arguments @('fport', "tcp:$LocalPort", "tcp:$DevicePort") | Out-Null
                $version = Invoke-Controller -Port $LocalPort -Secret $Secret -Path '/version'
            }
        }
        if (-not $version -or $version.status -ne 200) {
            throw "device controller not reachable through fport tcp:$LocalPort (is the VPN started?)"
        }
        Write-Output ("MCP_DEVICE_CONTROLLER http://127.0.0.1:{0} status={1}" -f $LocalPort, $version.status)
        $ControllerUrl = "http://127.0.0.1:$LocalPort"
    }

    $env:MCP_CONTROLLER_URL = $ControllerUrl
    if (-not $hostMode) {
        $env:MCP_MITM_ADMIN_URL = "http://127.0.0.1:$LocalMitmAdminPort"
    }
    $env:MCP_SECRET = $Secret
    $env:MCP_EVIDENCE_DIR = $EvidenceDir
    if ($Subscription) { $env:MCP_SUBSCRIPTION = $Subscription }
    if ($DelayUrl) { $env:MCP_DELAY_URL = $DelayUrl }

    Push-Location (Join-Path $repoRoot 'mcp')
    try {
        $logPath = Join-Path $EvidenceDir 'mcp-device.log'
        $errPath = Join-Path $EvidenceDir 'mcp-device.err.log'
        # Native stderr is surfaced as NativeCommandError records under EAP=Stop (the MCP
        # server's normal "ready on stdio" line), so relax EAP only around this call and
        # keep stderr in its own file.
        $previousEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $output = & $node.Source 'tools/verify-device.mjs' 2>$errPath | Tee-Object -FilePath $logPath
            $exit = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $previousEap
        }
    }
    finally {
        Pop-Location
    }
    $output | ForEach-Object { Write-Output $_ }
    $stderrText = Get-Content $errPath -ErrorAction SilentlyContinue
    if ($stderrText) { Write-Output ('MCP_DEVICE_STDERR ' + (($stderrText | Select-Object -Last 3) -join ' | ')) }
    Write-EvidenceText -Dir $EvidenceDir -Name 'mcp-device-log.txt' -Lines ((@($output) + @($stderrText)) | Select-Object -Last 40)

    if ($exit -ne 0) {
        Write-Item 'fail' "verify-device.mjs exit=$exit"
        exit 1
    }
    $resultLine = @($output | Where-Object { $_ -match '^RESULT ' }) | Select-Object -Last 1
    Write-Item 'pass' ([string]$resultLine)
    exit 0
}
catch {
    Write-Output ("MCP_DEVICE_ERROR " + $_.Exception.Message)
    Write-Item 'fail' $_.Exception.Message
    exit 1
}
