package main

import (
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// Loopback-only read-only admin HTTP API for MCP and local diagnostics.
//
// Enabled only when Config.AdminListen and Config.AdminSecret are both set.
// Every request requires `Authorization: Bearer <AdminSecret>`. All returned
// headers are already masked by capture.go, and body previews are bounded.

const adminPreviewMaxBytes = 32 * 1024

func (p *Proxy) startAdmin(listenAddr, secret string) error {
	listenAddr = strings.TrimSpace(listenAddr)
	secret = strings.TrimSpace(secret)
	if listenAddr == "" {
		return nil
	}
	if secret == "" {
		return errors.New("adminListen requires a non-empty adminSecret")
	}
	host, _, err := net.SplitHostPort(listenAddr)
	if err != nil {
		return fmt.Errorf("admin listen address: %w", err)
	}
	if !isLoopbackHost(host) && host != "::1" {
		return fmt.Errorf("MITM admin listener must bind to loopback, got %q", host)
	}
	ln, err := net.Listen("tcp", listenAddr)
	if err != nil {
		return fmt.Errorf("admin listen %s: %w", listenAddr, err)
	}
	p.adminLn = ln
	p.adminSecret = secret
	p.adminSrv = &http.Server{
		Handler:           http.HandlerFunc(p.serveAdmin),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       30 * time.Second,
	}
	p.wg.Add(1)
	go func() {
		defer p.wg.Done()
		_ = p.adminSrv.Serve(ln)
	}()
	return nil
}

// AdminAddr returns the bound admin address, or empty if disabled.
func (p *Proxy) AdminAddr() string {
	if p.adminLn == nil {
		return ""
	}
	return p.adminLn.Addr().String()
}

func (p *Proxy) adminAuthorized(r *http.Request) bool {
	auth := strings.TrimSpace(r.Header.Get("Authorization"))
	const prefix = "Bearer "
	if !strings.HasPrefix(auth, prefix) {
		return false
	}
	got := []byte(strings.TrimSpace(auth[len(prefix):]))
	want := []byte(p.adminSecret)
	return len(got) == len(want) && subtle.ConstantTimeCompare(got, want) == 1
}

func (p *Proxy) serveAdmin(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	if r.Method != http.MethodGet {
		w.WriteHeader(http.StatusMethodNotAllowed)
		_, _ = w.Write([]byte(`{"error":"method_not_allowed"}`))
		return
	}
	if !p.adminAuthorized(r) {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = w.Write([]byte(`{"error":"unauthorized"}`))
		return
	}
	switch {
	case r.URL.Path == "/mitm/status":
		_, _ = w.Write([]byte(p.StatusJSON()))
	case r.URL.Path == "/mitm/records":
		p.serveAdminRecords(w, r)
	case strings.HasPrefix(r.URL.Path, "/mitm/records/"):
		id := strings.TrimPrefix(r.URL.Path, "/mitm/records/")
		p.serveAdminRecordDetail(w, id)
	default:
		w.WriteHeader(http.StatusNotFound)
		_, _ = w.Write([]byte(`{"error":"not_found"}`))
	}
}

func (p *Proxy) serveAdminRecords(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	limit := 50
	if raw := strings.TrimSpace(q.Get("limit")); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
			limit = parsed
		}
	}
	if limit > 200 {
		limit = 200
	}
	hostFilter := strings.ToLower(strings.TrimSpace(q.Get("host")))
	methodFilter := strings.ToUpper(strings.TrimSpace(q.Get("method")))
	statusFilter := 0
	if raw := strings.TrimSpace(q.Get("status")); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil {
			statusFilter = parsed
		}
	}
	errorsOnly := q.Get("errorsOnly") == "1" || strings.EqualFold(q.Get("errorsOnly"), "true")

	all := p.rec.list()
	matched := make([]sessionRecord, 0, limit)
	for i := len(all) - 1; i >= 0 && len(matched) < limit; i-- {
		rec := all[i]
		if hostFilter != "" && !strings.Contains(strings.ToLower(rec.Host), hostFilter) {
			continue
		}
		if methodFilter != "" && strings.ToUpper(rec.Method) != methodFilter {
			continue
		}
		if statusFilter > 0 && rec.Status != statusFilter {
			continue
		}
		if errorsOnly && rec.Error == "" && rec.Status < 400 {
			continue
		}
		matched = append(matched, rec)
	}
	payload, _ := json.Marshal(map[string]any{
		"total":   len(all),
		"records": matched,
	})
	_, _ = w.Write(payload)
}

func (p *Proxy) serveAdminRecordDetail(w http.ResponseWriter, id string) {
	id = strings.TrimSpace(id)
	if id == "" || strings.ContainsAny(id, "/\\") {
		w.WriteHeader(http.StatusBadRequest)
		_, _ = w.Write([]byte(`{"error":"invalid_id"}`))
		return
	}
	var found *sessionRecord
	for _, rec := range p.rec.list() {
		if rec.ID == id {
			copyRec := rec
			found = &copyRec
			break
		}
	}
	if found == nil {
		w.WriteHeader(http.StatusNotFound)
		_, _ = w.Write([]byte(`{"error":"record_not_found"}`))
		return
	}
	reqPreview := previewBodyFile(
		found.ReqBodyFile,
		firstHeader(found.ReqHeaders, "Content-Encoding"),
		firstHeader(found.ReqHeaders, "Content-Type"),
		adminPreviewMaxBytes,
	)
	respPreview := previewBodyFile(
		found.RespBodyFile,
		firstHeader(found.RespHeaders, "Content-Encoding"),
		firstHeader(found.RespHeaders, "Content-Type"),
		adminPreviewMaxBytes,
	)
	payload, _ := json.Marshal(map[string]any{
		"record":      found,
		"reqPreview":  reqPreview,
		"respPreview": respPreview,
	})
	_, _ = w.Write(payload)
}

func firstHeader(headers map[string][]string, key string) string {
	for k, vals := range headers {
		if strings.EqualFold(k, key) && len(vals) > 0 {
			return vals[0]
		}
	}
	return ""
}
