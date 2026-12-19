# Verify the real integration path used on device: mihomo kernel -> HTTP outbound
# (type: http) -> local MITM proxy -> origin, on the host.
#
# The device runs this exact chain: the kernel's listener accepts the app's
# traffic, the rule engine sends interceptable hosts to a `type: http` outbound
# pointing at the MITM proxy inside the VPN extension process. That hop is not
# covered by verify-mitm-host.ps1 (which talks to the proxy directly) nor by the
# kernel API checks, so a chain break would only show up on device.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/verify-kernel-mitm-host.ps1
#
# Requires: mihomo.exe (vendored kernel build) and mitm-host.exe in build\tmp.
# Prints KERNEL_MITM_HOST_OK / KERNEL_MITM_HOST_FAIL / KERNEL_MITM_HOST_SKIPPED.
param(
    [int]$MitmPort = 18899,
    [int]$KernelPort = 17890,
    [int]$ControllerPort = 19091,
    [int]$RunForSec = 40,
    [int]$SoakSec = 0
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

$kernelExe = Join-Path $root 'build\tmp\mcp-kernel\mihomo.exe'
$mitmExe = Join-Path $root 'build\tmp\mitm-host.exe'
if (-not (Test-Path $kernelExe)) { Write-Host "KERNEL_MITM_HOST_FAIL kernel exe missing: $kernelExe"; exit 1 }
if (-not (Test-Path $mitmExe)) { Write-Host "KERNEL_MITM_HOST_FAIL mitm exe missing: $mitmExe"; exit 1 }

# A local HTTPS origin keeps the chain check independent of the host's network:
# this host sits behind a TUN with fake-ip DNS (198.18.0.0/16), so resolving
# example.com from the proxy process can land on a fake address.
$originSrcDir = Join-Path $root 'build\tmp\chain-origin-src'
$originExe = Join-Path $root 'build\tmp\chain-origin.exe'
$originVersion = 'chain-origin-v2-upstream-ca'
$originStamp = Join-Path $root 'build\tmp\chain-origin.version'
$originCa = Join-Path $root 'build\tmp\chain-origin-ca.pem'
$stampOk = (Test-Path $originStamp) -and ((Get-Content -Raw $originStamp).Trim() -eq $originVersion)
if (-not (Test-Path $originExe) -or -not $stampOk) {
    New-Item -ItemType Directory -Force $originSrcDir | Out-Null
    $goSrc = @'
package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"flag"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"os"
	"time"
)

func main() {
	port := flag.Int("port", 19443, "listen port")
	caOut := flag.String("ca-out", "", "write the self-signed origin certificate (PEM) for the proxy trust list")
	flag.Parse()
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	tpl := x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "chain-origin"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(24 * time.Hour),
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
		DNSNames:     []string{"localhost"},
	}
	der, _ := x509.CreateCertificate(rand.Reader, &tpl, &tpl, &key.PublicKey, key)
	if *caOut != "" {
		if err := os.WriteFile(*caOut, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0600); err != nil {
			panic(err)
		}
	}
	cert := tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
	ln, err := tls.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", *port), &tls.Config{Certificates: []tls.Certificate{cert}})
	if err != nil {
		panic(err)
	}
	fmt.Printf("ORIGIN_READY 127.0.0.1:%d\n", *port)
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		fmt.Fprint(w, "CHAIN-ORIGIN-OK "+r.URL.Path)
	})
	srv := &http.Server{Handler: handler}
	if err := srv.Serve(ln); err != nil {
		panic(err)
	}
}
'@
    [System.IO.File]::WriteAllText((Join-Path $originSrcDir 'main.go'), $goSrc, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText((Join-Path $originSrcDir 'go.mod'), "module chainorigin`n`ngo 1.20`n", (New-Object System.Text.UTF8Encoding($false)))
    $goExe = Join-Path $root 'mihomo\.tools\go\bin\go.exe'
    if (-not (Test-Path $goExe)) { Write-Host 'KERNEL_MITM_HOST_FAIL go toolchain missing'; exit 1 }
    $env:GOCACHE = Join-Path $root 'build\tmp\gocache-origin'
    $env:GOTMPDIR = Join-Path $root 'build\tmp\gotmp-origin'
    $env:TEMP = Join-Path $root 'build\tmp\temp'
    $env:TMP = $env:TEMP
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force $env:GOCACHE, $env:GOTMPDIR, $env:TEMP | Out-Null
    Push-Location $originSrcDir
    try { & $goExe build -o $originExe . 2>&1 | Out-Host } finally { Pop-Location }
    if (-not (Test-Path $originExe)) { Write-Host 'KERNEL_MITM_HOST_FAIL origin build failed'; exit 1 }
    [System.IO.File]::WriteAllText($originStamp, $originVersion, (New-Object System.Text.UTF8Encoding($false)))
}

$originOut = Join-Path $root 'build\tmp\chain-origin.out'
Remove-Item -Force $originCa -ErrorAction SilentlyContinue
$originProc = Start-Process -FilePath $originExe -ArgumentList @('-port', '19443', '-ca-out', $originCa) `
    -RedirectStandardOutput $originOut -PassThru -WindowStyle Hidden
for ($i = 0; $i -lt 40; $i++) {
    if ((Test-Path $originOut) -and (Select-String -Path $originOut -Pattern 'ORIGIN_READY' -Quiet)) { break }
    Start-Sleep -Milliseconds 250
}
if (-not (Select-String -Path $originOut -Pattern 'ORIGIN_READY' -Quiet)) {
    Stop-Process -Id $originProc.Id -Force -ErrorAction SilentlyContinue
    Write-Host 'KERNEL_MITM_HOST_FAIL local origin did not start'
    exit 1
}
if (-not (Test-Path $originCa)) {
    Stop-Process -Id $originProc.Id -Force -ErrorAction SilentlyContinue
    Write-Host 'KERNEL_MITM_HOST_FAIL origin CA file missing'
    exit 1
}

$workDir = Join-Path $root 'build\tmp\kernel-chain'
$caDir = Join-Path $workDir 'ca'
$capDir = Join-Path $workDir 'bodies'
$dataDir = Join-Path $workDir 'kernel-data'
$mitmOut = Join-Path $workDir 'mitm.out'
$kernelLog = Join-Path $workDir 'kernel.log'
$html = Join-Path $workDir 'example.html'
$configPath = Join-Path $workDir 'config.yaml'
Remove-Item -Recurse -Force $workDir -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $caDir, $capDir, $dataDir | Out-Null

$windowSec = $RunForSec + $SoakSec + 15
$mitmArgs = @('-listen', "127.0.0.1:$MitmPort", '-ca', $caDir, '-capture', $capDir,
    '-for', "${windowSec}s", '-allow', '127.0.0.1', '-upstream-ca', $originCa)
$mitmProc = Start-Process -FilePath $mitmExe -ArgumentList $mitmArgs `
    -RedirectStandardOutput $mitmOut -PassThru -WindowStyle Hidden
if (-not $mitmProc) { Write-Host 'KERNEL_MITM_HOST_FAIL mitm start failed'; exit 1 }

for ($i = 0; $i -lt 40; $i++) {
    if ((Test-Path $mitmOut) -and (Select-String -Path $mitmOut -Pattern 'READY' -Quiet)) { break }
    Start-Sleep -Milliseconds 250
}
if (-not (Select-String -Path $mitmOut -Pattern 'READY' -Quiet)) {
    Stop-Process -Id $mitmProc.Id -Force -ErrorAction SilentlyContinue
    Stop-Process -Id $originProc.Id -Force -ErrorAction SilentlyContinue
    Write-Host 'KERNEL_MITM_HOST_FAIL mitm did not become ready'
    exit 1
}

# The kernel only intercepts hosts the rule sends to the http outbound; everything
# else stays DIRECT, so this config isolates the hop under test.
$config = @"
mixed-port: $KernelPort
external-controller: 127.0.0.1:$ControllerPort
log-level: warning
mode: rule
proxies:
  - name: mitm
    type: http
    server: 127.0.0.1
    port: $MitmPort
    skip-cert-verify: true
proxy-groups:
  - name: chain
    type: select
    proxies: [mitm, DIRECT]
rules:
  - MATCH,chain
"@
[System.IO.File]::WriteAllText($configPath, $config, (New-Object System.Text.UTF8Encoding($false)))

$kernelProc = Start-Process -FilePath $kernelExe -ArgumentList @('-d', $dataDir, '-f', $configPath) `
    -RedirectStandardOutput $kernelLog -RedirectStandardError (Join-Path $workDir 'kernel.err.log') `
    -PassThru -WindowStyle Hidden
if (-not $kernelProc) {
    Stop-Process -Id $mitmProc.Id -Force -ErrorAction SilentlyContinue
    Stop-Process -Id $originProc.Id -Force -ErrorAction SilentlyContinue
    Write-Host 'KERNEL_MITM_HOST_FAIL kernel start failed'
    exit 1
}

$ready = $false
for ($i = 0; $i -lt 60; $i++) {
    $code = & curl.exe -s -o NUL -w '%{http_code}' --max-time 2 "http://127.0.0.1:$ControllerPort/version"
    if ($code -eq '200') { $ready = $true; break }
    Start-Sleep -Milliseconds 500
}
if (-not $ready) {
    Stop-Process -Id $kernelProc.Id, $mitmProc.Id -Force -ErrorAction SilentlyContinue
    Stop-Process -Id $originProc.Id -Force -ErrorAction SilentlyContinue
    Write-Host 'KERNEL_MITM_HOST_FAIL kernel controller did not become ready'
    exit 1
}

$problems = New-Object System.Collections.Generic.List[string]
try {
    $code1 = & curl.exe -s -x "http://127.0.0.1:$KernelPort" --ssl-no-revoke `
        --cacert (Join-Path $caDir 'ca.crt') https://127.0.0.1:19443/ -o $html -w '%{http_code}' --max-time 25
    if ($code1 -ne '200') { $problems.Add("curl via kernel=$code1") }
    if (-not (Test-Path $html) -or -not (Select-String -Path $html -Pattern 'CHAIN-ORIGIN-OK' -Quiet)) {
        $problems.Add('origin body missing through chain')
    }
    if ($SoakSec -gt 0) {
        $soakRequests = 0
        $soakFailures = 0
        $failedDetail = New-Object System.Collections.Generic.List[string]
        $soakStart = Get-Date
        $soakDeadline = (Get-Date).AddSeconds($SoakSec)
        while ((Get-Date) -lt $soakDeadline) {
            $code = & curl.exe -s -x "http://127.0.0.1:$KernelPort" --ssl-no-revoke `
                --cacert (Join-Path $caDir 'ca.crt') https://127.0.0.1:19443/ -o NUL -w '%{http_code}' --max-time 20
            $soakRequests++
            if ($code -ne '200') {
                $soakFailures++
                $sec = [int]((Get-Date) - $soakStart).TotalSeconds
                $failedDetail.Add("code=$code at ${sec}s")
                Write-Host ("soak failure: code={0} at {1}s" -f $code, $sec)
            }
            Start-Sleep -Seconds 2
        }
        Write-Host ("soak: requests={0} failures={1}" -f $soakRequests, $soakFailures)
        if ($soakFailures -gt 0) { $problems.Add("soak failures=$soakFailures/$soakRequests (" + ($failedDetail -join '; ') + ')') }
    }
} finally {
    # Keep the MITM harness alive: it flushes its JSONL records when its -for
    # window expires, and killing it first would hide whether the kernel used it.
    Stop-Process -Id $kernelProc.Id -Force -ErrorAction SilentlyContinue
}

# Wait for the -for window to expire so the harness writes its records.
$deadline = (Get-Date).AddSeconds($windowSec + 15)
while ((Get-Date) -lt $deadline) {
    if (-not (Get-Process -Id $mitmProc.Id -ErrorAction SilentlyContinue)) { break }
    Start-Sleep -Milliseconds 500
}
Stop-Process -Id $mitmProc.Id -Force -ErrorAction SilentlyContinue
Stop-Process -Id $originProc.Id -Force -ErrorAction SilentlyContinue
$records = @()
if (Test-Path $mitmOut) {
    $records = @(Get-Content $mitmOut | Select-Object -Skip 1 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}
$hit = @($records | Where-Object { $_.host -like '127.0.0.1*' -and -not $_.tunneled -and $_.status -eq 200 })
if ($hit.Count -lt 1) { $problems.Add("mitm saw no intercepted origin exchange (records=$($records.Count))") }

if ($problems.Count -gt 0) {
    Write-Host ('KERNEL_MITM_HOST_FAIL ' + ($problems -join '; '))
    exit 1
}
Write-Host "KERNEL_MITM_HOST_OK records=$($records.Count) intercepted=$($hit.Count) kernel=$KernelPort mitm=$MitmPort"
exit 0
