package script

import (
	"encoding/json"
	"strings"
	"testing"
)

func baseRequest() Request {
	return Request{
		URL:     "http://example.com/a?x=1",
		Method:  "GET",
		Headers: map[string]string{"Accept": "text/html", "X-Keep": "1"},
		Body:    "hello",
	}
}

func baseResponse() Response {
	return Response{
		StatusCode: 200,
		Headers:    map[string]string{"Content-Type": "text/html", "X-Keep": "1"},
		Body:       "old body",
	}
}

func TestPassThroughRequest(t *testing.T) {
	d := RunRequest("$done({})", baseRequest(), Limits{}, NopHost{})
	if d.Kind != KindPassthrough {
		t.Fatalf("kind=%s error=%s", d.Kind, d.Error)
	}
	if d.Request == nil || d.Request.URL != baseRequest().URL {
		t.Fatalf("request not echoed: %+v", d.Request)
	}
}

func TestRewriteRequestURLBodyHeaders(t *testing.T) {
	code := `
$request.headers["X-Added"] = "yes";
$done({url: "http://example.com/b", method: "POST", body: "new body", headers: $request.headers});
`
	d := RunRequest(code, baseRequest(), Limits{}, NopHost{})
	if d.Kind != KindRequest {
		t.Fatalf("kind=%s error=%s", d.Kind, d.Error)
	}
	if d.Request.URL != "http://example.com/b" || d.Request.Method != "POST" || d.Request.Body != "new body" {
		t.Fatalf("bad rewrite: %+v", d.Request)
	}
	if d.Request.Headers["X-Added"] != "yes" || d.Request.Headers["X-Keep"] != "1" {
		t.Fatalf("headers wrong: %+v", d.Request.Headers)
	}
}

func TestSyntheticResponse(t *testing.T) {
	code := `$done({response: {status: 204, headers: {"X-Mock": "1"}, body: ""}});`
	d := RunRequest(code, baseRequest(), Limits{}, NopHost{})
	if d.Kind != KindResponse || d.Response == nil || d.Response.StatusCode != 204 || d.Response.Headers["X-Mock"] != "1" {
		t.Fatalf("bad synthetic response: %+v kind=%s err=%s", d.Response, d.Kind, d.Error)
	}
}

func TestRewriteResponseBody(t *testing.T) {
	code := `$done({body: $response.body + " patched", headers: {"X-Patched": "1"}});`
	d := RunResponse(code, baseRequest(), baseResponse(), Limits{}, NopHost{})
	if d.Kind != KindResponse || d.Response.Body != "old body patched" || d.Response.Headers["X-Patched"] != "1" {
		t.Fatalf("bad response rewrite: %+v err=%s", d.Response, d.Error)
	}
	if d.Response.Headers["X-Keep"] != "1" {
		t.Fatalf("existing headers must survive merge: %+v", d.Response.Headers)
	}
}

func TestResponseStatusRewrite(t *testing.T) {
	d := RunResponse(`$done({status: 418});`, baseRequest(), baseResponse(), Limits{}, NopHost{})
	if d.Kind != KindResponse || d.Response.StatusCode != 418 || d.Response.Body != "old body" {
		t.Fatalf("bad status rewrite: %+v err=%s", d.Response, d.Error)
	}
}

func TestRequiresBodySkips(t *testing.T) {
	req := baseRequest()
	req.Body = ""
	d := RunRequest(`$done({body: "x"});`, req, Limits{RequiresBody: true}, NopHost{})
	if d.Kind != KindSkipped || d.Reason != "requires_body_without_body" {
		t.Fatalf("expected skip, got %+v", d)
	}
}

func TestBodyOverMaxSizeSkips(t *testing.T) {
	req := baseRequest()
	req.Body = strings.Repeat("x", 100)
	d := RunRequest(`$done({body: "y"});`, req, Limits{MaxBodyBytes: 10}, NopHost{})
	if d.Kind != KindSkipped || d.Reason != "body_exceeds_max_size" {
		t.Fatalf("expected size skip, got %+v", d)
	}
}

func TestHardBodyLimitCaps(t *testing.T) {
	req := baseRequest()
	req.Body = strings.Repeat("x", HardBodyLimit+1)
	d := RunRequest(`$done({body: "y"});`, req, Limits{}, NopHost{})
	if d.Kind != KindSkipped || d.Reason != "body_exceeds_max_size" {
		t.Fatalf("hard limit must cap, got %+v", d)
	}
}

func TestTimeoutInterrupts(t *testing.T) {
	d := RunRequest(`for(;;){}`, baseRequest(), Limits{TimeoutMs: 60}, NopHost{})
	if d.Kind != KindError || !strings.Contains(d.Error, "interrupted") {
		t.Fatalf("expected timeout, got %+v", d)
	}
}

func TestMissingDone(t *testing.T) {
	d := RunRequest(`$request.headers["X"] = "1";`, baseRequest(), Limits{}, NopHost{})
	if d.Kind != KindError || !strings.Contains(d.Error, "$done") {
		t.Fatalf("expected missing-done error, got %+v", d)
	}
}

func TestSyntaxError(t *testing.T) {
	d := RunRequest(`$done({`, baseRequest(), Limits{}, NopHost{})
	if d.Kind != KindError || !strings.Contains(d.Error, "script error") {
		t.Fatalf("expected syntax error, got %+v", d)
	}
}

func TestDoneNonObjectRejected(t *testing.T) {
	d := RunRequest(`$done("nope");`, baseRequest(), Limits{}, NopHost{})
	if d.Kind != KindError {
		t.Fatalf("expected error, got %+v", d)
	}
}

func TestDoneTwiceFirstWins(t *testing.T) {
	d := RunRequest(`$done({body: "first"}); $done({body: "second"});`, baseRequest(), Limits{}, NopHost{})
	if d.Kind != KindRequest || d.Request.Body != "first" {
		t.Fatalf("expected first call to win, got %+v", d)
	}
}

func TestPersistentStoreRoundTrip(t *testing.T) {
	host := NewMemHost()
	code := `
$persistentStore.write("v1", "counter");
const back = $persistentStore.read("counter");
$done({body: back});
`
	d := RunResponse(code, baseRequest(), baseResponse(), Limits{}, host)
	if d.Kind != KindResponse || d.Response.Body != "v1" {
		t.Fatalf("store roundtrip failed: %+v", d)
	}
	if got := host.Snapshot()["counter"]; got != "v1" {
		t.Fatalf("host store=%q", got)
	}
}

func TestPersistentMissingKeyIsEmpty(t *testing.T) {
	d := RunResponse(`$done({body: String($persistentStore.read("missing"))});`, baseRequest(), baseResponse(), Limits{}, NewMemHost())
	if d.Kind != KindResponse || d.Response.Body != "" {
		t.Fatalf("missing key should be empty, got %+v", d)
	}
}

func TestHttpClientSyncCallback(t *testing.T) {
	host := NewMemHost()
	host.SetHTTP(func(req Request) (Response, error) {
		if req.URL != "http://meta.local/x" {
			return Response{}, nil
		}
		return Response{StatusCode: 201, Headers: map[string]string{"X-From": "mock"}, Body: "mock-body"}, nil
	})
	code := `
$httpClient.get("http://meta.local/x", function(err, resp, body) {
  $done({body: typeof resp + "|" + JSON.stringify(resp) + "|" + String(body)});
});
`
	d := RunResponse(code, baseRequest(), baseResponse(), Limits{}, host)
	if d.Kind != KindResponse || d.Response.Body != `object|{"status":201,"headers":{"X-From":"mock"}}|mock-body` {
		t.Fatalf("httpClient callback failed: %+v body=%q", d, d.Response.Body)
	}
}

func TestHttpClientErrorCallback(t *testing.T) {
	host := NewMemHost()
	code := `
$httpClient.get("http://x.local", function(err, resp, body) {
  $done({body: err ? "ERR" : "OK"});
});
`
	d := RunResponse(code, baseRequest(), baseResponse(), Limits{}, host)
	if d.Kind != KindResponse || d.Response.Body != "ERR" {
		t.Fatalf("expected ERR, got %+v", d)
	}
}

func TestNotificationAndLogs(t *testing.T) {
	host := NewMemHost()
	code := `
console.log("first");
$notification.post("t", "s", "b");
$done({});
`
	d := RunResponse(code, baseRequest(), baseResponse(), Limits{}, host)
	if d.Kind != KindPassthrough {
		t.Fatalf("kind=%s", d.Kind)
	}
	if len(d.Logs) != 1 || d.Logs[0] != "first" {
		t.Fatalf("logs=%v", d.Logs)
	}
	if len(host.Notices()) != 1 || host.Notices()[0] != "t | s | b" {
		t.Fatalf("notices=%v", host.Notices())
	}
}

func TestExecuteJSONContract(t *testing.T) {
	input := `{"phase":"request","script":"$done({body: $request.method});","request":{"url":"http://e/a","method":"PUT"}}`
	raw := Execute(input, NopHost{})
	var d Decision
	if err := json.Unmarshal([]byte(raw), &d); err != nil {
		t.Fatalf("bad json: %s", raw)
	}
	if d.Kind != KindRequest || d.Request.Body != "PUT" {
		t.Fatalf("bad decision: %+v", d)
	}
}

func TestExecuteRejectsBadPhase(t *testing.T) {
	raw := Execute(`{"phase":"nope","script":"$done({})"}`, NopHost{})
	var d Decision
	_ = json.Unmarshal([]byte(raw), &d)
	if d.Kind != KindError || !strings.Contains(d.Error, "type must be") {
		t.Fatalf("bad: %s", raw)
	}
}

func TestExecuteRejectsEmptyScript(t *testing.T) {
	var d Decision
	if err := json.Unmarshal([]byte(Execute(`{"phase":"request","script":""}`, NopHost{})), &d); err != nil {
		t.Fatal(err)
	}
	if d.Kind != KindError || !strings.Contains(d.Error, "empty") {
		t.Fatalf("bad: %+v", d)
	}
}

func TestExecuteResponsePhase(t *testing.T) {
	input := `{"phase":"response","script":"$done({body: $response.body.toUpperCase()});","request":{"url":"http://e/a"},"response":{"status":200,"body":"abc"}}`
	var d Decision
	if err := json.Unmarshal([]byte(Execute(input, NopHost{})), &d); err != nil {
		t.Fatal(err)
	}
	if d.Kind != KindResponse || d.Response.Body != "ABC" {
		t.Fatalf("bad: %+v", d)
	}
}

func TestHostErrorPassthroughOnDecision(t *testing.T) {
	d := RunRequest(`$done({body: $request.body + "!"});`, baseRequest(), Limits{}, NopHost{})
	if d.Kind != KindRequest || d.Request.Body != "hello!" {
		t.Fatalf("got %+v", d)
	}
}

func TestExecuteCronAllowsMissingDone(t *testing.T) {
	var d Decision
	raw := Execute(`{"type":"cron","script":"console.log(\"tick\")"}`, NopHost{})
	if err := json.Unmarshal([]byte(raw), &d); err != nil {
		t.Fatal(err)
	}
	if d.Kind != KindCron {
		t.Fatalf("bad: %s", raw)
	}
	if len(d.Logs) != 1 || d.Logs[0] != "tick" {
		t.Fatalf("bad logs: %+v", d.Logs)
	}
}

func TestExecuteCronRunsDoneAndStore(t *testing.T) {
	raw := ExecuteJSON(`{"type":"cron","store":{"k":"v1"},"script":"$persistentStore.write($persistentStore.read(\"k\")+'2','k'); $notification.post('a','b','c')"}`)
	var d Decision
	if err := json.Unmarshal([]byte(raw), &d); err != nil {
		t.Fatal(err)
	}
	if d.Kind != KindCron {
		t.Fatalf("bad: %s", raw)
	}
	if d.StoreUpdates["k"] != "v12" {
		t.Fatalf("bad store: %+v", d.StoreUpdates)
	}
}

func TestExecuteCronScriptErrorStillReports(t *testing.T) {
	var d Decision
	_ = json.Unmarshal([]byte(Execute(`{"type":"cron","script":"throw new Error('boom')"}`, NopHost{})), &d)
	if d.Kind != KindError || !strings.Contains(d.Error, "boom") {
		t.Fatalf("bad: %+v", d)
	}
}

func TestExecuteEventSeesTriggerAndAllowsMissingDone(t *testing.T) {
	var d Decision
	raw := Execute(`{"type":"event","event":{"name":"network-change","network":"wifi"},"script":"console.log($event.name + ':' + $event.network)"}`, NopHost{})
	if err := json.Unmarshal([]byte(raw), &d); err != nil {
		t.Fatal(err)
	}
	if d.Kind != KindEvent {
		t.Fatalf("bad: %s", raw)
	}
	if len(d.Logs) != 1 || d.Logs[0] != "network-change:wifi" {
		t.Fatalf("bad logs: %+v", d.Logs)
	}
}

func TestExecuteEventWithoutPayloadExposesEmptyObject(t *testing.T) {
	// $event must stay an object even with no payload, so $event.name never throws.
	var d Decision
	raw := Execute(`{"type":"event","script":"console.log(typeof $event, $event.name === undefined)"}`, NopHost{})
	if err := json.Unmarshal([]byte(raw), &d); err != nil {
		t.Fatal(err)
	}
	if d.Kind != KindEvent {
		t.Fatalf("bad: %s", raw)
	}
	if len(d.Logs) != 1 || d.Logs[0] != "object true" {
		t.Fatalf("bad logs: %+v", d.Logs)
	}
}

func TestExecuteEventScriptErrorStillReports(t *testing.T) {
	var d Decision
	_ = json.Unmarshal([]byte(Execute(`{"type":"event","script":"throw new Error('boom')"}`, NopHost{})), &d)
	if d.Kind != KindError || !strings.Contains(d.Error, "boom") {
		t.Fatalf("bad: %+v", d)
	}
}

func TestExecuteGenericRunsStoreAndLogs(t *testing.T) {
	raw := ExecuteJSON(`{"type":"generic","store":{"k":"v1"},"script":"$persistentStore.write($persistentStore.read(\"k\")+'-g','k'); console.log('manual')"}`)
	var d Decision
	if err := json.Unmarshal([]byte(raw), &d); err != nil {
		t.Fatal(err)
	}
	if d.Kind != KindGeneric {
		t.Fatalf("bad: %s", raw)
	}
	if d.StoreUpdates["k"] != "v1-g" {
		t.Fatalf("bad store: %+v", d.StoreUpdates)
	}
	if len(d.Logs) != 1 || d.Logs[0] != "manual" {
		t.Fatalf("bad logs: %+v", d.Logs)
	}
}

func TestExecuteGenericDoneObjectNeverRewrites(t *testing.T) {
	// A task script that calls $done({response:...}) must stay a task result;
	// only http-request scripts may synthesize a response.
	var d Decision
	raw := Execute(`{"type":"generic","script":"$done({response:{status:200,body:'x'}})"}`, NopHost{})
	if err := json.Unmarshal([]byte(raw), &d); err != nil {
		t.Fatal(err)
	}
	if d.Kind != KindGeneric || d.Response != nil {
		t.Fatalf("bad: %s", raw)
	}
}

func TestExecuteRejectsUnknownType(t *testing.T) {
	var d Decision
	_ = json.Unmarshal([]byte(Execute(`{"type":"surge","script":"1"}`, NopHost{})), &d)
	if d.Kind != KindError || !strings.Contains(d.Error, "type must be request, response, cron, event or generic") {
		t.Fatalf("bad: %+v", d)
	}
}

// TestScriptObjectsEnumerateInStableOrder pins the property order a script sees.
// Handing goja a Go map made JSON.stringify($response) vary between runs, so a
// script that hashed or compared the serialized value was non-deterministic.
func TestScriptObjectsEnumerateInStableOrder(t *testing.T) {
	code := `$done({body: JSON.stringify($response) + "|" + Object.keys($response).join(",")});`
	const want = `{"status":200,"headers":{"Content-Type":"text/html","X-Keep":"1"},"body":"old body"}|status,headers,body`
	for i := 0; i < 40; i++ {
		d := RunResponse(code, baseRequest(), baseResponse(), Limits{}, NopHost{})
		if d.Kind != KindResponse {
			t.Fatalf("run %d: kind=%s error=%s", i, d.Kind, d.Error)
		}
		if d.Response.Body != want {
			t.Fatalf("run %d: unstable object order\n got: %s\nwant: %s", i, d.Response.Body, want)
		}
	}
}

// TestRequestObjectEnumeratesInStableOrder covers the request side too: the
// script rewrites nothing, it only reads the order.
func TestRequestObjectEnumeratesInStableOrder(t *testing.T) {
	code := `$done({body: Object.keys($request).join(",") + "|" + Object.keys($request.headers).join(",")});`
	const want = `url,method,headers,body|Accept,X-Keep`
	for i := 0; i < 40; i++ {
		d := RunRequest(code, baseRequest(), Limits{}, NopHost{})
		if d.Kind != KindRequest {
			t.Fatalf("run %d: kind=%s error=%s", i, d.Kind, d.Error)
		}
		if d.Request.Body != want {
			t.Fatalf("run %d: unstable request order\n got: %s\nwant: %s", i, d.Request.Body, want)
		}
	}
}
