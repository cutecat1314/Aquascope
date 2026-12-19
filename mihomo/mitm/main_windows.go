//go:build windows

package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"strings"
	"time"
)

// main is a host-only harness: it starts the proxy, waits for -for, then dumps
// captured records as JSONL. Device builds use exports.go instead.
func main() {
	listen := flag.String("listen", "127.0.0.1:8917", "loopback listen address")
	caDir := flag.String("ca", "", "CA directory")
	captureDir := flag.String("capture", "", "captured body directory")
	allow := flag.String("allow", "", "comma separated host patterns (empty = all)")
	scriptsDir := flag.String("scripts", "", "hook script snapshot directory")
	upstreamCA := flag.String("upstream-ca", "", "comma separated PEM/DER files or directories added to the origin trust pool")
	upstream := flag.String("upstream", "", "HTTP/SOCKS5 proxy the origin leg of decrypted traffic travels through (default: direct)")
	runFor := flag.Duration("for", 20*time.Second, "how long to accept traffic")
	stopFile := flag.String("stop-file", "", "dump the records and exit once this file exists")
	// -origin and -relay run the local origin and the local HTTP CONNECT relay
	// of verify-mitm-upstream-host.ps1 instead of a proxy.
	originMode := flag.Bool("origin", false, "run the local TLS origin of the upstream-chain scenario")
	originListen := flag.String("origin-listen", "", "-origin: listen address")
	originCertOut := flag.String("cert-out", "", "-origin: where the self-signed certificate is written")
	originHost := flag.String("origin-host", "origin.test", "-origin: name on the certificate")
	relayMode := flag.Bool("relay", false, "run the local HTTP CONNECT relay of the upstream-chain scenario")
	relayListen := flag.String("relay-listen", "", "-relay: listen address")
	relayMap := flag.String("map", "", "-relay: host=host:port entries the relay may dial, comma separated")
	relayRedirect := flag.String("redirect", "", "-relay: chain every tunnel to this proxy address instead")
	relayRefuse := flag.Bool("refuse", false, "-relay: answer 403 to every CONNECT")
	logTo := flag.String("log", "", "-origin/-relay: file that receives one line per request")
	// -h2client turns the harness into the HTTP/2 client of
	// verify-mitm-host.ps1 -Http2 instead of starting a proxy. Every flag must
	// be registered before the single flag.Parse call: defining these after it
	// made `-h2client` fail with "flag provided but not defined".
	h2Client := flag.Bool("h2client", false, "act as the HTTP/2 client of the -Http2 scenario")
	h2Proxy := flag.String("proxy", "", "-h2client: proxy address")
	h2CAFile := flag.String("cafile", "", "-h2client: CA certificate the proxy signs with")
	h2OutDir := flag.String("outdir", "", "-h2client: where the response bodies are stored")
	h2Parallel := flag.Int("parallel", 12, "-h2client: concurrent streams of the burst")
	flag.Parse()

	if *h2Client {
		if *h2Proxy == "" || *h2CAFile == "" || *h2OutDir == "" {
			fmt.Println("ERR -h2client needs -proxy, -cafile and -outdir")
			os.Exit(1)
		}
		if err := runH2Client(*h2Proxy, *h2CAFile, *h2OutDir, *h2Parallel); err != nil {
			fmt.Println("ERR", err)
			os.Exit(1)
		}
		return
	}
	if *originMode {
		if *originListen == "" || *originCertOut == "" {
			fmt.Println("ERR -origin needs -origin-listen and -cert-out")
			os.Exit(1)
		}
		if err := runLocalOrigin(*originListen, *originCertOut, *logTo, *originHost); err != nil {
			fmt.Println("ERR", err)
			os.Exit(1)
		}
		return
	}
	if *relayMode {
		if *relayListen == "" {
			fmt.Println("ERR -relay needs -relay-listen")
			os.Exit(1)
		}
		if err := runLocalRelay(*relayListen, *relayMap, *relayRedirect, *logTo, *relayRefuse); err != nil {
			fmt.Println("ERR", err)
			os.Exit(1)
		}
		return
	}

	cfg := Config{Listen: *listen, CADir: *caDir, CaptureDir: *captureDir, ScriptsDir: *scriptsDir, MaxBodyBytes: 1 << 20}
	cfg.Upstream = *upstream
	for _, part := range strings.Split(*allow, ",") {
		if part = strings.TrimSpace(part); part != "" {
			cfg.AllowHosts = append(cfg.AllowHosts, part)
		}
	}
	for _, part := range strings.Split(*upstreamCA, ",") {
		if part = strings.TrimSpace(part); part != "" {
			cfg.UpstreamCAPaths = append(cfg.UpstreamCAPaths, part)
		}
	}
	p, err := Start(cfg)
	if err != nil {
		fmt.Println("ERR", err)
		os.Exit(1)
	}
	fmt.Println("READY", p.Addr(), "CA", p.CAPath())
	// The window is cut short once the stop file exists, so a scenario that is
	// done early does not wait for -for.
	deadline := time.After(*runFor)
	tick := time.NewTicker(100 * time.Millisecond)
	defer tick.Stop()
	for stopped := false; !stopped; {
		if *stopFile != "" {
			if _, err := os.Stat(*stopFile); err == nil {
				break
			}
		}
		select {
		case <-deadline:
			stopped = true
		case <-tick.C:
		}
	}
	p.Stop()
	enc := json.NewEncoder(os.Stdout)
	for _, rec := range p.Recent(200) {
		_ = enc.Encode(rec)
	}
}
