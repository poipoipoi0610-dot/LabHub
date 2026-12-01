package hub

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"labhub/internal/model"
	"labhub/internal/tailscale"
)

type testTransport func(*http.Request) (*http.Response, error)

func (f testTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func setTail(s *Server, body string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(http.MethodPut, "http://localhost/api/tailscale/selection", strings.NewReader(body))
	r.RemoteAddr = "127.0.0.1:3000"
	r.Header.Set("Authorization", "Bearer "+s.cfg.ViewerToken)
	r.Header.Set("Origin", "http://localhost")
	r.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	s.Handler().ServeHTTP(w, r)
	return w
}

func tailDevice(t *testing.T, s *Server, id string) model.Device {
	t.Helper()
	for _, d := range getDevices(t, s, s.cfg.ViewerToken).Devices {
		if d.ID == "ts:"+id {
			return d
		}
	}
	t.Fatalf("device %s missing", id)
	return model.Device{}
}

func tailPeers() []tailscale.Device {
	return []tailscale.Device{
		{ID: "self", Name: "Hub", Self: true, Online: true, IPs: []string{"100.64.1.1"}},
		{ID: "peer", Name: "Mac", Online: true, OS: "macOS", IPs: []string{"100.64.1.2"}},
	}
}

func TestTailMonitoringLifecycle(t *testing.T) {
	s, c := fixture(t)
	ctx := context.Background()
	peers := tailPeers()
	var discoveryErr error
	s.tail.discover = func(context.Context) ([]tailscale.Device, error) { return peers, discoveryErr }
	s.tail.client.Transport = testTransport(func(*http.Request) (*http.Response, error) {
		t.Error("contacted an unselected node")
		return nil, errors.New("unexpected pull")
	})
	s.pollTail(ctx)
	if len(getDevices(t, s, c.ViewerToken).Devices) != len(c.Peers) {
		t.Fatal("unselected device in overview")
	}
	if w := setTail(s, `{"ids":["peer"],"previous_ids":[]}`); w.Code != 200 {
		t.Fatal(w.Body.String())
	}
	initial := tailDevice(t, s, "peer")
	if initial.OS != "macOS" || len(initial.IPs) != 1 || initial.IPs[0] != "100.64.1.2" || initial.Snapshot != nil || initial.Status != "pending" {
		t.Fatalf("new device lacks discovery metadata: %+v", initial)
	}
	sample := snapshot()
	sample.ID, sample.Timestamp = "peer", s.now()
	payload, _ := json.Marshal(sample)
	calls := 0
	s.tail.client.Transport = testTransport(func(r *http.Request) (*http.Response, error) {
		calls++
		if r.URL.String() != "http://"+peers[1].IPs[0]+":7332/api/metrics" || r.Method != http.MethodGet || r.Header.Get("Authorization") != "" {
			t.Errorf("unexpected pull %v", r.URL)
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(string(payload)))}, nil
	})
	s.pollTail(ctx)
	d := tailDevice(t, s, "peer")
	if calls != 1 || d.Status != "online" || d.Snapshot == nil || d.Snapshot.ID != "ts:peer" || d.LastSeen == nil || len(d.History) != 1 {
		t.Fatalf("measured device %+v, calls %d", d, calls)
	}
	restarted, err := New(c, "", false)
	if err != nil {
		t.Fatal(err)
	}
	restarted.now = func() time.Time { return s.now().Add(20 * time.Second) }
	d = tailDevice(t, restarted, "peer")
	if d.Status == "online" || d.Snapshot == nil {
		t.Fatalf("restart lost snapshot or restored stale health %+v", d)
	}
	restarted.tail.discover, restarted.tail.client = s.tail.discover, s.tail.client
	peers[1].IPs = []string{"100.64.1.8"}
	restarted.pollTail(ctx)
	d = tailDevice(t, restarted, "peer")
	if calls != 2 || d.Status != "online" || len(d.IPs) != 1 || d.IPs[0] != peers[1].IPs[0] {
		t.Fatal("did not resume polling new IP after restart")
	}
	if d.LastSeen == nil || !d.LastSeen.Equal(sample.Timestamp) || !d.History[0].Timestamp.Equal(sample.Timestamp) {
		t.Fatal("re-reading cached measurement refreshed the original observation")
	}
	peers[1].Online = false
	restarted.pollTail(ctx)
	if calls != 2 || tailDevice(t, restarted, "peer").Status != "offline" {
		t.Fatal("offline device polled or mislabelled")
	}
	peers = peers[:1]
	restarted.pollTail(ctx)
	d = tailDevice(t, restarted, "peer")
	if calls != 2 || d.Status != "discovery_unavailable" || d.OS != "macOS" || len(d.IPs) != 1 || d.IPs[0] != "100.64.1.8" {
		t.Fatal("removed node was polled or lost its last discovery metadata")
	}
	discoveryErr = errors.New("Tailscale signed out")
	restarted.pollTail(ctx)
	if calls != 2 || tailDevice(t, restarted, "peer").Status != "discovery_unavailable" {
		t.Fatal("failed discovery used stale address or status")
	}
	w := request(restarted, "GET", "/api/tailscale/devices", c.ViewerToken, nil)
	var list inventory
	if json.Unmarshal(w.Body.Bytes(), &list) != nil || len(list.Devices) != 1 || list.Devices[0].Visible || !list.Devices[0].Selected || list.DiscoveryError == "" {
		t.Fatalf("lost saved selections during discovery failure %s", w.Body.String())
	}
	if w := setTail(restarted, `{"ids":[],"previous_ids":["peer"]}`); w.Code != 200 {
		t.Fatal(w.Body.String())
	}
	peers, discoveryErr = tailPeers(), nil
	restarted.pollTail(ctx)
	if calls != 2 || len(getDevices(t, restarted, c.ViewerToken).Devices) != len(c.Peers) {
		t.Fatal("continued monitoring after deselection")
	}
}

func TestTailHTTPResultStates(t *testing.T) {
	s, _ := fixture(t)
	node := tailPeers()[1]
	valid := snapshot()
	valid.ID, valid.Timestamp = node.ID, s.now()
	stale := valid
	stale.Timestamp = stale.Timestamp.Add(-2 * time.Minute)
	wrong := valid
	wrong.ID = "different"
	for _, tc := range []struct {
		name       string
		httpStatus int
		payload    any
		want       string
	}{
		{"no listener", 0, nil, "collector_unavailable"},
		{"sampling error", 503, nil, "metrics_unavailable"},
		{"wrong node", 200, wrong, "metrics_unavailable"},
		{"missing CPU", 200, map[string]any{"id": node.ID, "os": "darwin", "timestamp": s.now(), "memory": valid.Memory}, "metrics_unavailable"},
		{"old measurement", 200, stale, "metrics_unavailable"},
		{"oversize", 200, strings.Repeat("x", maxBody), "metrics_unavailable"},
		{"invalid JSON", 200, "invalid snapshot", "metrics_unavailable"},
		{"redirect", 302, nil, "metrics_unavailable"},
		{"valid", 200, valid, "online"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			data, _ := json.Marshal(tc.payload)
			calls := 0
			s.tail.client.Transport = testTransport(func(r *http.Request) (*http.Response, error) {
				calls++
				if calls > 1 {
					t.Fatal("followed collector redirect")
				}
				if tc.httpStatus == 0 {
					return nil, errors.New("connection refused")
				}
				return &http.Response{StatusCode: tc.httpStatus, Header: http.Header{"Location": []string{"http://127.0.0.1/other"}}, Body: io.NopCloser(strings.NewReader(string(data)))}, nil
			})
			_, status := s.fetchTail(context.Background(), node)
			if status != tc.want {
				t.Errorf("got %s, want %s", status, tc.want)
			}
		})
	}
}

func TestTailLocalManagementThroughHTTPProxy(t *testing.T) {
	for _, header := range []string{"Forwarded", "X-Forwarded-Host", "X-Forwarded-For", "X-Real-IP", "Tailscale-User-Login", "Tailscale-User-Name"} {
		t.Run(header, func(t *testing.T) {
			r := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7331/api/tailscale/devices", nil)
			r.RemoteAddr = "127.0.0.1:12345"
			if !localManagement(r) {
				t.Fatal("direct native client on loopback cannot manage selections")
			}
			r.Header.Set(header, "")
			if localManagement(r) {
				t.Fatal("proxied request received local management access")
			}
		})
	}
}

func TestViewerListenerPreservesReportsAndDisablesSelection(t *testing.T) {
	s, cfg := fixture(t)
	handler := s.ViewerHandler()
	send := func(method, path, token string, body []byte) *httptest.ResponseRecorder {
		t.Helper()
		r := httptest.NewRequest(method, "http://localhost"+path, bytes.NewReader(body))
		r.RemoteAddr = "127.0.0.1:4567"
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		return w
	}
	inv := send("GET", "/api/tailscale/devices", cfg.ViewerToken, nil)
	var result inventory
	if inv.Code != 200 || json.Unmarshal(inv.Body.Bytes(), &result) != nil || result.CanManage {
		t.Fatal("viewer listener should return a read-only inventory")
	}
	if w := send("PUT", "/api/tailscale/selection", cfg.ViewerToken, []byte(`{"ids":[]}`)); w.Code != 403 {
		t.Fatalf("viewer listener selection returned %d", w.Code)
	}
	p, _ := json.Marshal(snapshot())
	if w := send("POST", "/api/report", cfg.ViewerToken, p); w.Code != 401 {
		t.Fatalf("viewer token should not report, got %d", w.Code)
	}
	if w := send("POST", "/api/report", cfg.Peers[0].Token, p); w.Code != 200 {
		t.Fatalf("paired agent report returned %d", w.Code)
	}
	if d := getDevices(t, s, cfg.ViewerToken).Devices[0]; d.Snapshot == nil || d.Snapshot.ID != cfg.Peers[0].ID {
		t.Fatal("primary listener did not read the agent report from the viewer listener")
	}
}

func TestTailSelectionAccessAndConflicts(t *testing.T) {
	s, c := fixture(t)
	s.tail.discover = func(context.Context) ([]tailscale.Device, error) { return tailPeers(), nil }
	s.pollTail(context.Background())
	for _, token := range []string{"", c.Peers[0].Token} {
		if w := request(s, "GET", "/api/tailscale/devices", token, nil); w.Code != 401 {
			t.Fatal("inventory readable without viewer credentials")
		}
	}
	for _, tc := range []struct {
		host, remote, origin, forwarded, token string
		want                                   int
	}{
		{"localhost", "127.0.0.1:1234", "http://localhost", "", "", 401},
		{"localhost", "127.0.0.1:1234", "http://localhost", "", c.Peers[0].Token, 401},
		{"localhost", "198.51.100.2:1234", "", "", c.ViewerToken, 403},
		{"proxy.example", "127.0.0.1:1234", "", "", c.ViewerToken, 403},
		{"localhost", "127.0.0.1:1234", "http://other", "", c.ViewerToken, 403},
		{"localhost", "127.0.0.1:1234", "", "198.51.100.1", c.ViewerToken, 403},
		{"100.64.1.1:7331", "100.64.1.2:1234", "", "", c.ViewerToken, 403},
		{"100.64.1.1:7331", "100.64.1.1:1234", "http://100.64.1.1:7331", "", c.ViewerToken, 200},
	} {
		r := httptest.NewRequest(http.MethodPut, "http://"+tc.host+"/api/tailscale/selection", strings.NewReader(`{"ids":[]}`))
		r.RemoteAddr = tc.remote
		r = r.WithContext(context.WithValue(r.Context(), http.LocalAddrContextKey, &net.TCPAddr{IP: net.ParseIP("100.64.1.1"), Port: 7331}))
		r.Header.Set("Authorization", "Bearer "+tc.token)
		r.Header.Set("Content-Type", "application/json")
		if tc.origin != "" {
			r.Header.Set("Origin", tc.origin)
		}
		if tc.forwarded != "" {
			r.Header.Set("X-Forwarded-For", tc.forwarded)
		}
		w := httptest.NewRecorder()
		s.Handler().ServeHTTP(w, r)
		if w.Code != tc.want {
			t.Errorf("host %s remote %s: got %d want %d", tc.host, tc.remote, w.Code, tc.want)
		}
	}
	for _, body := range []string{`{}`, `{"ids":null}`, `{"ids":["100.64.1.2"]}`, `{"ids":["peer","peer"]}`} {
		if w := setTail(s, body); w.Code != 400 {
			t.Errorf("accepted invalid selection %s", body)
		}
	}
	if w := setTail(s, `{"ids":["peer"],"previous_ids":[]}`); w.Code != 200 {
		t.Fatal(w.Body.String())
	}
	if w := setTail(s, `{"ids":["self"],"previous_ids":[]}`); w.Code != 409 {
		t.Fatal("overwrote other viewer's concurrent selection")
	}
	s.tail.path = t.TempDir()
	if w := setTail(s, `{"ids":[]}`); w.Code != 500 || s.tail.selected["peer"] == nil {
		t.Fatal("failed write replaced selection")
	}
	s.demo = true
	if w := setTail(s, `{"ids":[]}`); w.Code != 403 {
		t.Fatal("demo selection changed")
	}
}

func TestDeselectCancelsInflightPull(t *testing.T) {
	s, _ := fixture(t)
	s.tail.discover = func(context.Context) ([]tailscale.Device, error) { return tailPeers(), nil }
	s.pollTail(context.Background())
	if w := setTail(s, `{"ids":["peer"]}`); w.Code != 200 {
		t.Fatal(w.Body.String())
	}
	started := make(chan struct{})
	s.tail.client.Transport = testTransport(func(r *http.Request) (*http.Response, error) {
		close(started)
		<-r.Context().Done()
		return nil, r.Context().Err()
	})
	done := make(chan struct{})
	go func() { s.pollTail(context.Background()); close(done) }()
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("pull did not start")
	}
	if w := setTail(s, `{"ids":[]}`); w.Code != 200 {
		t.Fatal(w.Body.String())
	}
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("pull not canceled on deselection")
	}
	if len(s.tail.selected) != 0 {
		t.Fatal("in-flight pull restored deselected node")
	}
}

func TestStateWriteIncidentRequiresSuccessfulWrite(t *testing.T) {
	s, c := fixture(t)
	original := log.Writer()
	var logs bytes.Buffer
	log.SetOutput(&logs)
	t.Cleanup(func() { log.SetOutput(original) })
	s.tail.discover = func(context.Context) ([]tailscale.Device, error) { return tailPeers(), nil }
	ctx := context.Background()
	s.pollTail(ctx)
	s.cfg.StatePath, s.tail.path = t.TempDir(), t.TempDir()
	report := func(wantStatus int) {
		t.Helper()
		if w := request(s, "POST", "/api/report", c.Peers[0].Token, snapshot()); w.Code != wantStatus {
			t.Fatalf("report status = %d; want %d", w.Code, wantStatus)
		}
	}
	selectPeer := func(wantStatus int) {
		t.Helper()
		if w := setTail(s, `{"ids":["peer"]}`); w.Code != wantStatus {
			t.Fatalf("selection status = %d; want %d", w.Code, wantStatus)
		}
	}
	// Exercise independent push and tail state failures against unwritable targets.
	report(500)
	selectPeer(500)
	if got := logs.String(); strings.Count(got, "persist report:") != 1 || strings.Count(got, "persist Tailscale state:") != 1 {
		t.Fatalf("first failures: %s", got)
	}
	logs.Reset()
	report(500)
	selectPeer(500)
	s.pollTail(ctx) // No selection or changed metadata to write.
	s.cfg.StatePath = ""
	report(200) // In-memory reporting also doesn't write.
	if got := logs.String(); got != "" {
		t.Fatalf("repeat or false recovery: %s", got)
	}

	s.cfg.StatePath = c.StatePath
	report(200)
	if got := logs.String(); !strings.Contains(got, "persist report recovered") || strings.Contains(got, "Tailscale") {
		t.Fatalf("independent push recovery: %s", got)
	}
	logs.Reset()
	s.tail.path = c.StatePath + ".tailscale.json"
	s.tail.dirty = true
	s.pollTail(ctx) // A real sidecar write can recover the selection handler's failure.
	selectPeer(200)
	if got := logs.String(); strings.Count(got, "persist Tailscale state recovered") != 1 || strings.Count(got, "\n") != 1 {
		t.Fatalf("sidecar recovery: %s", got)
	}
}
