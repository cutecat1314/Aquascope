package script

import (
	"encoding/json"
	"strings"
	"testing"
)

func execInput(t *testing.T, payload map[string]interface{}) string {
	t.Helper()
	b, err := json.Marshal(payload)
	if err != nil {
		t.Fatalf("marshal payload: %v", err)
	}
	return string(b)
}

func decodeDecision(t *testing.T, out string) Decision {
	t.Helper()
	var d Decision
	if err := json.Unmarshal([]byte(out), &d); err != nil {
		t.Fatalf("decode %q: %v", out, err)
	}
	return d
}

func requestPayload(code string, argument map[string]string) map[string]interface{} {
	payload := map[string]interface{}{
		"type":   "request",
		"script": code,
		"request": map[string]interface{}{
			"url":     "http://example.com/a",
			"method":  "GET",
			"headers": map[string]string{},
		},
	}
	if argument != nil {
		payload["argument"] = argument
	}
	return payload
}

// TestArgumentReachesScript proves a module's [Argument] values arrive as
// $argument and can drive a rewrite.
func TestArgumentReachesScript(t *testing.T) {
	code := `$request.headers["X-Arg"] = $argument.marker + ":" + $argument.count; $done({headers: $request.headers});`
	d := decodeDecision(t, Execute(execInput(t, requestPayload(code, map[string]string{"marker": "abc", "count": "3"})), NopHost{}))
	if d.Kind != KindRequest || d.Request == nil {
		t.Fatalf("kind=%s error=%s", d.Kind, d.Error)
	}
	if got := d.Request.Headers["X-Arg"]; got != "abc:3" {
		t.Fatalf("X-Arg=%q, want %q", got, "abc:3")
	}
}

// TestArgumentIsEmptyObjectWhenAbsent keeps `$argument.key` from throwing for
// scripts that run outside a module, matching how $event is handled.
func TestArgumentIsEmptyObjectWhenAbsent(t *testing.T) {
	code := `$done({headers: {"X-Type": typeof $argument, "X-Keys": String(Object.keys($argument).length), "X-Missing": String($argument.missing === undefined)}});`
	d := decodeDecision(t, Execute(execInput(t, requestPayload(code, nil)), NopHost{}))
	if d.Kind != KindRequest || d.Request == nil {
		t.Fatalf("kind=%s error=%s", d.Kind, d.Error)
	}
	if got := d.Request.Headers["X-Type"]; got != "object" {
		t.Fatalf("typeof $argument=%q, want object", got)
	}
	if got := d.Request.Headers["X-Keys"]; got != "0" {
		t.Fatalf("Object.keys($argument).length=%q, want 0", got)
	}
	if got := d.Request.Headers["X-Missing"]; got != "true" {
		t.Fatalf("$argument.missing === undefined = %q, want true", got)
	}
}

// TestArgumentValuesStayStrings documents the deliberate choice: Surge and
// Loon expose $argument values as strings, so a switch reads "true"/"false".
func TestArgumentValuesStayStrings(t *testing.T) {
	code := `$done({headers: {"X-Type": typeof $argument.flag, "X-Eq": String($argument.flag === "true")}});`
	d := decodeDecision(t, Execute(execInput(t, requestPayload(code, map[string]string{"flag": "true"})), NopHost{}))
	if d.Kind != KindRequest || d.Request == nil {
		t.Fatalf("kind=%s error=%s", d.Kind, d.Error)
	}
	if got := d.Request.Headers["X-Type"]; got != "string" {
		t.Fatalf("typeof $argument.flag=%q, want string", got)
	}
	if got := d.Request.Headers["X-Eq"]; got != "true" {
		t.Fatalf("$argument.flag === \"true\" = %q, want true", got)
	}
}

// TestArgumentInResponsePhase proves the binding is phase independent.
func TestArgumentInResponsePhase(t *testing.T) {
	code := `$done({headers: {"X-Arg": $argument.marker}});`
	payload := map[string]interface{}{
		"type":     "response",
		"script":   code,
		"request":  map[string]interface{}{"url": "http://example.com/a", "method": "GET"},
		"response": map[string]interface{}{"status": 200, "headers": map[string]string{}, "body": ""},
		"argument": map[string]string{"marker": "resp"},
	}
	d := decodeDecision(t, Execute(execInput(t, payload), NopHost{}))
	if d.Kind != KindResponse || d.Response == nil {
		t.Fatalf("kind=%s error=%s", d.Kind, d.Error)
	}
	if got := d.Response.Headers["X-Arg"]; got != "resp" {
		t.Fatalf("X-Arg=%q, want resp", got)
	}
}

func TestValidateArgument(t *testing.T) {
	if err := ValidateArgument(nil); err != nil {
		t.Fatalf("nil argument must be valid: %v", err)
	}
	if err := ValidateArgument(map[string]string{"a": "1"}); err != nil {
		t.Fatalf("plain argument must be valid: %v", err)
	}
	many := make(map[string]string, MaxArgumentKeys+1)
	for i := 0; i <= MaxArgumentKeys; i++ {
		many[strings.Repeat("k", i%5+1)+string(rune('a'+i%26))+string(rune('a'+i/26))] = "v"
	}
	if err := ValidateArgument(many); err == nil || !strings.Contains(err.Error(), "keys") {
		t.Fatalf("too many keys must fail, got %v", err)
	}
	if err := ValidateArgument(map[string]string{"  ": "v"}); err == nil || !strings.Contains(err.Error(), "empty key") {
		t.Fatalf("blank key must fail, got %v", err)
	}
	if err := ValidateArgument(map[string]string{strings.Repeat("k", MaxArgumentKeyLen+1): "v"}); err == nil {
		t.Fatalf("long key must fail")
	}
	if err := ValidateArgument(map[string]string{"k": strings.Repeat("v", MaxArgumentValueLen+1)}); err == nil {
		t.Fatalf("long value must fail")
	}
}

// TestExecuteRejectsOversizedArgument keeps an N-API caller from smuggling an
// unbounded object into a script.
func TestExecuteRejectsOversizedArgument(t *testing.T) {
	code := `$done({});`
	arg := map[string]string{"k": strings.Repeat("v", MaxArgumentValueLen+1)}
	d := decodeDecision(t, Execute(execInput(t, requestPayload(code, arg)), NopHost{}))
	if d.Kind != KindError || !strings.Contains(d.Error, "argument") {
		t.Fatalf("kind=%s error=%s, want an argument error", d.Kind, d.Error)
	}
}
