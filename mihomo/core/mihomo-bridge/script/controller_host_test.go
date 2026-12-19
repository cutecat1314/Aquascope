package script

import (
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"
	"testing"
)

// controllerOrigin returns http://127.0.0.1:<port> and the port for a test server.
func controllerOrigin(t *testing.T, srv *httptest.Server) (string, int) {
	t.Helper()
	u, err := url.Parse(srv.URL)
	if err != nil {
		t.Fatalf("parse test server url: %v", err)
	}
	_, portText, err := net.SplitHostPort(u.Host)
	if err != nil {
		t.Fatalf("split host: %v", err)
	}
	port, err := strconv.Atoi(portText)
	if err != nil {
		t.Fatalf("parse port: %v", err)
	}
	return "http://127.0.0.1:" + portText, port
}

func TestControllerHostRejectsForeignOrigin(t *testing.T) {
	host, err := NewControllerHost("http://127.0.0.1:9090", "s")
	if err != nil {
		t.Fatalf("NewControllerHost: %v", err)
	}
	if _, err := host.HTTP(Request{URL: "http://example.com/", Method: "GET"}); err == nil ||
		!strings.Contains(err.Error(), "external-controller") {
		t.Fatalf("foreign origin must be rejected, got %v", err)
	}
	if _, err := host.HTTP(Request{URL: "http://127.0.0.1:9091/version", Method: "GET"}); err == nil ||
		!strings.Contains(err.Error(), "external-controller") {
		t.Fatalf("other loopback port must be rejected, got %v", err)
	}
	if _, err := NewControllerHost("http://192.168.1.2:9090", "s"); err == nil {
		t.Fatal("non-loopback base must be rejected")
	}
}

func TestControllerHostAddsBearerAndReturnsBody(t *testing.T) {
	var gotAuth, gotBody string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotAuth = r.Header.Get("Authorization")
		raw, _ := io.ReadAll(r.Body)
		gotBody = string(raw)
		if r.Method != http.MethodPut || r.URL.Path != "/proxies/Proxy" {
			t.Errorf("unexpected request: %s %s", r.Method, r.URL.Path)
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	defer srv.Close()
	origin, _ := controllerOrigin(t, srv)
	host, err := NewControllerHost(origin, "sekret")
	if err != nil {
		t.Fatalf("NewControllerHost: %v", err)
	}
	resp, err := host.HTTP(Request{
		URL:     origin + "/proxies/Proxy",
		Method:  "PUT",
		Body:    `{"name":"REJECT"}`,
		Headers: map[string]string{"Content-Type": "application/json"},
	})
	if err != nil {
		t.Fatalf("HTTP: %v", err)
	}
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("status = %d", resp.StatusCode)
	}
	if gotAuth != "Bearer sekret" {
		t.Fatalf("Authorization = %q", gotAuth)
	}
	if gotBody != `{"name":"REJECT"}` {
		t.Fatalf("body = %q", gotBody)
	}
}

func TestExecuteJSONCronUsesControllerHost(t *testing.T) {
	var switched string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		switched = r.URL.Path + " " + string(raw)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer srv.Close()
	origin, port := controllerOrigin(t, srv)
	script := `$httpClient.put({url: "` + origin + `/proxies/Proxy", body: "{\"name\":\"REJECT\"}"}, ` +
		`function(err, resp, body) { $persistentStore.write(err ? ("err:" + err) : String(resp.status), "switch_result"); });`
	input, err := json.Marshal(map[string]interface{}{
		"type":           "cron",
		"script":         script,
		"store":          map[string]string{},
		"controllerPort": port,
		"secret":         "sekret",
	})
	if err != nil {
		t.Fatalf("marshal input: %v", err)
	}
	out := ExecuteJSON(string(input))
	var result struct {
		Kind         string            `json:"kind"`
		StoreUpdates map[string]string `json:"storeUpdates"`
	}
	if err := json.Unmarshal([]byte(out), &result); err != nil {
		t.Fatalf("unmarshal output: %v", err)
	}
	if result.StoreUpdates["switch_result"] != "204" {
		t.Fatalf("switch_result = %q (out=%s)", result.StoreUpdates["switch_result"], out)
	}
	if switched != `/proxies/Proxy {"name":"REJECT"}` {
		t.Fatalf("controller saw %q", switched)
	}
}

func TestExecuteJSONWithoutSecretKeepsHTTPDisabled(t *testing.T) {
	script := `$httpClient.get({url: "http://127.0.0.1:9090/version"}, ` +
		`function(err, resp, body) { $persistentStore.write(err ? "denied" : "allowed", "probe"); });`
	input, _ := json.Marshal(map[string]interface{}{"type": "cron", "script": script, "store": map[string]string{}})
	out := ExecuteJSON(string(input))
	var result struct {
		StoreUpdates map[string]string `json:"storeUpdates"`
	}
	if err := json.Unmarshal([]byte(out), &result); err != nil {
		t.Fatalf("unmarshal output: %v", err)
	}
	if result.StoreUpdates["probe"] != "denied" {
		t.Fatalf("httpClient must stay disabled without secret, got %q (out=%s)", result.StoreUpdates["probe"], out)
	}
}
