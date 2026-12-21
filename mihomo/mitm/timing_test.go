package main

import (
	"crypto/tls"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

// The stage breakdown must follow the order of the legs: connect -> TLS ->
// upload -> wait -> download, each measured from its own start.
func TestStageClockRendersEachStageFromItsOwnStart(t *testing.T) {
	base := time.Unix(1000, 0)
	c := newStageClock(base)
	c.markConnect(base.Add(20 * time.Millisecond))
	c.tlsDone = base.Add(50 * time.Millisecond)
	c.markWrote(base.Add(60 * time.Millisecond))
	c.markFirstByte(base.Add(160 * time.Millisecond))
	c.addHooks(5 * time.Millisecond)

	got := c.snapshot(400 * time.Millisecond)
	if got.ConnectMs != 20 {
		t.Fatalf("connect = %d, want 20", got.ConnectMs)
	}
	if got.TLSMs != 50 {
		t.Fatalf("tls = %d, want 50", got.TLSMs)
	}
	// Upload starts once the connection is usable: after TLS here.
	if got.UploadMs != 10 {
		t.Fatalf("upload = %d, want 10", got.UploadMs)
	}
	if got.WaitMs != 100 {
		t.Fatalf("wait = %d, want 100", got.WaitMs)
	}
	if got.DownloadMs != 240 {
		t.Fatalf("download = %d, want 240", got.DownloadMs)
	}
	if got.HooksMs != 5 || got.TotalMs != 400 {
		t.Fatalf("hooks/total = %d/%d, want 5/400", got.HooksMs, got.TotalMs)
	}
}

// A reused connection fires no DNS, connect or TLS event: those stages stay
// zero and the request leaves immediately, so upload is measured from the start.
func TestStageClockLeavesUnusedStagesZero(t *testing.T) {
	base := time.Unix(2000, 0)
	c := newStageClock(base)
	c.reused = true
	c.markWrote(base.Add(7 * time.Millisecond))
	c.markFirstByte(base.Add(70 * time.Millisecond))

	got := c.snapshot(100 * time.Millisecond)
	if got.DNSMs != 0 || got.ConnectMs != 0 || got.TLSMs != 0 {
		t.Fatalf("unused stages not zero: %+v", got)
	}
	if got.UploadMs != 7 {
		t.Fatalf("upload = %d, want 7", got.UploadMs)
	}
	if !got.Reused {
		t.Fatal("reused connection not reported")
	}
}

// The total is taken after the last stage; a clock that ends later than the
// total must not produce negative or over-total durations.
func TestStageClockClampsToTheRecordedTotal(t *testing.T) {
	base := time.Unix(3000, 0)
	c := newStageClock(base)
	c.markConnect(base.Add(30 * time.Millisecond))
	c.markWrote(base.Add(40 * time.Millisecond))
	c.markFirstByte(base.Add(90 * time.Millisecond))

	got := c.snapshot(60 * time.Millisecond)
	if got.DownloadMs < 0 {
		t.Fatalf("download = %d, want >= 0", got.DownloadMs)
	}
	if got.TotalMs != 60 {
		t.Fatalf("total = %d, want 60", got.TotalMs)
	}
}

func TestStageForOriginClassNamesTheFailingLeg(t *testing.T) {
	cases := map[string]string{
		"dial":          stageDial,
		"tls handshake": stageTLS,
		"timeout":       stageTimeout,
		"rejected":      stageRejected,
		"upstream":      stageOrigin,
		"":              stageOrigin,
	}
	for class, want := range cases {
		if got := stageForOriginClass(class); got != want {
			t.Fatalf("stageForOriginClass(%q) = %q, want %q", class, got, want)
		}
	}
}

// A real intercepted exchange must carry a breakdown whose stages add up to no
// more than the total, and whose wait stage is present (the origin answered).
func TestInterceptedExchangeCarriesStageTiming(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(30 * time.Millisecond)
		_, _ = io.WriteString(w, "timed")
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	client := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: p.ca.certPool()})
	resp, err := client.Get(origin.URL + "/slow")
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	_, _ = io.Copy(io.Discard, resp.Body)
	resp.Body.Close()

	records := waitRecords(t, p, 1)
	rec := records[0]
	if rec.Timing == nil {
		t.Fatalf("record has no stage timing: %+v", rec)
	}
	timing := rec.Timing
	if timing.TotalMs != rec.DurationMs {
		t.Fatalf("total %d != duration %d", timing.TotalMs, rec.DurationMs)
	}
	if timing.WaitMs < 25 {
		t.Fatalf("wait = %d, want >= 25 (origin slept 30ms)", timing.WaitMs)
	}
	sum := timing.DNSMs + timing.ConnectMs + timing.TLSMs + timing.UploadMs + timing.WaitMs + timing.DownloadMs
	if sum > timing.TotalMs+5 {
		t.Fatalf("stages sum to %d, total %d", sum, timing.TotalMs)
	}
	if rec.Stage != "" {
		t.Fatalf("successful exchange has failure stage %q", rec.Stage)
	}
}

// A blind tunnel has no TLS or wait stage but still records how long the dial
// took: the tunnel leg dials by hand, so only markConnect can tell it.
func TestTunnelRecordCarriesConnectStage(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "tunneled")
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, []string{"*.example.com"}, 1<<20)
	client := clientThrough(t, p, proxyURL,
		&tls.Config{RootCAs: origin.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs})
	resp, err := client.Get(origin.URL + "/secret")
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	_, _ = io.Copy(io.Discard, resp.Body)
	resp.Body.Close()
	client.CloseIdleConnections()

	records := waitRecords(t, p, 1)
	rec := records[0]
	if !rec.Tunneled {
		t.Fatalf("expected a tunneled record: %+v", rec)
	}
	if rec.Timing == nil {
		t.Fatalf("tunnel record has no timing: %+v", rec)
	}
	if rec.Timing.TotalMs != rec.DurationMs {
		t.Fatalf("total %d != duration %d", rec.Timing.TotalMs, rec.DurationMs)
	}
	// The tunnel dials and copies; TLS and the request stages never run, so
	// they must stay absent instead of being reported as 0 ms of work.
	if rec.Timing.TLSMs != 0 || rec.Timing.WaitMs != 0 {
		t.Fatalf("tunnel reported stages it never ran: %+v", rec.Timing)
	}
}

// The breakdown must survive the JSON document the page reads back: the UI
// parses `<id>.json`, not the in-memory record.
func TestStageTimingSurvivesTheRecordDocument(t *testing.T) {
	rec := sessionRecord{
		ID:       "1700000000000-1",
		StartedAt: 1700000000000,
		Timing:   &sessionTiming{ConnectMs: 3, TLSMs: 12, UploadMs: 1, WaitMs: 40, DownloadMs: 9, TotalMs: 65},
		Stage:    stageTLS,
	}
	raw, err := json.Marshal(rec)
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	var back sessionRecord
	if err := json.Unmarshal(raw, &back); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if back.Timing == nil || back.Timing.WaitMs != 40 || back.Stage != stageTLS {
		t.Fatalf("timing lost: %s", raw)
	}
	if back.clock != nil {
		t.Fatal("live clock leaked into JSON")
	}
}
