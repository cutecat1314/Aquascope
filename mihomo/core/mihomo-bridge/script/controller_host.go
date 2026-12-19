package script

import (
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

// ControllerHost backs $httpClient with the local external-controller only.
//
// Surge scripts may call arbitrary URLs; in this app the engine lives in the
// app process, so arbitrary egress would bypass the tunnel entirely. Restricting
// the client to the exact controller origin keeps cron scripts useful (switch
// proxy, query configs, read connections) without opening a covert channel.
// The host performs plain HTTP synchronously, matching the engine contract.
type ControllerHost struct {
	base    *url.URL
	secret  string
	client  *http.Client
	mu      sync.Mutex
	store   map[string]string
	notices []string
}

const (
	controllerTimeoutMs  = 8000
	controllerBodyLimit  = 1 << 20
	allowedMethodsString = "GET,POST,PUT,PATCH,DELETE,HEAD,OPTIONS"
)

// NewControllerHost validates that baseURL is loopback and returns a host that
// only answers requests to that origin.
func NewControllerHost(baseURL, secret string) (*ControllerHost, error) {
	u, err := url.Parse(strings.TrimSpace(baseURL))
	if err != nil || u.Scheme != "http" || u.Host == "" {
		return nil, errors.New("invalid controller base url")
	}
	host := u.Hostname()
	if host != "127.0.0.1" && host != "localhost" {
		return nil, errors.New("controller base must be loopback")
	}
	return &ControllerHost{
		base:   u,
		secret: secret,
		client: &http.Client{
			Timeout: controllerTimeoutMs * time.Millisecond,
			CheckRedirect: func(*http.Request, []*http.Request) error {
				return http.ErrUseLastResponse
			},
		},
		store: map[string]string{},
	}, nil
}

// HTTP performs one request against the controller origin.
func (h *ControllerHost) HTTP(req Request) (Response, error) {
	target, err := url.Parse(strings.TrimSpace(req.URL))
	if err != nil || target.Scheme != "http" || target.Host == "" {
		return Response{}, errors.New("httpClient: only absolute http URLs are supported")
	}
	if target.Scheme != h.base.Scheme || target.Host != h.base.Host {
		return Response{}, errors.New("httpClient: only the local external-controller is reachable (" + h.base.String() + ")")
	}
	method := strings.ToUpper(strings.TrimSpace(req.Method))
	if method == "" {
		method = "GET"
	}
	switch method {
	case "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS":
	default:
		return Response{}, errors.New("httpClient: unsupported method " + method)
	}
	if len(req.Body) > controllerBodyLimit {
		return Response{}, errors.New("httpClient: body exceeds 1 MiB")
	}
	var body io.Reader
	if req.Body != "" {
		body = strings.NewReader(req.Body)
	}
	httpReq, err := http.NewRequest(method, target.String(), body)
	if err != nil {
		return Response{}, err
	}
	for k, v := range req.Headers {
		if strings.EqualFold(k, "host") {
			continue
		}
		httpReq.Header.Set(k, v)
	}
	if h.secret != "" && httpReq.Header.Get("Authorization") == "" {
		httpReq.Header.Set("Authorization", "Bearer "+h.secret)
	}
	resp, err := h.client.Do(httpReq)
	if err != nil {
		return Response{}, errors.New("httpClient: " + err.Error())
	}
	defer resp.Body.Close()
	data, readErr := io.ReadAll(io.LimitReader(resp.Body, controllerBodyLimit))
	if readErr != nil {
		return Response{}, errors.New("httpClient: " + readErr.Error())
	}
	headers := map[string]string{}
	for k := range resp.Header {
		headers[k] = resp.Header.Get(k)
	}
	return Response{StatusCode: resp.StatusCode, Headers: headers, Body: string(data)}, nil
}

// PersistentRead returns "" when the key is absent.
func (h *ControllerHost) PersistentRead(key string) string {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.store[key]
}

// PersistentWrite stores a value in memory; the caller persists the snapshot.
func (h *ControllerHost) PersistentWrite(key, value string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.store[key] = value
}

// Notify records a notification instead of posting it.
func (h *ControllerHost) Notify(title, subtitle, body string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.notices = append(h.notices, strings.TrimSpace(title+" | "+subtitle+" | "+body))
}

// Snapshot returns a copy of the store.
func (h *ControllerHost) Snapshot() map[string]string {
	h.mu.Lock()
	defer h.mu.Unlock()
	out := make(map[string]string, len(h.store))
	for k, v := range h.store {
		out[k] = v
	}
	return out
}
