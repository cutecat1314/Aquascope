package toolbox

import (
	"encoding/json"
	"fmt"
	"net"
	"testing"
)

func startIperfServerOnFreePort(t *testing.T) (int, IperfServerInfo) {
	t.Helper()
	for attempt := 0; attempt < 20; attempt++ {
		listener, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		port := listener.Addr().(*net.TCPAddr).Port
		_ = listener.Close()

		var info IperfServerInfo
		raw := HandleStartIperfServer(fmt.Sprintf(`{"port":%d}`, port))
		if err := json.Unmarshal([]byte(raw), &info); err != nil {
			t.Fatalf("decode server info %q: %v", raw, err)
		}
		if info.Error == "" && info.Port == port {
			if info.UDP {
				return port, info
			}
			// TCP bound but UDP was unavailable (another process can hold the
			// UDP half of an ephemeral port). Retry with a fresh port.
			HandleStopIperfServer()
			continue
		}
		// Another process can grab the ephemeral port after the probe listener
		// closes. Pick a fresh port instead of making the whole gate flaky.
		HandleStopIperfServer()
		if info.Error != iperfErrorPortInUse {
			t.Fatalf("server failed: %+v", info)
		}
	}
	t.Fatal("could not bind a free iperf port after retries")
	return 0, IperfServerInfo{}
}

func TestIperfBridgeRoundTrip(t *testing.T) {
	port, info := startIperfServerOnFreePort(t)
	defer HandleStopIperfServer()
	if info.Error != "" || info.Port != port || !info.UDP {
		t.Fatalf("server failed: %+v", info)
	}
	var state map[string]any
	raw := HandleStartIperfClient(fmt.Sprintf(`{"hosts":["127.0.0.1"],"port":%d,"protocol":"tcp","direction":"bidir","parallel":2,"duration":1}`, port))
	if err := json.Unmarshal([]byte(raw), &state); err != nil {
		t.Fatal(err)
	}
	if state["role"] != "client" || state["phase"] != "done" || state["error"] != "" || state["direction"] != "bidir" {
		t.Fatalf("unexpected state %s", raw)
	}
	for _, key := range []string{"upload-result", "download-result"} {
		flow, ok := state[key].(map[string]any)
		if !ok || flow["bitrate"].(float64) <= 0 {
			t.Fatalf("missing %s in %s", key, raw)
		}
	}
	var busy IperfServerInfo
	_ = json.Unmarshal([]byte(HandleStartIperfServer(fmt.Sprintf(`{"port":%d}`, port))), &busy)
	if busy.Error != "" {
		t.Fatalf("restarting the server on the same port failed: %+v", busy)
	}
	occupied, err := net.Listen("tcp", ":0")
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()
	var taken IperfServerInfo
	_ = json.Unmarshal([]byte(HandleStartIperfServer(fmt.Sprintf(`{"port":%d}`, occupied.Addr().(*net.TCPAddr).Port))), &taken)
	if taken.Error != iperfErrorPortInUse {
		t.Fatalf("expected port in use, got %+v", taken)
	}
}
