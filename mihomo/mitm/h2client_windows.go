//go:build windows

package main

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// h2Result is one H2RESULT line of the h2client: what the client observed for
// one exchange (or for the concurrent burst).
type h2Result struct {
	Name   string   `json:"name"`
	Status int      `json:"status"`
	Proto  string   `json:"proto"`
	OK     int      `json:"ok,omitempty"`
	Failed int      `json:"failed,omitempty"`
	Protos []string `json:"protos,omitempty"`
	Err    string   `json:"err,omitempty"`
}

// runH2Client drives the -Http2 scenario of verify-mitm-host.ps1. Windows curl
// is built without HTTP/2, so a Go client that offers only h2 on the proxy leg
// plays the client: the same four exchanges as the curl scenarios, then a
// burst of concurrent requests that share the HTTP/2 connection. Every HTTPS
// exchange reports the protocol the proxy negotiated; a proxy that only speaks
// HTTP/1.1 answers "HTTP/1.1" here and the script fails the scenario.
func runH2Client(proxyAddr, caFile, outDir string, parallel int) error {
	pem, err := os.ReadFile(caFile)
	if err != nil {
		return fmt.Errorf("read CA: %w", err)
	}
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(pem) {
		return errors.New("CA file holds no certificate")
	}
	proxyURL := &url.URL{Scheme: "http", Host: proxyAddr}
	transport := &http.Transport{
		Proxy: http.ProxyURL(proxyURL),
		TLSClientConfig: &tls.Config{
			RootCAs:    roots,
			MinVersion: tls.VersionTLS12,
			NextProtos: []string{"h2"},
		},
		ForceAttemptHTTP2: true,
		// The client sends no Accept-Encoding of its own, like curl in the
		// HTTP/1.1 scenarios, so hooks see the body as it travels.
		DisableCompression: true,
	}
	defer transport.CloseIdleConnections()
	client := &http.Client{
		Transport: transport,
		Timeout:   30 * time.Second,
		// A rewritten 302 is reported, not followed.
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	emit := func(result h2Result) {
		data, _ := json.Marshal(result)
		fmt.Println("H2RESULT", string(data))
	}

	// exchange performs one request and stores status line, headers and body
	// the way curl -D/-o would, so the script's assertions stay shared.
	exchange := func(name, method, target string, body io.Reader, headers map[string]string, saveAs string) {
		result := h2Result{Name: name}
		req, err := http.NewRequest(method, target, body)
		if err != nil {
			result.Err = err.Error()
			emit(result)
			return
		}
		for key, value := range headers {
			req.Header.Set(key, value)
		}
		resp, err := client.Do(req)
		if err != nil {
			result.Err = err.Error()
			emit(result)
			return
		}
		defer resp.Body.Close()
		payload, err := io.ReadAll(resp.Body)
		result.Status = resp.StatusCode
		result.Proto = resp.Proto
		if err != nil {
			result.Err = err.Error()
		}
		var out strings.Builder
		fmt.Fprintf(&out, "HTTP/1.1 %d %s\r\n", resp.StatusCode, http.StatusText(resp.StatusCode))
		for key, values := range resp.Header {
			for _, value := range values {
				fmt.Fprintf(&out, "%s: %s\r\n", key, value)
			}
		}
		out.WriteString("\r\n")
		if writeErr := os.WriteFile(filepath.Join(outDir, saveAs), []byte(out.String()+string(payload)), 0o644); writeErr != nil {
			result.Err = writeErr.Error()
		}
		emit(result)
	}

	const authorization = "Bearer mitm-secret-token"
	exchange("example", http.MethodGet, "https://example.com", nil,
		map[string]string{"Authorization": authorization}, "mitm-h2-example.html")
	exchange("post", http.MethodPost, "https://postman-echo.com/post",
		strings.NewReader("name=alice&token=abc"),
		map[string]string{"Content-Type": "application/x-www-form-urlencoded", "Authorization": authorization},
		"mitm-h2-post.json")
	exchange("302", http.MethodGet, "http://rewrite302.example/abc", nil, nil, "mitm-h2-302-headers.txt")
	exchange("fwd", http.MethodGet, "https://rewritefwd.example/", nil, nil, "mitm-h2-fwd.html")

	// The burst reuses the connection the exchanges above established: every
	// request is a stream on it.
	burst := h2Result{Name: "parallel", Protos: []string{}}
	protos := sync.Map{}
	var wg sync.WaitGroup
	var mu sync.Mutex
	for i := 0; i < parallel; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			resp, err := client.Get(fmt.Sprintf("https://example.com/?stream=%d", i))
			if err != nil {
				mu.Lock()
				burst.Failed++
				if burst.Err == "" {
					burst.Err = err.Error()
				}
				mu.Unlock()
				return
			}
			_, _ = io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
			mu.Lock()
			defer mu.Unlock()
			protos.Store(resp.Proto, true)
			if resp.StatusCode == http.StatusOK {
				burst.OK++
			} else {
				burst.Failed++
			}
		}(i)
	}
	wg.Wait()
	protos.Range(func(key, _ any) bool {
		burst.Protos = append(burst.Protos, key.(string))
		return true
	})
	emit(burst)
	return nil
}
