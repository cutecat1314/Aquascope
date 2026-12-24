package main

import (
	"crypto/sha256"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// sessionRecord is one captured HTTP exchange. Headers are masked before they
// are stored so tokens never reach the UI, JSONL history, or disk.
type sessionRecord struct {
	ID           string              `json:"id"`
	StartedAt    int64               `json:"startedAt"`
	DurationMs   int64               `json:"durationMs"`
	Host         string              `json:"host"`
	Method       string              `json:"method"`
	Path         string              `json:"path"`
	Status       int                 `json:"status"`
	Tunneled     bool                `json:"tunneled"`
	Truncated    bool                `json:"truncated"`
	ReqBytes     int64               `json:"reqBytes"`
	RespBytes    int64               `json:"respBytes"`
	ReqHeaders   map[string][]string `json:"reqHeaders"`
	RespHeaders  map[string][]string `json:"respHeaders"`
	ReqBodyFile  string              `json:"reqBodyFile,omitempty"`
	RespBodyFile string              `json:"respBodyFile,omitempty"`
	// Protocol and TLS metadata make a captured exchange self-describing: the
	// client and origin legs are separate connections and may negotiate
	// different HTTP versions, ALPN values and cipher suites.
	ClientProtocol string               `json:"clientProtocol,omitempty"`
	OriginProtocol string               `json:"originProtocol,omitempty"`
	ClientTLS      *tlsSessionSnapshot  `json:"clientTls,omitempty"`
	OriginTLS      *tlsSessionSnapshot  `json:"originTls,omitempty"`
	ClientHello    *clientHelloSnapshot `json:"clientHello,omitempty"`
	HookErrors        []string             `json:"hookErrors,omitempty"`
	Timing            *sessionTiming       `json:"timing,omitempty"`
	Stage             string               `json:"stage,omitempty"`
	Error             string               `json:"error,omitempty"`
	PassthroughReason string               `json:"passthroughReason,omitempty"`
	// clock is the live stage breakdown; finish renders it into Timing once
	// the total is known. Unexported, so it never reaches JSON or disk.
	clock *stageClock
}

// tlsSessionSnapshot is the negotiated state of one TLS leg. Certificate
// metadata is descriptive only: no private key, session key or raw certificate
// is copied into the capture document.
type tlsSessionSnapshot struct {
	Version     string `json:"version"`
	CipherSuite string `json:"cipherSuite"`
	ALPN        string `json:"alpn"`
	ServerName  string `json:"serverName"`
	PeerSubject string `json:"peerSubject"`
	PeerIssuer  string `json:"peerIssuer"`
	PeerSHA256  string `json:"peerSha256"`
}

// clientHelloSnapshot records what a client offered before the handshake
// completed. It is especially useful on client-tls failures, where there is no
// HTTP request and therefore no request header or negotiated state to inspect.
type clientHelloSnapshot struct {
	ServerName string   `json:"serverName"`
	ALPN       []string `json:"alpn"`
	Versions   []string `json:"versions"`
}

func tlsSessionFromState(state *tls.ConnectionState) *tlsSessionSnapshot {
	if state == nil {
		return nil
	}
	out := &tlsSessionSnapshot{
		Version:     tls.VersionName(state.Version),
		CipherSuite: tls.CipherSuiteName(state.CipherSuite),
		ALPN:        state.NegotiatedProtocol,
		ServerName:  state.ServerName,
	}
	if len(state.PeerCertificates) > 0 {
		cert := state.PeerCertificates[0]
		out.PeerSubject = cert.Subject.String()
		out.PeerIssuer = cert.Issuer.String()
		out.PeerSHA256 = fmt.Sprintf("%X", sha256.Sum256(cert.Raw))
	}
	return out
}

func captureClientHello(hello *tls.ClientHelloInfo) *clientHelloSnapshot {
	if hello == nil {
		return nil
	}
	out := &clientHelloSnapshot{
		ServerName: hello.ServerName,
		ALPN:       append([]string{}, hello.SupportedProtos...),
		Versions:   make([]string, 0, len(hello.SupportedVersions)),
	}
	for _, version := range hello.SupportedVersions {
		out.Versions = append(out.Versions, tls.VersionName(version))
	}
	return out
}

// sessionTiming is the stage breakdown of one exchange, in whole milliseconds.
// A zero value means "under 1 ms or not applicable" (a reused connection has no
// connect or TLS stage, a plain http:// origin has no TLS stage), so the UI
// lists the stages that ran instead of inventing durations.
//
//	connect  TCP handshake towards the origin (or the upstream chain)
//	tls      TLS handshake towards the origin
//	upload   writing the request (headers and body) after the connection is up
//	wait     from the request being written to the first response byte
//	download from the first response byte to the last one handed to the client
//	hooks    script hooks of both phases, included in the total but shown apart
type sessionTiming struct {
	DNSMs      int64 `json:"dnsMs"`
	ConnectMs  int64 `json:"connectMs"`
	TLSMs      int64 `json:"tlsMs"`
	UploadMs   int64 `json:"uploadMs"`
	WaitMs     int64 `json:"waitMs"`
	DownloadMs int64 `json:"downloadMs"`
	HooksMs    int64 `json:"hooksMs"`
	TotalMs    int64 `json:"totalMs"`
	Reused     bool  `json:"reused,omitempty"`
}

// Failure stages. A record that failed says which leg broke, so the UI never has
// to guess from the error text: the text itself stays as net/http wrote it.
const (
	stageRequest       = "request"        // reading the client's request body
	stageRequestHooks  = "request-hooks"  // applying a rewritten request
	stageDial          = "dial"           // TCP/TLS connect towards the origin
	stageTLS           = "tls"            // origin certificate or handshake
	stageTimeout       = "timeout"        // deadline while waiting for the origin
	stageRejected      = "rejected"       // upstream proxy refused the CONNECT
	stageOrigin        = "origin"         // other origin-leg I/O
	stageResponse      = "response"       // reading the origin's response
	stageResponseHooks = "response-hooks" // applying a rewritten response
	stageClient        = "client"         // writing to the client
	stageClientTLS     = "client-tls"     // the client refused our certificate
)

var sensitiveKey = regexp.MustCompile(`(?i)(authorization|cookie|set-cookie|x-api-key|api-key|token|secret|password|session)`)

// maskHeaderValues returns a copy of in with sensitive values replaced.
func maskHeaderValues(in http.Header) map[string][]string {
	out := make(map[string][]string, len(in))
	for key, values := range in {
		if sensitiveKey.MatchString(key) {
			masked := make([]string, len(values))
			for i := range values {
				masked[i] = "***"
			}
			out[key] = masked
			continue
		}
		out[key] = append([]string(nil), values...)
	}
	return out
}

// recorder keeps the last max records in memory and writes captured bodies to
// dir (bounded by maxBody bytes per body). Every finished record is also written
// to dir as `<id>.json`, because the proxy runs in whichever process started it
// (the VPN extension while the tunnel is up, the UI page while it is down) and
// the two hold separate library instances: only the files are visible to both.
type recorder struct {
	mu          sync.Mutex
	dir         string
	maxBody     int
	max         int
	nextID      int64
	records     []sessionRecord
	persistRE   *regexp.Regexp
	persistRule string
	persistMax  int64
}

func newRecorder(dir string, maxBody, max int) *recorder {
	if max <= 0 {
		max = 200
	}
	rec := &recorder{dir: dir, maxBody: maxBody, max: max}
	rec.load()
	return rec
}

func (r *recorder) newID() string {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.nextID++
	return fmt.Sprintf("%d-%d", time.Now().UnixMilli(), r.nextID)
}

// add appends a finished record (ring buffer, oldest dropped).
func (r *recorder) add(rec sessionRecord) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.records = append(r.records, rec)
	r.persist(rec)
	r.persistMatched(rec)
	if len(r.records) > r.max {
		r.records = r.records[len(r.records)-r.max:]
	}
	r.pruneRecordFiles()
}

// persist writes one record document. Headers were masked by the caller, so the
// document is as safe to read as the in-memory copy. Failures are silent: the
// in-memory ring stays authoritative for this process.
func (r *recorder) persist(rec sessionRecord) {
	if r.dir == "" || rec.ID == "" {
		return
	}
	if err := os.MkdirAll(r.dir, 0o700); err != nil {
		return
	}
	payload, err := json.Marshal(rec)
	if err != nil {
		return
	}
	_ = os.WriteFile(r.recordFile(rec.ID), payload, 0o600)
}

func (r *recorder) recordFile(id string) string {
	return filepath.Join(r.dir, id+".json")
}

// pruneRecordFiles keeps the newest max record documents and removes the body
// files of the records it evicts, so the directory is bounded exactly like the
// in-memory ring even when two processes share it.
// Order comes from the creation timestamp encoded in the document name, with
// the file mtime as tie-breaker, so the result does not depend on how coarse
// the filesystem timestamps are.
func (r *recorder) pruneRecordFiles() {
	if r.dir == "" {
		return
	}
	entries, err := os.ReadDir(r.dir)
	if err != nil {
		return
	}
	type doc struct {
		name   string
		millis int64
		mtime  time.Time
	}
	docs := make([]doc, 0, len(entries))
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".json") {
			continue
		}
		millis := idMillis(e.Name())
		var mtime time.Time
		if millis == 0 {
			info, err := e.Info()
			if err != nil {
				continue
			}
			mtime = info.ModTime()
		}
		docs = append(docs, doc{name: e.Name(), millis: millis, mtime: mtime})
	}
	if len(docs) <= r.max {
		return
	}
	sort.Slice(docs, func(i, j int) bool {
		if docs[i].millis != docs[j].millis {
			return docs[i].millis < docs[j].millis
		}
		if !docs[i].mtime.Equal(docs[j].mtime) {
			return docs[i].mtime.Before(docs[j].mtime)
		}
		return docs[i].name < docs[j].name
	})
	for _, d := range docs[:len(docs)-r.max] {
		if err := os.Remove(filepath.Join(r.dir, d.name)); err != nil {
			// Keep the bodies while the document still exists; the next prune can
			// retry the whole pair instead of leaving a document without bodies.
			continue
		}
		id := strings.TrimSuffix(d.name, ".json")
		for _, suffix := range []string{".req", ".resp"} {
			_ = os.Remove(filepath.Join(r.dir, id+suffix))
		}
	}
}

// idMillis returns the creation timestamp encoded in a capture file name
// (`<unixMilli>-<seq>.json`, `.req`, or `.resp`), or 0 when the name does not
// follow that shape.
func idMillis(name string) int64 {
	base := name
	for _, suffix := range []string{".json", ".req", ".resp"} {
		if strings.HasSuffix(base, suffix) {
			base = strings.TrimSuffix(base, suffix)
			break
		}
	}
	idx := strings.Index(base, "-")
	if idx <= 0 {
		return 0
	}
	value, err := strconv.ParseInt(base[:idx], 10, 64)
	if err != nil {
		return 0
	}
	return value
}

// load reads the record documents already in dir, newest max first into the
// ring, so a restarted proxy reports the same history the UI reads from disk.
// Unreadable or malformed documents are skipped.
func (r *recorder) load() {
	if r.dir == "" {
		return
	}
	entries, err := os.ReadDir(r.dir)
	if err != nil {
		return
	}
	recs := make([]sessionRecord, 0, len(entries))
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".json") {
			continue
		}
		payload, err := os.ReadFile(filepath.Join(r.dir, e.Name()))
		if err != nil {
			continue
		}
		var rec sessionRecord
		if err := json.Unmarshal(payload, &rec); err != nil || rec.ID == "" {
			continue
		}
		recs = append(recs, rec)
	}
	sort.SliceStable(recs, func(i, j int) bool { return recs[i].StartedAt < recs[j].StartedAt })
	if len(recs) > r.max {
		recs = recs[len(recs)-r.max:]
	}
	r.records = recs
}

// saveBody writes a captured body (already truncated by the caller) and
// returns the file path relative to the capture dir.
func (r *recorder) saveBody(id, kind string, data []byte) string {
	if r.dir == "" || len(data) == 0 {
		return ""
	}
	if err := os.MkdirAll(r.dir, 0o700); err != nil {
		return ""
	}
	name := filepath.Join(r.dir, id+"."+kind)
	if err := os.WriteFile(name, data, 0o600); err != nil {
		return ""
	}
	return name
}

func (r *recorder) list() []sessionRecord {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := make([]sessionRecord, len(r.records))
	copy(out, r.records)
	return out
}

func (r *recorder) recentJSON(limit int) string {
	records := r.list()
	if limit > 0 && len(records) > limit {
		records = records[len(records)-limit:]
	}
	payload, _ := json.Marshal(records)
	return string(payload)
}

// cleanBodies keeps the newest keep body files and removes older ones.
// Ordering follows the creation timestamp encoded in `<unixMilli>-<seq>.req|resp`
// (matching ArkTS cleanBodiesWith), falling back to mtime only for foreign names.
func (r *recorder) cleanBodies(keep int) int {
	if r.dir == "" || keep < 0 {
		return 0
	}
	entries, err := os.ReadDir(r.dir)
	if err != nil {
		return 0
	}
	type fileInfo struct {
		name   string
		millis int64
		mtime  time.Time
	}
	files := make([]fileInfo, 0, len(entries))
	for _, e := range entries {
		if e.IsDir() || (!strings.HasSuffix(e.Name(), ".req") && !strings.HasSuffix(e.Name(), ".resp")) {
			continue
		}
		millis := idMillis(e.Name())
		var mtime time.Time
		if millis == 0 {
			info, err := e.Info()
			if err != nil {
				continue
			}
			mtime = info.ModTime()
		}
		files = append(files, fileInfo{name: e.Name(), millis: millis, mtime: mtime})
	}
	if len(files) <= keep {
		return 0
	}
	sort.Slice(files, func(i, j int) bool {
		if files[i].millis != files[j].millis {
			return files[i].millis < files[j].millis
		}
		if !files[i].mtime.Equal(files[j].mtime) {
			return files[i].mtime.Before(files[j].mtime)
		}
		return files[i].name < files[j].name
	})
	removed := 0
	for i := 0; i < len(files)-keep; i++ {
		if err := os.Remove(filepath.Join(r.dir, files[i].name)); err == nil {
			removed++
		}
	}
	return removed
}
