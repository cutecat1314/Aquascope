// Package script runs Surge-compatible HTTP scripts on top of goja.
//
// Scope and honesty boundary (see docs/P4-SCRIPT-ENGINE-20261217.md):
//
//   - This package is a *runtime*, not a traffic hook. The upstream
//     mihomo v1.19.35 kernel has no MITM and no HTTP script section, so nothing
//     here is wired into the tunnel: callers hand in a request/response model
//     and get a decision back. That keeps HTTPS/MITM rewriting honestly
//     blocked instead of faked.
//   - The contract mirrors Surge's documented script surface for the parts a
//     plain-HTTP proxy can observe: $request, $response, $done, $httpClient,
//     $persistentStore, $notification and console.
//   - Every run is bounded: a wall-clock timeout interrupts the VM, body size
//     is capped before evaluation, and a script that never calls $done is an
//     error rather than an implicit pass.
package script

import (
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/dop251/goja"
)

// Phase selects which side of the exchange the script sees.
type Phase string

const (
	PhaseRequest  Phase = "request"
	PhaseResponse Phase = "response"
)

// ScriptType mirrors Surge's http-request / http-response / cron declarations
// plus the two task kinds this app runs in-process (event / generic).
type ScriptType string

const (
	TypeRequest  ScriptType = "request"
	TypeResponse ScriptType = "response"
	TypeCron     ScriptType = "cron"
	// TypeEvent: a task script triggered by an app-side event (network
	// change, tunnel start/stop). Side-effect only, like cron.
	TypeEvent ScriptType = "event"
	// TypeGeneric: a task script the user starts by hand from the script page.
	TypeGeneric ScriptType = "generic"
)

// Plugin scripts read their module's [Argument] values through $argument.
// The map is bounded so a manifest or an N-API caller cannot hand a script an
// unbounded object: keys are capped in count and length, values in length.
const (
	MaxArgumentKeys     = 64
	MaxArgumentKeyLen   = 64
	MaxArgumentValueLen = 4096
)

// ValidateArgument rejects an argument map a script should never receive.
// Values stay strings: Surge and Loon both expose $argument values as strings
// (a switch reads "true"/"false"), so converting here would only hide the
// author's declared type from the script.
func ValidateArgument(argument map[string]string) error {
	if len(argument) > MaxArgumentKeys {
		return fmt.Errorf("argument has %d keys (max %d)", len(argument), MaxArgumentKeys)
	}
	for k, v := range argument {
		if strings.TrimSpace(k) == "" {
			return errors.New("argument has an empty key")
		}
		if len(k) > MaxArgumentKeyLen {
			return fmt.Errorf("argument key %q is too long: %d bytes (max %d)", k, len(k), MaxArgumentKeyLen)
		}
		if len(v) > MaxArgumentValueLen {
			return fmt.Errorf("argument %q is too long: %d bytes (max %d)", k, len(v), MaxArgumentValueLen)
		}
	}
	return nil
}

func argumentObject(argument map[string]string) map[string]interface{} {
	out := make(map[string]interface{}, len(argument))
	for k, v := range argument {
		out[k] = v
	}
	return out
}

// DecisionKind is the normalized result of one script run.
type DecisionKind string

const (
	// KindPassthrough: the script returned $done({}) (or an empty object).
	KindPassthrough DecisionKind = "passthrough"
	// KindRequest: http-request rewrote the request.
	KindRequest DecisionKind = "request"
	// KindResponse: http-request produced a synthetic response, or
	// http-response rewrote the response.
	KindResponse DecisionKind = "response"
	// KindSkipped: the run was skipped before evaluation (requires-body or
	// size limit).
	KindSkipped DecisionKind = "skipped"
	// KindError: the script failed; callers must treat the exchange as
	// untouched and report the error.
	KindError DecisionKind = "error"
	// KindCron: a cron script ran to completion (it does not rewrite an
	// exchange, so the decision only carries logs and store updates).
	KindCron DecisionKind = "cron"
	// KindEvent: an event script ran to completion.
	KindEvent DecisionKind = "event"
	// KindGeneric: a generic script ran to completion.
	KindGeneric DecisionKind = "generic"
)

// taskKind reports the decision kind of a side-effect-only script type. Task
// scripts are not required to call $done and never rewrite an exchange.
func taskKind(t ScriptType) (DecisionKind, bool) {
	switch t {
	case TypeCron:
		return KindCron, true
	case TypeEvent:
		return KindEvent, true
	case TypeGeneric:
		return KindGeneric, true
	}
	return "", false
}

// Request is the subset of an HTTP request a script can observe or rewrite.
type Request struct {
	URL     string            `json:"url"`
	Method  string            `json:"method"`
	Headers map[string]string `json:"headers,omitempty"`
	Body    string            `json:"body,omitempty"`
}

// Response is the subset of an HTTP response a script can observe or rewrite.
type Response struct {
	StatusCode int               `json:"status"`
	Headers    map[string]string `json:"headers,omitempty"`
	Body       string            `json:"body,omitempty"`
}

// Limits bounds one evaluation.
type Limits struct {
	TimeoutMs    int `json:"timeoutMs,omitempty"`
	MaxBodyBytes int `json:"maxBodyBytes,omitempty"`
	// RequiresBody mirrors Surge's requires-body=true: without a non-empty
	// body the script is skipped and the exchange passes through.
	RequiresBody bool `json:"requiresBody,omitempty"`
}

// Default limits: Surge scripts are expected to finish well inside a second,
// and max-size defaults to 256 KiB.
const (
	DefaultTimeoutMs    = 1000
	DefaultMaxBodyBytes = 256 * 1024
	// HardBodyLimit is an absolute ceiling regardless of the script's own
	// max-size, so a bogus config cannot pin memory.
	HardBodyLimit = 8 * 1024 * 1024
)

// Decision is the normalized, JSON-serializable outcome.
type Decision struct {
	Kind     DecisionKind `json:"kind"`
	Request  *Request     `json:"request,omitempty"`
	Response *Response    `json:"response,omitempty"`
	Reason   string       `json:"reason,omitempty"`
	Error    string       `json:"error,omitempty"`
	// Logs are console.log lines emitted while the script ran.
	Logs []string `json:"logs,omitempty"`
	// StoreUpdates are $persistentStore writes performed by the script; the
	// caller merges them into its own persistent store.
	StoreUpdates map[string]string `json:"storeUpdates,omitempty"`
}

// Host supplies the side effects a script may request. All methods are
// synchronous: the engine runs the callback before the script continues, which
// is enough for plain HTTP and keeps the VM single-goroutine.
type Host interface {
	// HTTP performs one request and returns status, headers and body.
	HTTP(req Request) (Response, error)
	// PersistentRead returns "" when the key is absent.
	PersistentRead(key string) string
	// PersistentWrite stores a value; keys are namespaced by the caller.
	PersistentWrite(key, value string)
	// Notify records a notification instead of posting it.
	Notify(title, subtitle, body string)
}

// NopHost satisfies Host without side effects; used by tests and by callers
// that only exercise pure rewrites.
type NopHost struct{}

func (NopHost) HTTP(Request) (Response, error) { return Response{}, errors.New("httpClient disabled") }
func (NopHost) PersistentRead(string) string   { return "" }
func (NopHost) PersistentWrite(string, string) {}
func (NopHost) Notify(string, string, string)  {}

// MemHost is an in-memory Host for tests and for the device-side "contract
// trial" path, where no real network or storage may be touched.
type MemHost struct {
	mu      sync.Mutex
	store   map[string]string
	http    func(Request) (Response, error)
	notices []string
}

// NewMemHost returns a host with an empty store and a disabled HTTP client.
func NewMemHost() *MemHost {
	return &MemHost{store: map[string]string{}}
}

// SetHTTP installs a fake HTTP client.
func (h *MemHost) SetHTTP(fn func(Request) (Response, error)) {
	h.mu.Lock()
	h.http = fn
	h.mu.Unlock()
}

// HTTP runs the installed fake or fails.
func (h *MemHost) HTTP(req Request) (Response, error) {
	h.mu.Lock()
	fn := h.http
	h.mu.Unlock()
	if fn == nil {
		return Response{}, errors.New("httpClient disabled")
	}
	return fn(req)
}

// PersistentRead reads from the in-memory store.
func (h *MemHost) PersistentRead(key string) string {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.store[key]
}

// PersistentWrite writes to the in-memory store.
func (h *MemHost) PersistentWrite(key, value string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.store[key] = value
}

// Notify records the notification text.
func (h *MemHost) Notify(title, subtitle, body string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.notices = append(h.notices, strings.TrimSpace(title+" | "+subtitle+" | "+body))
}

// Snapshot returns a copy of the store, sorted by key for deterministic tests.
func (h *MemHost) Snapshot() map[string]string {
	h.mu.Lock()
	defer h.mu.Unlock()
	keys := make([]string, 0, len(h.store))
	for k := range h.store {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	out := make(map[string]string, len(keys))
	for _, k := range keys {
		out[k] = h.store[k]
	}
	return out
}

// Notices returns recorded notifications.
func (h *MemHost) Notices() []string {
	h.mu.Lock()
	defer h.mu.Unlock()
	return append([]string(nil), h.notices...)
}

func normalizeLimits(l Limits) Limits {
	if l.TimeoutMs <= 0 {
		l.TimeoutMs = DefaultTimeoutMs
	}
	if l.MaxBodyBytes <= 0 {
		l.MaxBodyBytes = DefaultMaxBodyBytes
	}
	if l.MaxBodyBytes > HardBodyLimit {
		l.MaxBodyBytes = HardBodyLimit
	}
	return l
}

// skippedBodyReason applies requires-body and max-size rules.
func skippedBodyReason(body string, l Limits) string {
	if l.RequiresBody && strings.TrimSpace(body) == "" {
		return "requires_body_without_body"
	}
	if len(body) > l.MaxBodyBytes {
		return "body_exceeds_max_size"
	}
	return ""
}

// RunRequest evaluates an http-request script against req.
func RunRequest(code string, req Request, l Limits, host Host) Decision {
	return runRequest(code, req, l, host, nil)
}

func runRequest(code string, req Request, l Limits, host Host, argument map[string]string) Decision {
	l = normalizeLimits(l)
	if reason := skippedBodyReason(req.Body, l); reason != "" {
		return Decision{Kind: KindSkipped, Reason: reason, Request: cloneRequest(req)}
	}
	return run(code, PhaseRequest, TypeRequest, req, Response{}, l, host, nil, argument)
}

// RunResponse evaluates an http-response script against resp.
func RunResponse(code string, req Request, resp Response, l Limits, host Host) Decision {
	return runResponse(code, req, resp, l, host, nil)
}

func runResponse(code string, req Request, resp Response, l Limits, host Host, argument map[string]string) Decision {
	l = normalizeLimits(l)
	if reason := skippedBodyReason(resp.Body, l); reason != "" {
		return Decision{Kind: KindSkipped, Reason: reason, Response: cloneResponse(resp)}
	}
	return run(code, PhaseResponse, TypeResponse, req, resp, l, host, nil, argument)
}

// RunCron evaluates a cron script. Cron scripts are side-effect only: $done is
// optional (Surge never requires it for cron) and the returned decision is
// KindCron with logs / store updates.
func RunCron(code string, l Limits, host Host) Decision {
	return runCron(code, l, host, nil)
}

func runCron(code string, l Limits, host Host, argument map[string]string) Decision {
	l = normalizeLimits(l)
	return run(code, PhaseRequest, TypeCron, Request{}, Response{}, l, host, nil, argument)
}

// RunEvent evaluates an event script. Event scripts are side-effect only like
// cron, and additionally observe the trigger through $event (a map with at
// least "name"; nil is exposed as an empty object).
func RunEvent(code string, l Limits, host Host, event map[string]interface{}) Decision {
	return runEvent(code, l, host, event, nil)
}

func runEvent(code string, l Limits, host Host, event map[string]interface{}, argument map[string]string) Decision {
	l = normalizeLimits(l)
	return run(code, PhaseRequest, TypeEvent, Request{}, Response{}, l, host, event, argument)
}

// RunGeneric evaluates a generic task script the user starts by hand.
func RunGeneric(code string, l Limits, host Host) Decision {
	return runGeneric(code, l, host, nil)
}

func runGeneric(code string, l Limits, host Host, argument map[string]string) Decision {
	l = normalizeLimits(l)
	return run(code, PhaseRequest, TypeGeneric, Request{}, Response{}, l, host, nil, argument)
}

func cloneHeaders(src map[string]string) map[string]string {
	out := make(map[string]string, len(src))
	for k, v := range src {
		out[k] = v
	}
	return out
}

func cloneRequest(r Request) *Request {
	r.Headers = cloneHeaders(r.Headers)
	return &r
}

func cloneResponse(r Response) *Response {
	r.Headers = cloneHeaders(r.Headers)
	return &r
}

type runtimeState struct {
	done  bool
	value map[string]interface{}
	logs  []string
	host  Host
	phase Phase
	req   Request
	resp  Response
	vm    *goja.Runtime
}

func (s *runtimeState) logf(format string, args ...interface{}) {
	if len(s.logs) < 100 {
		s.logs = append(s.logs, fmt.Sprintf(format, args...))
	}
}

func (s *runtimeState) doneCall(call goja.FunctionCall) goja.Value {
	if s.done {
		s.logf("$done called twice; first call wins")
		return goja.Undefined()
	}
	s.done = true
	if len(call.Arguments) == 0 || goja.IsUndefined(call.Argument(0)) || goja.IsNull(call.Argument(0)) {
		s.value = map[string]interface{}{}
		return goja.Undefined()
	}
	exported := call.Argument(0).Export()
	obj, ok := exported.(map[string]interface{})
	if !ok {
		// Surge tolerates truthy non-object values as "unchanged"; an array or
		// scalar is far more likely a mistake, so surface it instead.
		s.value = nil
		s.done = true
		s.logf("$done argument is %T, expected object", exported)
		return goja.Undefined()
	}
	s.value = obj
	return goja.Undefined()
}

// jsField is one property of an ordered JS object.
type jsField struct {
	key   string
	value interface{}
}

// jsObject builds a real JS object and inserts its properties in the order
// given. Handing a Go map to vm.Set makes goja enumerate the map in Go's
// randomized order, so JSON.stringify($response) came out with a different key
// order on every run: a script that hashed, compared or cached the serialized
// value behaved non-deterministically, and the same held for $request.
func jsObject(vm *goja.Runtime, fields ...jsField) *goja.Object {
	obj := vm.NewObject()
	for _, field := range fields {
		_ = obj.Set(field.key, jsValue(vm, field.value))
	}
	return obj
}

// jsValue converts a Go value into a JS value, keeping map keys in sorted
// order so enumeration is stable. Scalars and slices fall through to goja.
func jsValue(vm *goja.Runtime, value interface{}) goja.Value {
	switch typed := value.(type) {
	case map[string]interface{}:
		keys := make([]string, 0, len(typed))
		for k := range typed {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		fields := make([]jsField, 0, len(keys))
		for _, k := range keys {
			fields = append(fields, jsField{k, typed[k]})
		}
		return jsObject(vm, fields...)
	case map[string]string:
		keys := make([]string, 0, len(typed))
		for k := range typed {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		fields := make([]jsField, 0, len(keys))
		for _, k := range keys {
			fields = append(fields, jsField{k, typed[k]})
		}
		return jsObject(vm, fields...)
	case []interface{}:
		out := make([]interface{}, len(typed))
		for i, item := range typed {
			out[i] = jsValue(vm, item)
		}
		return vm.ToValue(out)
	default:
		return vm.ToValue(value)
	}
}

// headersValue turns a header map into a JS object with sorted keys, so the
// property order a script sees never depends on Go's map iteration.
func headersValue(vm *goja.Runtime, m map[string]string) *goja.Object {
	return jsValue(vm, m).(*goja.Object)
}

// convertHeaders accepts {string:string}; undefined/null mean "unchanged".
func convertHeaders(raw interface{}) (map[string]string, error) {
	if raw == nil {
		return nil, nil
	}
	obj, ok := raw.(map[string]interface{})
	if !ok {
		return nil, fmt.Errorf("headers must be an object, got %T", raw)
	}
	out := make(map[string]string, len(obj))
	for k, v := range obj {
		s, ok := v.(string)
		if !ok {
			return nil, fmt.Errorf("header %q must be a string", k)
		}
		out[k] = s
	}
	return out, nil
}

func stringField(obj map[string]interface{}, key string) (string, bool, error) {
	v, ok := obj[key]
	if !ok || v == nil {
		return "", false, nil
	}
	s, ok := v.(string)
	if !ok {
		return "", false, fmt.Errorf("%s must be a string, got %T", key, v)
	}
	return s, true, nil
}

func intField(obj map[string]interface{}, key string) (int, bool, error) {
	v, ok := obj[key]
	if !ok || v == nil {
		return 0, false, nil
	}
	switch n := v.(type) {
	case int64:
		return int(n), true, nil
	case float64:
		return int(n), true, nil
	default:
		return 0, false, fmt.Errorf("%s must be a number, got %T", key, v)
	}
}

func run(code string, phase Phase, scriptType ScriptType, req Request, resp Response, l Limits, host Host, event map[string]interface{}, argument map[string]string) (decision Decision) {
	if host == nil {
		host = NopHost{}
	}
	vm := goja.New()
	state := &runtimeState{host: host, phase: phase, req: req, resp: resp, vm: vm}
	defer func() {
		if r := recover(); r != nil {
			decision = Decision{Kind: KindError, Error: fmt.Sprintf("runtime panic: %v", r)}
		}
	}()

	// Surface the phase-appropriate side; both are set so a shared script
	// can branch on the presence of $response, matching Surge.
	vm.Set("$request", jsObject(vm,
		jsField{"url", req.URL},
		jsField{"method", req.Method},
		jsField{"headers", headersValue(vm, req.Headers)},
		jsField{"body", req.Body},
	))
	if phase == PhaseResponse {
		vm.Set("$response", jsObject(vm,
			jsField{"status", resp.StatusCode},
			jsField{"headers", headersValue(vm, resp.Headers)},
			jsField{"body", resp.Body},
		))
	}
	if scriptType == TypeEvent || scriptType == TypeGeneric {
		// Task scripts read the trigger through $event; keep it an object even
		// when the caller supplied nothing, so `$event.name` never throws.
		info := event
		if info == nil {
			info = map[string]interface{}{}
		}
		vm.Set("$event", info)
	}
	// Plugin scripts read their module's [Argument] values through $argument.
	// It is always an object — empty when the caller supplied nothing — so
	// `$argument.key` never throws, matching how $event is handled.
	vm.Set("$argument", argumentObject(argument))

	vm.Set("$done", state.doneCall)
	vm.Set("console", map[string]interface{}{
		"log": func(call goja.FunctionCall) goja.Value {
			parts := make([]string, 0, len(call.Arguments))
			for _, a := range call.Arguments {
				parts = append(parts, a.String())
			}
			state.logf("%s", strings.Join(parts, " "))
			return goja.Undefined()
		},
	})
	vm.Set("$notification", map[string]interface{}{
		"post": func(call goja.FunctionCall) goja.Value {
			args := make([]string, 3)
			for i := 0; i < 3 && i < len(call.Arguments); i++ {
				args[i] = call.Argument(i).String()
			}
			host.Notify(args[0], args[1], args[2])
			return goja.Undefined()
		},
	})
	vm.Set("$persistentStore", map[string]interface{}{
		"read": func(call goja.FunctionCall) goja.Value {
			if len(call.Arguments) == 0 {
				return goja.Undefined()
			}
			return vm.ToValue(host.PersistentRead(call.Argument(0).String()))
		},
		"write": func(call goja.FunctionCall) goja.Value {
			if len(call.Arguments) < 2 {
				return vm.ToValue(false)
			}
			host.PersistentWrite(call.Argument(1).String(), call.Argument(0).String())
			return vm.ToValue(true)
		},
	})
	httpClient := func(call goja.FunctionCall) goja.Value {
		var spec map[string]interface{}
		var cb goja.Callable
		if len(call.Arguments) >= 2 {
			if obj, ok := call.Argument(0).Export().(map[string]interface{}); ok {
				spec = obj
			} else if fn, ok := goja.AssertFunction(call.Argument(1)); ok {
				// $httpClient(url, cb) shorthand: GET by URL.
				spec = map[string]interface{}{"url": call.Argument(0).String()}
				cb = fn
			}
			if cb == nil {
				if fn, ok := goja.AssertFunction(call.Argument(1)); ok {
					cb = fn
				}
			}
		}
		if len(call.Arguments) == 1 {
			if obj, ok := call.Argument(0).Export().(map[string]interface{}); ok {
				spec = obj
			}
		}
		if spec == nil {
			spec = map[string]interface{}{"url": call.Argument(0).String()}
		}
		url, _, err := stringField(spec, "url")
		if err != nil || url == "" {
			if cb != nil {
				cb(goja.Undefined(), vm.ToValue("missing url"), goja.Undefined(), goja.Undefined())
			}
			return goja.Undefined()
		}
		method := "GET"
		if m, ok, _ := stringField(spec, "method"); ok {
			method = strings.ToUpper(m)
		} else if typ, ok, _ := stringField(spec, "_method"); ok {
			method = strings.ToUpper(typ)
		}
		body, _, _ := stringField(spec, "body")
		req2 := Request{URL: url, Method: method, Body: body, Headers: map[string]string{}}
		if h, err2 := convertHeaders(spec["headers"]); err2 == nil && h != nil {
			req2.Headers = h
		}
		resp2, httpErr := host.HTTP(req2)
		if cb == nil {
			return goja.Undefined()
		}
		if httpErr != nil {
			cb(goja.Undefined(), vm.ToValue(httpErr.Error()), goja.Undefined(), goja.Undefined())
			return goja.Undefined()
		}
		cb(goja.Undefined(), goja.Null(), jsObject(vm,
			jsField{"status", resp2.StatusCode},
			jsField{"headers", headersValue(vm, resp2.Headers)},
		), vm.ToValue(resp2.Body))
		return goja.Undefined()
	}
	// Surge exposes per-verb helpers; all funnel into the same Go caller.
	client := map[string]interface{}{}
	for name, verb := range map[string]string{"get": "GET", "post": "POST", "put": "PUT", "delete": "DELETE", "head": "HEAD", "options": "OPTIONS", "patch": "PATCH"} {
		verb := verb
		client[name] = func(call goja.FunctionCall) goja.Value {
			args := call.Arguments
			if len(args) >= 2 {
				if obj, ok := args[0].Export().(map[string]interface{}); ok {
					obj["_method"] = verb
					return httpClient(goja.FunctionCall{This: call.This, Arguments: []goja.Value{vm.ToValue(obj), args[1]}})
				}
			}
			return httpClient(call)
		}
	}
	vm.Set("$httpClient", client)
	vm.Set("$script", map[string]interface{}{"name": "mihomo-hmos", "type": string(scriptType), "startTime": time.Now().Format(time.RFC3339)})

	timer := time.AfterFunc(time.Duration(l.TimeoutMs)*time.Millisecond, func() {
		vm.Interrupt("script timeout")
	})
	defer timer.Stop()

	_, runErr := vm.RunString(code)

	if interrupted, ok := runErr.(*goja.InterruptedError); ok {
		return Decision{Kind: KindError, Error: "script interrupted: " + fmt.Sprint(interrupted.Value()), Logs: state.logs}
	}
	if runErr != nil {
		return Decision{Kind: KindError, Error: "script error: " + runErr.Error(), Logs: state.logs}
	}
	if !state.done {
		if kind, isTask := taskKind(scriptType); isTask {
			// Cron scripts are not required to call $done; running to the end is
			// success as long as nothing threw.
			return Decision{Kind: kind, Logs: state.logs}
		}
		return Decision{Kind: KindError, Error: "script finished without calling $done", Logs: state.logs}
	}
	if state.value == nil {
		if kind, isTask := taskKind(scriptType); isTask {
			return Decision{Kind: kind, Logs: state.logs}
		}
		return Decision{Kind: KindError, Error: "$done argument must be an object", Logs: state.logs}
	}
	if kind, isTask := taskKind(scriptType); isTask {
		return Decision{Kind: kind, Logs: state.logs}
	}
	decision = interpret(phase, req, resp, state.value)
	decision.Logs = state.logs
	return decision
}

func interpret(phase Phase, req Request, resp Response, value map[string]interface{}) Decision {
	if len(value) == 0 {
		if phase == PhaseRequest {
			return Decision{Kind: KindPassthrough, Request: cloneRequest(req)}
		}
		return Decision{Kind: KindPassthrough, Response: cloneResponse(resp)}
	}
	if phase == PhaseRequest {
		// Synthetic response: $done({response: {...}}).
		if raw, ok := value["response"]; ok && raw != nil {
			obj, ok := raw.(map[string]interface{})
			if !ok {
				return Decision{Kind: KindError, Error: "response must be an object"}
			}
			status, _, err := intField(obj, "status")
			if err != nil {
				return Decision{Kind: KindError, Error: err.Error()}
			}
			headers, err := convertHeaders(obj["headers"])
			if err != nil {
				return Decision{Kind: KindError, Error: err.Error()}
			}
			body, _, err := stringField(obj, "body")
			if err != nil {
				return Decision{Kind: KindError, Error: err.Error()}
			}
			if status == 0 {
				status = 200
			}
			return Decision{Kind: KindResponse, Response: &Response{StatusCode: status, Headers: headers, Body: body}}
		}
		next := req
		next.Headers = cloneHeaders(req.Headers)
		if url, ok, err := stringField(value, "url"); err != nil {
			return Decision{Kind: KindError, Error: err.Error()}
		} else if ok && url != "" {
			next.URL = url
		}
		if method, ok, err := stringField(value, "method"); err != nil {
			return Decision{Kind: KindError, Error: err.Error()}
		} else if ok && method != "" {
			next.Method = method
		}
		if body, ok, err := stringField(value, "body"); err != nil {
			return Decision{Kind: KindError, Error: err.Error()}
		} else if ok {
			next.Body = body
		}
		if headers, err := convertHeaders(value["headers"]); err != nil {
			return Decision{Kind: KindError, Error: err.Error()}
		} else if headers != nil {
			if next.Headers == nil {
				next.Headers = map[string]string{}
			}
			for k, v := range headers {
				next.Headers[k] = v
			}
		}
		return Decision{Kind: KindRequest, Request: &next}
	}
	// http-response phase.
	next := resp
	next.Headers = cloneHeaders(resp.Headers)
	if status, ok, err := intField(value, "status"); err != nil {
		return Decision{Kind: KindError, Error: err.Error()}
	} else if ok && status != 0 {
		next.StatusCode = status
	}
	if body, ok, err := stringField(value, "body"); err != nil {
		return Decision{Kind: KindError, Error: err.Error()}
	} else if ok {
		next.Body = body
	}
	if headers, err := convertHeaders(value["headers"]); err != nil {
		return Decision{Kind: KindError, Error: err.Error()}
	} else if headers != nil {
		for k, v := range headers {
			next.Headers[k] = v
		}
	}
	return Decision{Kind: KindResponse, Response: &next}
}

// Execute is the JSON-in/JSON-out entry point used by the N-API bridge.
//
// Input: {"phase":"request|response","type":"request|response|cron|event|
// generic","script":"...","request":{...},"response":{...},"event":{...},
// "limits":{...},"store":{...},"argument":{...}}
// Output adds "storeUpdates" when the script wrote $persistentStore keys.
func Execute(input string, host Host) string {
	var payload struct {
		Phase    Phase                  `json:"phase"`
		Type     ScriptType             `json:"type"`
		Script   string                 `json:"script"`
		Request  Request                `json:"request"`
		Response Response               `json:"response"`
		Event    map[string]interface{} `json:"event"`
		Limits   Limits                 `json:"limits"`
		Store    map[string]string      `json:"store"`
		Argument map[string]string      `json:"argument"`
	}
	if err := json.Unmarshal([]byte(input), &payload); err != nil {
		return mustJSON(Decision{Kind: KindError, Error: "invalid input: " + err.Error()})
	}
	if strings.TrimSpace(payload.Script) == "" {
		return mustJSON(Decision{Kind: KindError, Error: "script is empty"})
	}
	if err := ValidateArgument(payload.Argument); err != nil {
		return mustJSON(Decision{Kind: KindError, Error: "invalid input: " + err.Error()})
	}
	var decision Decision
	switch payload.Type {
	case TypeCron:
		decision = runCron(payload.Script, payload.Limits, host, payload.Argument)
	case TypeEvent:
		decision = runEvent(payload.Script, payload.Limits, host, payload.Event, payload.Argument)
	case TypeGeneric:
		decision = runGeneric(payload.Script, payload.Limits, host, payload.Argument)
	case TypeRequest, TypeResponse:
		if payload.Type == TypeRequest {
			decision = runRequest(payload.Script, payload.Request, payload.Limits, host, payload.Argument)
		} else {
			decision = runResponse(payload.Script, payload.Request, payload.Response, payload.Limits, host, payload.Argument)
		}
	default:
		// Backward compatible: callers that only send phase still work.
		switch payload.Phase {
		case PhaseRequest:
			decision = runRequest(payload.Script, payload.Request, payload.Limits, host, payload.Argument)
		case PhaseResponse:
			decision = runResponse(payload.Script, payload.Request, payload.Response, payload.Limits, host, payload.Argument)
		default:
			return mustJSON(Decision{Kind: KindError, Error: "type must be request, response, cron, event or generic"})
		}
	}
	return mustJSON(decision)
}

// ExecuteJSON is the N-API entry: it seeds the caller's persistent store into
// the host, runs the script, and appends store updates to the result.
//
// When controllerPort and secret are supplied, $httpClient is backed by
// ControllerHost and can only reach http://127.0.0.1:<port> (the local
// external-controller). Without them the HTTP client stays disabled so an
// isolated trial can never bypass the tunnel.
func ExecuteJSON(input string) string {
	var payload struct {
		Store          map[string]string `json:"store"`
		ControllerPort int               `json:"controllerPort"`
		Secret         string            `json:"secret"`
	}
	_ = json.Unmarshal([]byte(input), &payload)
	var host Host
	var seed func(string, string)
	var snapshot func() map[string]string
	if payload.ControllerPort > 0 && payload.Secret != "" {
		base := "http://127.0.0.1:" + strconv.Itoa(payload.ControllerPort)
		if controllerHost, err := NewControllerHost(base, payload.Secret); err == nil {
			host = controllerHost
			seed = controllerHost.PersistentWrite
			snapshot = controllerHost.Snapshot
		}
	}
	if host == nil {
		memHost := NewMemHost()
		host = memHost
		seed = memHost.PersistentWrite
		snapshot = memHost.Snapshot
	}
	for k, v := range payload.Store {
		seed(k, v)
	}
	decision := Execute(input, host)
	updates := snapshot()
	if len(updates) == 0 {
		return decision
	}
	var out map[string]interface{}
	if err := json.Unmarshal([]byte(decision), &out); err != nil {
		return decision
	}
	if existing, ok := out["storeUpdates"].(map[string]string); !ok || len(existing) == 0 {
		out["storeUpdates"] = updates
	} else {
		for k, v := range updates {
			existing[k] = v
		}
	}
	b, err := json.Marshal(out)
	if err != nil {
		return decision
	}
	return string(b)
}

func mustJSON(d Decision) string {
	b, err := json.Marshal(d)
	if err != nil {
		return `{"kind":"error","error":"marshal failed"}`
	}
	return string(b)
}
