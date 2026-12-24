package main

import (
	"testing"

	"github.com/metacubex/mihomo/listener"
	LC "github.com/metacubex/mihomo/listener/config"
)

func TestExternalTunConfFuncOverridesReportedTunState(t *testing.T) {
	prevFn := listener.ExternalTunConfFunc
	prevConf := listener.LastTunConf
	defer func() {
		listener.ExternalTunConfFunc = prevFn
		listener.LastTunConf = prevConf
	}()

	listener.LastTunConf = LC.Tun{Enable: false}
	listener.ExternalTunConfFunc = func() (LC.Tun, bool) {
		return LC.Tun{Enable: true, Device: "vpn-tun", MTU: 1500}, true
	}

	got := listener.GetTunConf()
	if !got.Enable || got.Device != "vpn-tun" || got.MTU != 1500 {
		t.Fatalf("unexpected GetTunConf() while external TUN active: %+v", got)
	}

	listener.ExternalTunConfFunc = func() (LC.Tun, bool) {
		return LC.Tun{}, false
	}
	got = listener.GetTunConf()
	if got.Enable {
		t.Fatalf("expected GetTunConf().Enable == false after external TUN stopped, got %+v", got)
	}
}
