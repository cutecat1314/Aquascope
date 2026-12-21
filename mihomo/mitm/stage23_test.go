package main

import (
	"crypto/tls"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestDeclarativeRewritesRejectHeaderAndBody(t *testing.T) {
	var seenReqHeader string
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seenReqHeader = r.Header.Get("X-Injected")
		w.Header().Set("X-Remove-Me", "secret")
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusOK)
		_, _ = io.WriteString(w, `{"msg":"hello world"}`)
	}))
	defer origin.Close()

	scriptsDir := t.TempDir()
	manifest := `{
		"scripts": [],
		"rewrites": [
			"/ad-dict$ reject-dict",
			"/ad-arr$ reject-array",
			"/ad-img$ reject-img",
			"/ad-200$ reject-200"
		],
		"headerRewrites": [
			{"phase":"request","pattern":"/api","action":"set","name":"X-Injected","value":"aquascope"},
			{"phase":"response","pattern":"/api","action":"del","name":"X-Remove-Me"},
			{"phase":"response","pattern":"/api","action":"set","name":"X-Patched","value":"yes"}
		],
		"bodyRewrites": [
			{"phase":"response","pattern":"/api","match":"hello world","replacement":"hello aquascope"}
		]
	}`
	if err := os.WriteFile(filepath.Join(scriptsDir, "manifest.json"), []byte(manifest), 0o600); err != nil {
		t.Fatalf("write manifest: %v", err)
	}
	originCA := writeOriginCertPEM(t, origin)
	p, err := Start(Config{
		Listen:          "127.0.0.1:0",
		CADir:           t.TempDir(),
		CaptureDir:      t.TempDir(),
		ScriptsDir:      scriptsDir,
		UpstreamCAPaths: []string{originCA},
	})
	if err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer p.Stop()

	proxyURL, _ := url.Parse("http://" + p.Addr())
	client := &http.Client{
		Transport: &http.Transport{
			Proxy:           http.ProxyURL(proxyURL),
			TLSClientConfig: &tls.Config{RootCAs: p.ca.certPool()},
		},
		Timeout: 5 * time.Second,
	}

	// Test reject shortcuts.
	for path, wantBody := range map[string]string{
		"/ad-dict": "{}",
		"/ad-arr":  "[]",
		"/ad-200":  "",
	} {
		resp, err := client.Get(origin.URL + path)
		if err != nil {
			t.Fatalf("GET %s: %v", path, err)
		}
		body, _ := io.ReadAll(resp.Body)
		_ = resp.Body.Close()
		if resp.StatusCode != 200 || string(body) != wantBody {
			t.Fatalf("GET %s: got status=%d body=%q want 200 %q", path, resp.StatusCode, string(body), wantBody)
		}
	}
	imgResp, err := client.Get(origin.URL + "/ad-img")
	if err != nil || imgResp.StatusCode != 200 || imgResp.Header.Get("Content-Type") != "image/gif" {
		t.Fatalf("GET /ad-img failed: resp=%v err=%v", imgResp, err)
	}
	_ = imgResp.Body.Close()

	// Test header + body rewrites.
	apiResp, err := client.Get(origin.URL + "/api")
	if err != nil {
		t.Fatalf("GET /api: %v", err)
	}
	body, _ := io.ReadAll(apiResp.Body)
	_ = apiResp.Body.Close()
	if seenReqHeader != "aquascope" {
		t.Fatalf("expected request header X-Injected=aquascope, got %q", seenReqHeader)
	}
	if apiResp.Header.Get("X-Remove-Me") != "" {
		t.Fatalf("expected X-Remove-Me deleted, got %q", apiResp.Header.Get("X-Remove-Me"))
	}
	if apiResp.Header.Get("X-Patched") != "yes" {
		t.Fatalf("expected X-Patched=yes, got %q", apiResp.Header.Get("X-Patched"))
	}
	if string(body) != `{"msg":"hello aquascope"}` {
		t.Fatalf("unexpected rewritten body: %q", string(body))
	}
}

func TestAdminAPIAuthAndInspection(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusCreated)
		_, _ = io.WriteString(w, `{"ok":true}`)
	}))
	defer origin.Close()

	// Non-loopback admin listen must be rejected.
	if _, err := Start(Config{
		Listen:      "127.0.0.1:0",
		CADir:       t.TempDir(),
		AdminListen: "0.0.0.0:8898",
		AdminSecret: "sec",
	}); err == nil {
		t.Fatalf("expected non-loopback adminListen to fail")
	}

	originCA := writeOriginCertPEM(t, origin)
	p, err := Start(Config{
		Listen:          "127.0.0.1:0",
		CADir:           t.TempDir(),
		CaptureDir:      t.TempDir(),
		UpstreamCAPaths: []string{originCA},
		AdminListen:     "127.0.0.1:0",
		AdminSecret:     "top-secret-token",
	})
	if err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer p.Stop()

	// Make one captured request.
	proxyURL, _ := url.Parse("http://" + p.Addr())
	client := &http.Client{
		Transport: &http.Transport{
			Proxy:           http.ProxyURL(proxyURL),
			TLSClientConfig: &tls.Config{RootCAs: p.ca.certPool()},
		},
		Timeout: 5 * time.Second,
	}
	req, _ := http.NewRequest(http.MethodGet, origin.URL+"/inspect", nil)
	req.Header.Set("Authorization", "Bearer user-private-token")
	resp, err := client.Do(req)
	if err != nil {
		t.Fatalf("captured GET: %v", err)
	}
	_, _ = io.ReadAll(resp.Body)
	_ = resp.Body.Close()

	adminBase := "http://" + p.AdminAddr()
	// Missing auth -> 401.
	unauth, err := http.Get(adminBase + "/mitm/status")
	if err != nil || unauth.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401 without bearer token, got resp=%v err=%v", unauth, err)
	}
	_ = unauth.Body.Close()

	// Authorized /mitm/records -> 200 + masked header.
	listReq, _ := http.NewRequest(http.MethodGet, adminBase+"/mitm/records?status=201", nil)
	listReq.Header.Set("Authorization", "Bearer top-secret-token")
	listResp, err := http.DefaultClient.Do(listReq)
	if err != nil || listResp.StatusCode != 200 {
		t.Fatalf("authorized /mitm/records failed: resp=%v err=%v", listResp, err)
	}
	var listBody struct {
		Total   int             `json:"total"`
		Records []sessionRecord `json:"records"`
	}
	_ = json.NewDecoder(listResp.Body).Decode(&listBody)
	_ = listResp.Body.Close()
	if len(listBody.Records) != 1 {
		t.Fatalf("expected 1 record, got %d", len(listBody.Records))
	}
	if authVals := listBody.Records[0].ReqHeaders["Authorization"]; len(authVals) == 0 || authVals[0] != "***" {
		t.Fatalf("expected masked Authorization header, got %v", authVals)
	}

	// Authorized /mitm/records/{id} -> includes decoded respPreview.
	detailReq, _ := http.NewRequest(http.MethodGet, adminBase+"/mitm/records/"+listBody.Records[0].ID, nil)
	detailReq.Header.Set("Authorization", "Bearer top-secret-token")
	detailResp, err := http.DefaultClient.Do(detailReq)
	if err != nil || detailResp.StatusCode != 200 {
		t.Fatalf("authorized detail failed: resp=%v err=%v", detailResp, err)
	}
	var detail struct {
		Record      sessionRecord     `json:"record"`
		RespPreview bodyPreviewResult `json:"respPreview"`
	}
	_ = json.NewDecoder(detailResp.Body).Decode(&detail)
	_ = detailResp.Body.Close()
	if !detail.RespPreview.OK || detail.RespPreview.Kind != "json" {
		t.Fatalf("expected decoded json respPreview, got %+v", detail.RespPreview)
	}
}
