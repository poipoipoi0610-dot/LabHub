package tailscale

import (
	"net/netip"
	"reflect"
	"testing"
)

func TestStatusUsesVisibleNodeIDsAndOverlayAddresses(t *testing.T) {
	devices, err := parseStatus([]byte(`{
		"BackendState":"Running",
		"Self":{"ID":"s","DNSName":"my-mac.example.ts.net.","HostName":"Mac","Online":true,"OS":"macOS","TailscaleIPs":["fd7a:115c:a1e0::b","100.64.2.1","100.64.2.1"]},
		"Peer":{
			"nodekey:ignore-rotating-key":{"ID":"p","HostName":"offline","Online":false,"OS":"linux","TailscaleIPs":["100.65.2.2","127.0.0.1","10.0.0.1"],"AllowedIPs":["192.168.0.0/16"],"InNetworkMap":true},
			"nodekey:evicted":{"ID":"old","InNetworkMap":false},
			"nodekey:sharing":{"ID":"hidden","ShareeNode":true},
			"nodekey:missing-id":{"HostName":"incomplete"}
		}
	}`))
	if err != nil {
		t.Fatal(err)
	}
	want := []Device{
		{ID: "p", Name: "offline", OS: "linux", IPs: []string{"100.65.2.2"}},
		{ID: "s", Name: "my-mac", OS: "macOS", IPs: []string{"100.64.2.1", "fd7a:115c:a1e0::b"}, Self: true, Online: true},
	}
	if !reflect.DeepEqual(devices, want) {
		t.Fatalf("devices = %+v", devices)
	}
}

func TestUnavailableDiscovery(t *testing.T) {
	for _, raw := range []string{`{}`, `{"BackendState":"NeedsLogin","Self":{"ID":"s"}}`, `{"BackendState":"Running","Self":{}}`, `{"Self":`} {
		if _, err := parseStatus([]byte(raw)); err == nil {
			t.Errorf("accepted %s", raw)
		}
	}
}

func TestOverlayRanges(t *testing.T) {
	for _, raw := range []string{"127.0.0.1", "::", "::1", "0.0.0.0", "100.63.255.255", "100.128.0.0", "fd7a:115c:a1e1::1", "fd7a:115c:a1e0::1%en0"} {
		if IsOverlayIP(netip.MustParseAddr(raw)) {
			t.Errorf("allowed %s", raw)
		}
	}
	for _, raw := range []string{"100.64.0.1", "100.127.255.254", "fd7a:115c:a1e0:1::1"} {
		if !IsOverlayIP(netip.MustParseAddr(raw)) {
			t.Errorf("rejected %s", raw)
		}
	}
}
