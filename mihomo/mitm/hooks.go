package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"

	script "mihomo-hmos/core/bridge/script"
)

// Hook scripts run inside the proxy process with the same goja engine used on
// device (mihomo-hmos/core/bridge/script), so rewrite semantics stay identical.
// $httpClient is deliberately disabled here: hooks must not gain a generic
// egress path that bypasses the tunnel.
const hookTimeoutMs = 800

var errHookHTTPDisabled = errors.New("httpClient disabled in MITM hooks")

type hookHost struct {
	mu    sync.Mutex
	store map[string]string
}

func newHookHost() *hookHost { return &hookHost{store: map[string]string{}} }

func (h *hookHost) HTTP(script.Request) (script.Response, error) {
	return script.Response{}, errHookHTTPDisabled
}

func (h *hookHost) PersistentRead(key string) string {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.store[key]
}

func (h *hookHost) PersistentWrite(key, value string) {
	h.mu.Lock()
	h.store[key] = value
	h.mu.Unlock()
}

func (h *hookHost) Notify(title, subtitle, body string) {
	log.Printf("[mitm] notify: %s %s %s", title, subtitle, body)
}

func (h *hookHost) snapshot() map[string]string {
	h.mu.Lock()
	defer h.mu.Unlock()
	out := make(map[string]string, len(h.store))
	for k, v := range h.store {
		out[k] = v
	}
	return out
}

func (h *hookHost) merge(updates map[string]string) {
	if len(updates) == 0 {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for k, v := range updates {
		h.store[k] = v
	}
}

type hookDecision struct {
	Kind         string            `json:"kind"`
	Request      *script.Request   `json:"request,omitempty"`
	Response     *script.Response  `json:"response,omitempty"`
	Reason       string            `json:"reason,omitempty"`
	Error        string            `json:"error,omitempty"`
	Logs         []string          `json:"logs,omitempty"`
	StoreUpdates map[string]string `json:"storeUpdates,omitempty"`
}

func executeHook(hook *compiledHook, phase string, req script.Request, resp script.Response, host *hookHost, maxBody int64) (hookDecision, error) {
	limits := script.Limits{
		TimeoutMs:    hookTimeoutMs,
		MaxBodyBytes: int(maxBody),
		RequiresBody: hook.requiresBody,
	}
	// Surge semantics: body is only visible when the declaration opts in with
	// requires-body=true. Without the gate a script could read bodies the author
	// never asked for, and the proxy would buffer payloads for scripts that do
	// not need them.
	visibleReq := req
	if !hook.requiresBody {
		visibleReq.Body = ""
	}
	payload := map[string]any{
		"type":    phase,
		"script":  hook.code,
		"request": visibleReq,
		"limits":  limits,
		"store":   host.snapshot(),
	}
	if phase == "response" {
		visibleResp := resp
		if !hook.requiresBody {
			visibleResp.Body = ""
		}
		payload["response"] = visibleResp
	}
	if len(hook.argument) > 0 {
		payload["argument"] = hook.argument
	}
	data, err := json.Marshal(payload)
	if err != nil {
		return hookDecision{}, err
	}
	out := script.Execute(string(data), host)
	var decision hookDecision
	if err := json.Unmarshal([]byte(out), &decision); err != nil {
		return hookDecision{}, fmt.Errorf("decode hook result: %w", err)
	}
	return decision, nil
}

// runRequestHooks returns the rewritten request, an optional synthetic response
// ($done({response}) in a request hook) and per-script errors.
func runRequestHooks(set *scriptSet, req script.Request, maxBody int64) (script.Request, *script.Response, []string) {
	host := newHookHost()
	var errs []string
	for _, hook := range set.request {
		prevBody := req.Body
		decision, err := executeHook(hook, "request", req, script.Response{}, host, maxBody)
		if err != nil {
			errs = append(errs, fmt.Sprintf("%s: %v", hook.name, err))
			break
		}
		host.merge(decision.StoreUpdates)
		for _, line := range decision.Logs {
			log.Printf("[mitm] hook %s: %s", hook.name, line)
		}
		switch script.DecisionKind(decision.Kind) {
		case script.KindError:
			errs = append(errs, fmt.Sprintf("%s: %s", hook.name, decision.Error))
			return req, nil, errs
		case script.KindRequest:
			if decision.Request != nil {
				rewritten := *decision.Request
				// A hook that did not opt into the body must not erase it: Surge
				// hides the body from such scripts, so their view carries "".
				if !hook.requiresBody {
					rewritten.Body = prevBody
				}
				req = rewritten
			}
		case script.KindResponse:
			if decision.Response != nil {
				return req, decision.Response, errs
			}
		case script.KindSkipped:
			// requires-body without a body or the size limit: passthrough.
		}
	}
	return req, nil, errs
}

// runResponseHooks returns the rewritten response plus per-script errors.
func runResponseHooks(set *scriptSet, req script.Request, resp script.Response, maxBody int64) (script.Response, []string) {
	host := newHookHost()
	var errs []string
	for _, hook := range set.response {
		decision, err := executeHook(hook, "response", req, resp, host, maxBody)
		if err != nil {
			errs = append(errs, fmt.Sprintf("%s: %v", hook.name, err))
			break
		}
		host.merge(decision.StoreUpdates)
		for _, line := range decision.Logs {
			log.Printf("[mitm] hook %s: %s", hook.name, line)
		}
		switch script.DecisionKind(decision.Kind) {
		case script.KindError:
			errs = append(errs, fmt.Sprintf("%s: %s", hook.name, decision.Error))
			return resp, errs
		case script.KindResponse:
			if decision.Response != nil {
				rewritten := *decision.Response
				if !hook.requiresBody {
					rewritten.Body = resp.Body
				}
				resp = rewritten
			}
		case script.KindSkipped:
		}
	}
	return resp, errs
}

func flattenHeaders(header http.Header) map[string]string {
	if len(header) == 0 {
		return map[string]string{}
	}
	out := make(map[string]string, len(header))
	for key, values := range header {
		out[key] = strings.Join(values, ", ")
	}
	return out
}

func headerFromMap(values map[string]string) http.Header {
	header := make(http.Header, len(values))
	for key, value := range values {
		header.Set(key, value)
	}
	return header
}

// hookRequestView builds the script-visible view of a proxied request. The
// proxy strips scheme/host before writing origin-form requests, so the caller
// supplies the real scheme.
func hookRequestView(req *http.Request, scheme string, body []byte) script.Request {
	target := req.URL.String()
	if req.URL.Scheme == "" || req.URL.Host == "" {
		target = scheme + "://" + req.Host + req.URL.RequestURI()
	}
	return script.Request{
		URL:     target,
		Method:  req.Method,
		Headers: flattenHeaders(req.Header),
		Body:    string(body),
	}
}

// applyHookRequest writes a rewritten view back onto the request.
func applyHookRequest(req *http.Request, view script.Request, maxBody int64) error {
	if view.Method != "" {
		req.Method = view.Method
	}
	if view.Headers != nil {
		req.Header = headerFromMap(view.Headers)
	}
	if view.URL != "" {
		parsed, err := url.Parse(view.URL)
		if err != nil {
			return fmt.Errorf("rewritten url: %w", err)
		}
		if parsed.Host != "" {
			req.Host = parsed.Host
		}
		req.URL.Path = parsed.Path
		req.URL.RawQuery = parsed.RawQuery
	}
	body := []byte(view.Body)
	if int64(len(body)) > maxBody {
		return fmt.Errorf("rewritten request body exceeds max size (%d > %d)", len(body), maxBody)
	}
	req.Body = io.NopCloser(bytes.NewReader(body))
	req.ContentLength = int64(len(body))
	if req.Header != nil {
		req.Header.Set("Content-Length", strconv.Itoa(len(body)))
	}
	return nil
}

func applyHookResponse(resp *http.Response, view script.Response, maxBody int64) error {
	if view.StatusCode > 0 {
		resp.StatusCode = view.StatusCode
		resp.Status = strconv.Itoa(view.StatusCode) + " " + http.StatusText(view.StatusCode)
	}
	if view.Headers != nil {
		resp.Header = headerFromMap(view.Headers)
	}
	body := []byte(view.Body)
	if int64(len(body)) > maxBody {
		return fmt.Errorf("rewritten response body exceeds max size (%d > %d)", len(body), maxBody)
	}
	resp.Body = io.NopCloser(bytes.NewReader(body))
	resp.ContentLength = int64(len(body))
	resp.Header.Set("Content-Length", strconv.Itoa(len(body)))
	return nil
}

// readBodyLimited drains a body up to limit+1 bytes to detect truncation.
func readBodyLimited(body io.ReadCloser, limit int64) ([]byte, bool, error) {
	if body == nil || body == http.NoBody {
		return nil, false, nil
	}
	defer body.Close()
	data, err := io.ReadAll(io.LimitReader(body, limit+1))
	if err != nil {
		return nil, false, err
	}
	truncated := int64(len(data)) > limit
	if truncated {
		data = data[:limit]
	}
	return data, truncated, nil
}
