package hub

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"labhub/internal/model"
	"labhub/internal/tailscale"
)

func nameRequest(handler http.Handler, method, path, token, remote string, body any) *httptest.ResponseRecorder {
	data, _ := json.Marshal(body)
	r := httptest.NewRequest(method, "http://localhost"+path, bytes.NewReader(data))
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set("Authorization", "Bearer "+token)
	r.RemoteAddr = remote
	w := httptest.NewRecorder()
	handler.ServeHTTP(w, r)
	return w
}

func rename(s *Server, id, previous, name string) *httptest.ResponseRecorder {
	return nameRequest(s.Handler(), "PUT", "/api/devices/"+url.PathEscape(id)+"/name", s.cfg.ViewerToken, "127.0.0.1:1234", map[string]string{"name": name, "previous_name": previous})
}

func TestDeviceNamesSurviveReportsDiscoveryAndRestart(t *testing.T) {
	s, cfg := fixture(t)
	p := cfg.Peers[0]
	const pushName = "训练室 Mac 🖥️"
	if w := rename(s, p.ID, "", " "+pushName+" "); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	if _, err := os.Stat(cfg.StatePath); !os.IsNotExist(err) {
		t.Fatal("naming a pending agent should not write a snapshot", err)
	}
	if w := request(s, "POST", "/api/report", p.Token, snapshot()); w.Code != 200 {
		t.Fatal(w.Code)
	}

	const peerID = "ts:peer"
	s.tail.visible = map[string]tailscale.Device{"peer": {ID: "peer", Name: "original", Online: false}}
	if w := setTail(s, `{"ids":["peer"]}`); w.Code != 200 {
		t.Fatal(w.Code)
	}
	if w := rename(s, peerID, "", "笔记本"); w.Code != 200 {
		t.Fatal(w.Code)
	}
	if w := setTail(s, `{"ids":[]}`); w.Code != 200 {
		t.Fatal(w.Code)
	}
	if w := rename(s, peerID, "笔记本", "unmonitored"); w.Code != 404 {
		t.Fatal("unselected device can be renamed", w.Code)
	}
	// Rediscovery may change the source hostname independently of the alias.
	s.tail.visible["peer"] = tailscale.Device{ID: "peer", Name: "latest-host", Online: false}
	if w := setTail(s, `{"ids":["peer"]}`); w.Code != 200 {
		t.Fatal(w.Code)
	}
	s, err := New(cfg, "", false)
	if err != nil {
		t.Fatal(err)
	}
	s.now = func() time.Time { return time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC) }
	devices := getDevices(t, s, cfg.ViewerToken).Devices
	seen := 0
	for _, d := range devices {
		switch d.ID {
		case p.ID:
			if d.Name != pushName || d.CustomName != pushName || d.SourceName != p.Name || d.Status != "offline" || d.Snapshot.Name != p.Name || len(d.History) != 1 {
				t.Fatalf("incorrect restored paired device: %+v", d)
			}
			seen++
		case peerID:
			if d.Name != "笔记本" || d.SourceName != "latest-host" || d.Snapshot != nil {
				t.Fatalf("incorrect reselected device: %+v", d)
			}
			seen++
		}
	}
	if seen != 2 {
		t.Fatal("expected both devices")
	}
	peer := s.inventory(true).Devices[0]
	if peer.Name != "笔记本" || peer.SourceName != "latest-host" || peer.CustomName != "笔记本" || peer.Visible {
		t.Fatalf("wrong name in discovery: %+v", peer)
	}
	w := rename(s, peerID, "笔记本", "")
	var result struct {
		ID string
		model.DeviceName
	}
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &result) != nil || result.ID != peerID ||
		result.Name != "latest-host" || result.CustomName != "" || result.SourceName != "latest-host" {
		t.Fatal(w.Code, w.Body.String())
	}
}

func TestDeviceNameChangesSerializeAndRollBack(t *testing.T) {
	s, cfg := fixture(t)
	p := cfg.Peers[0]
	var wg sync.WaitGroup
	responses := make(chan int, 2)
	for _, n := range []string{"一", "二"} {
		wg.Add(1)
		go func() {
			defer wg.Done()
			responses <- rename(s, p.ID, "", n).Code
		}()
	}
	wg.Wait()
	close(responses)
	counts := map[int]int{}
	for code := range responses {
		counts[code]++
	}
	if counts[200] != 1 || counts[409] != 1 {
		t.Fatal("unexpected concurrent write results", counts)
	}
	saved := s.names[p.ID]
	if w := rename(s, p.ID, "", saved); w.Code != 200 {
		t.Fatal("retry of committed rename failed", w.Code)
	}
	// A directory at the sidecar location forces the atomic rename to fail.
	path := cfg.StatePath + ".names.json"
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	if w := rename(s, p.ID, saved, "change"); w.Code != 500 || s.names[p.ID] != saved {
		t.Fatal("failed save changed visible name", w.Code, s.names)
	}
}

func TestDeviceNameValidationAndPermissions(t *testing.T) {
	s, cfg := fixture(t)
	demo, _ := New(cfg, "", true)
	const local = "127.0.0.1:1234"
	for _, tc := range []struct {
		handler       http.Handler
		token, remote string
		write         int
		canRename     bool
	}{
		{s.Handler(), cfg.ViewerToken, local, 200, true},
		{s.Handler(), cfg.ViewerToken, "100.64.0.2:1234", 403, false},
		{s.ViewerHandler(), cfg.ViewerToken, local, 403, false},
		{demo.Handler(), "", local, 403, false},
		{s.Handler(), cfg.Peers[0].Token, local, 401, false},
	} {
		w := nameRequest(tc.handler, "PUT", "/api/devices/alpha/name", tc.token, tc.remote, map[string]string{"name": "example", "previous_name": ""})
		if w.Code != tc.write {
			t.Fatal(w.Code, w.Body.String())
		}
		w = nameRequest(tc.handler, "GET", "/api/devices?history=0", tc.token, tc.remote, nil)
		if tc.write == 401 {
			if w.Code != 401 {
				t.Fatal(w.Code)
			}
			continue
		}
		var fleet model.DevicesResponse
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &fleet) != nil || fleet.CanRename != tc.canRename {
			t.Fatal("incorrect access in fleet payload", w.Body.String())
		}
	}
	for _, body := range []any{
		map[string]string{"name": "missing baseline"}, map[string]any{"name": nil, "previous_name": "example"},
		map[string]string{"name": "line\nbreak", "previous_name": "example"}, map[string]string{"name": strings.Repeat("界", 65), "previous_name": "example"},
	} {
		w := nameRequest(s.Handler(), "PUT", "/api/devices/alpha/name", cfg.ViewerToken, local, body)
		if w.Code != 400 {
			t.Fatal("accepted invalid name", w.Code, w.Body.String())
		}
	}
	if w := rename(s, "missing", "", "set"); w.Code != 404 {
		t.Fatal(w.Code)
	}
	if w := rename(s, "alpha", "example", strings.Repeat("界", 64)); w.Code != 200 {
		t.Fatal(w.Code)
	}
}
