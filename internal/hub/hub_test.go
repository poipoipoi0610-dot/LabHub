package hub

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"labhub/internal/config"
	"labhub/internal/model"
)

func fixture(t *testing.T) (*Server, config.Hub) {
	t.Helper()
	c := config.Hub{
		ViewerToken:       strings.Repeat("v", 64),
		StatePath:         filepath.Join(t.TempDir(), "state.json"),
		StaleAfterSeconds: 60,
		Peers: []config.Peer{
			{ID: "alpha", Name: "Alice's Mac", Token: strings.Repeat("a", 64)},
			{ID: "beta", Name: "Bob's Windows", Token: strings.Repeat("b", 64)},
		},
	}
	s, err := New(c, "", false)
	if err != nil {
		t.Fatal(err)
	}
	s.now = func() time.Time { return time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC) }
	return s, c
}

func snapshot() model.Snapshot {
	return model.Snapshot{
		ID: "alpha", Name: "untrusted rename", OS: "darwin", Arch: "arm64",
		Timestamp:  time.Date(2099, 1, 1, 0, 0, 0, 0, time.UTC),
		CPUPercent: 12,
		Memory:     model.Memory{Total: 100, Used: 40, Available: 60, Percent: 40},
		Disks:      []model.Disk{{Path: "/", Total: 1000, Used: 300, Free: 700, Percent: 30}},
		GPUs:       []model.GPU{}, IPs: []string{"100.64.0.1"},
	}
}

func request(s *Server, method, path, token string, body any, cookies ...*http.Cookie) *httptest.ResponseRecorder {
	var data []byte
	if raw, ok := body.(string); ok {
		data = []byte(raw)
	} else if body != nil {
		data, _ = json.Marshal(body)
	}
	r := httptest.NewRequest(method, path, bytes.NewReader(data))
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	if method == "POST" {
		r.Header.Set("Content-Type", "application/json")
	}
	for _, c := range cookies {
		r.AddCookie(c)
	}
	w := httptest.NewRecorder()
	s.Handler().ServeHTTP(w, r)
	return w
}

func getDevices(t *testing.T, s *Server, token string) model.DevicesResponse {
	t.Helper()
	w := request(s, "GET", "/api/devices", token, nil)
	if w.Code != 200 {
		t.Fatalf("GET devices: %d %s", w.Code, w.Body.String())
	}
	var response model.DevicesResponse
	if err := json.Unmarshal(w.Body.Bytes(), &response); err != nil {
		t.Fatal(err)
	}
	return response
}

func TestDiskAvailableCapacityAndAlert(t *testing.T) {
	s, c := fixture(t)
	p := snapshot()
	disk := model.Disk{Path: "/System/Volumes/Data", Total: 494_332_366_848, Free: 9_500_000_000}
	disk.Used = disk.Total - disk.Free
	disk.Percent = 100 * float64(disk.Used) / float64(disk.Total)
	for _, name := range []string{"Macintosh HD", ""} {
		disk.VolumeName = name
		p.Disks = []model.Disk{disk}
		if w := request(s, "POST", "/api/report", c.Peers[0].Token, p); w.Code != 200 {
			t.Fatalf("report: %d %s", w.Code, w.Body.String())
		}
		device := getDevices(t, s, c.ViewerToken).Devices[0]
		if got := device.Snapshot.Disks[0]; got != disk {
			t.Fatalf("disk after reporting = %+v, want %+v", got, disk)
		}
		label := name
		if label == "" {
			label = disk.Path
		}
		if len(device.Alerts) != 1 || device.Alerts[0].Resource != disk.Path || device.Alerts[0].Message != label+" 剩余 9.50 GB（已用 98%）" {
			t.Fatalf("unexpected alerts: %+v", device.Alerts)
		}
	}
}

func TestVRAMAlertIdentifiesGPU(t *testing.T) {
	gpu := model.GPU{Name: "RTX", MemoryUsedKnown: true, MemoryUsed: 96, MemoryTotal: 100}
	device := model.Device{Status: "online", Snapshot: &model.Snapshot{GPUs: []model.GPU{gpu, gpu}}}
	both := alerts(device)
	device.Snapshot.GPUs[0].MemoryUsed = 0
	remaining := alerts(device)
	if len(both) != 2 || len(remaining) != 1 || both[0].Resource != "0" || both[1].Resource != "1" || remaining[0].Resource != "1" {
		t.Fatalf("GPU alert resources changed with usage: %v -> %v", both, remaining)
	}
}

func TestAuthenticationRolesAndIdentity(t *testing.T) {
	s, c := fixture(t)
	for _, token := range []string{"", "incorrect", c.Peers[0].Token} {
		if w := request(s, "GET", "/api/devices", token, nil); w.Code != 401 {
			t.Fatalf("read with token %q: status %d", token, w.Code)
		}
	}
	for _, token := range []string{"", "incorrect", c.ViewerToken} {
		if w := request(s, "POST", "/api/report", token, snapshot()); w.Code != 401 {
			t.Fatalf("report with invalid role: status %d", w.Code)
		}
	}
	if w := request(s, "POST", "/api/report", c.Peers[1].Token, snapshot()); w.Code != 403 {
		t.Fatalf("peer spoofing status %d", w.Code)
	}
	if w := request(s, "POST", "/api/report", c.Peers[0].Token, snapshot()); w.Code != 200 {
		t.Fatalf("valid report: %d %s", w.Code, w.Body.String())
	}
	w := request(s, "GET", "/api/devices", c.ViewerToken, nil)
	for _, secret := range []string{c.ViewerToken, c.Peers[0].Token, c.Peers[1].Token} {
		if strings.Contains(w.Body.String(), secret) {
			t.Fatal("response leaked a credential")
		}
	}
	got := getDevices(t, s, c.ViewerToken)
	if len(got.Devices) != 2 {
		t.Fatalf("devices=%d", len(got.Devices))
	}
	if got.Devices[0].Name != c.Peers[0].Name || got.Devices[0].Snapshot.Name != c.Peers[0].Name {
		t.Fatal("agent could override registered name")
	}
	if got.Devices[1].Status != "pending" || got.Devices[1].Snapshot != nil {
		t.Fatal("unseen device must be pending without fabricated metrics")
	}
}

func TestCurrentDevicesWithoutHistory(t *testing.T) {
	const path = "/api/devices?history=0"
	for _, mode := range []string{"live", "demo"} {
		t.Run(mode, func(t *testing.T) {
			s, c := fixture(t)
			s.demo = mode == "demo"
			token := ""
			if !s.demo {
				for _, denied := range []string{"", c.Peers[0].Token} {
					if w := request(s, "GET", path, denied, nil); w.Code != 401 {
						t.Fatalf("unauthorized read: status %d", w.Code)
					}
				}
				if w := request(s, "POST", "/api/report", c.Peers[0].Token, snapshot()); w.Code != 200 {
					t.Fatalf("report: status %d", w.Code)
				}
				token = c.ViewerToken
			}

			w := request(s, "GET", path, token, nil)
			if w.Code != 200 {
				t.Fatalf("current devices: status %d", w.Code)
			}
			var current model.DevicesResponse
			if err := json.Unmarshal(w.Body.Bytes(), &current); err != nil {
				t.Fatal(err)
			}
			full := getDevices(t, s, token)
			if len(full.Devices) == 0 || len(full.Devices[0].History) == 0 {
				t.Fatal("the default response must retain history for the dashboard")
			}
			for i := range full.Devices {
				full.Devices[i].History = []model.HistoryPoint{}
			}
			if !reflect.DeepEqual(full, current) {
				t.Fatal("current devices must contain identical snapshots and status, with empty histories")
			}
		})
	}
}

func TestViewerSession(t *testing.T) {
	s, c := fixture(t)
	if w := request(s, "POST", "/api/login", "", map[string]string{"token": c.Peers[0].Token}); w.Code != 401 {
		t.Fatalf("agent logged in as viewer: %d", w.Code)
	}
	w := request(s, "POST", "/api/login", "", map[string]string{"token": c.ViewerToken})
	if w.Code != 200 {
		t.Fatalf("login=%d", w.Code)
	}
	cookies := w.Result().Cookies()
	if len(cookies) != 1 {
		t.Fatalf("cookies=%d", len(cookies))
	}
	cookie := cookies[0]
	if !cookie.HttpOnly || cookie.SameSite != http.SameSiteStrictMode || cookie.Path != "/" {
		t.Fatal("session missing cookie protections")
	}
	if strings.Contains(cookie.Value, c.ViewerToken) {
		t.Fatal("cookie exposes original viewer token")
	}
	if w := request(s, "GET", "/api/devices", "", nil, cookie); w.Code != 200 {
		t.Fatalf("valid cookie rejected: %d", w.Code)
	}
	bad := *cookie
	bad.Value += "corrupted"
	if w := request(s, "GET", "/api/devices", "", nil, &bad); w.Code != 401 {
		t.Fatalf("tampered cookie accepted: %d", w.Code)
	}
	now := s.now()
	s.now = func() time.Time { return now.Add(12 * time.Hour) }
	if w := request(s, "GET", "/api/devices", "", nil, cookie); w.Code != 401 {
		t.Fatalf("expired cookie accepted: %d", w.Code)
	}
	w = request(s, "DELETE", "/api/session", "", nil)
	if w.Code != 200 || len(w.Result().Cookies()) != 1 || w.Result().Cookies()[0].MaxAge != -1 {
		t.Fatal("logout did not clear cookie")
	}
}

func TestHubClockOfflineAndPersistence(t *testing.T) {
	s, c := fixture(t)
	now := s.now()
	if w := request(s, "POST", "/api/report", c.Peers[0].Token, snapshot()); w.Code != 200 {
		t.Fatalf("report=%d", w.Code)
	}
	restarted, err := New(c, "", false)
	if err != nil {
		t.Fatal(err)
	}
	restarted.now = func() time.Time { return now.Add(61 * time.Second) }
	d := getDevices(t, restarted, c.ViewerToken).Devices[0]
	if d.Status != "offline" {
		t.Fatalf("future agent timestamp kept device online: %s", d.Status)
	}
	if d.LastSeen == nil || !d.LastSeen.Equal(now) {
		t.Fatalf("last seen=%v, want receipt time %v", d.LastSeen, now)
	}
	if d.Snapshot == nil || d.Snapshot.Memory.Used != 40 {
		t.Fatal("restart lost last snapshot")
	}
	if len(d.Alerts) != 1 || d.Alerts[0].Code != "offline" {
		t.Fatalf("offline alerts=%+v", d.Alerts)
	}
	if len(d.History) != 1 || !d.History[0].Timestamp.Equal(now) {
		t.Fatal("history must use server clock")
	}
}

func TestHistoryCoalescesAndBounds(t *testing.T) {
	s, c := fixture(t)
	// This test exercises in-memory retention, avoiding unnecessary fsync per sample.
	s.cfg.StatePath = ""
	now := s.now()
	for minute := 0; minute < 125; minute++ {
		for second := 0; second < 2; second++ {
			when := now.Add(time.Duration(minute)*time.Minute + time.Duration(second)*15*time.Second)
			s.now = func() time.Time { return when }
			p := snapshot()
			p.CPUPercent = float64(second)
			if w := request(s, "POST", "/api/report", c.Peers[0].Token, p); w.Code != 200 {
				t.Fatalf("report=%d", w.Code)
			}
		}
	}
	d := getDevices(t, s, c.ViewerToken).Devices[0]
	if len(d.History) != 120 {
		t.Fatalf("history=%d, want 120", len(d.History))
	}
	if d.History[0].Timestamp.Before(now.Add(5 * time.Minute)) {
		t.Fatal("oldest samples were not evicted")
	}
	for _, p := range d.History {
		if p.CPUPercent != 1 {
			t.Fatal("same-minute samples were not replaced with latest data")
		}
	}
}

func TestRejectsMalformedAndOversizedReports(t *testing.T) {
	s, c := fixture(t)
	validJSON, _ := json.Marshal(snapshot())
	invalid := snapshot()
	invalid.Memory.Used = invalid.Memory.Total + 1
	invalidGPU := snapshot()
	invalidGPU.GPUs = []model.GPU{{Name: "Broken GPU", MemoryUsedKnown: true, MemoryUsed: 20, MemoryTotal: 10}}
	missingTime := snapshot()
	missingTime.Timestamp = time.Time{}
	missingOS := snapshot()
	missingOS.OS = ""
	for name, body := range map[string]any{
		"malformed":         `{`,
		"trailing":          string(validJSON) + ` {}`,
		"oversized":         `{"id":"alpha","warnings":["` + strings.Repeat("x", maxBody) + `"]}`,
		"impossible memory": invalid,
		"impossible VRAM":   invalidGPU,
		"missing metrics":   `{"id":"alpha"}`,
		"missing timestamp": missingTime,
		"missing OS":        missingOS,
	} {
		t.Run(name, func(t *testing.T) {
			if w := request(s, "POST", "/api/report", c.Peers[0].Token, body); w.Code != 400 {
				t.Fatalf("rejected body status=%d", w.Code)
			}
		})
	}
	r := httptest.NewRequest("POST", "/api/report", bytes.NewReader(validJSON))
	r.Header.Set("Authorization", "Bearer "+c.Peers[0].Token)
	w := httptest.NewRecorder()
	s.Handler().ServeHTTP(w, r)
	if w.Code != 415 {
		t.Fatalf("form-like report accepted: %d", w.Code)
	}
}

func TestDemoIsPublicButReadOnly(t *testing.T) {
	s, _ := fixture(t)
	s.demo = true
	response := getDevices(t, s, "")
	if !response.Demo || len(response.Devices) == 0 {
		t.Fatal("demo must be visibly labeled and populated")
	}
	if w := request(s, "POST", "/api/report", "", snapshot()); w.Code != 403 {
		t.Fatalf("demo accepts reports: %d", w.Code)
	}
}

func TestConfigReloadRevokesCredentialsWithoutRestart(t *testing.T) {
	s, c := fixture(t)
	path := filepath.Join(t.TempDir(), "hub.json")
	if err := config.WriteNew(path, c); err != nil {
		t.Fatal(err)
	}
	s.configPath = path
	login := request(s, "POST", "/api/login", "", map[string]string{"token": c.ViewerToken})
	if login.Code != 200 {
		t.Fatalf("login=%d", login.Code)
	}
	cookie := login.Result().Cookies()[0]
	previousViewer, previousAgent := c.ViewerToken, c.Peers[0].Token
	c.ViewerToken = strings.Repeat("r", 64)
	c.Peers[0].Token = strings.Repeat("s", 64)
	c.Peers = append(c.Peers, config.Peer{ID: "gamma", Name: "Newly paired", Token: strings.Repeat("g", 64)})
	if err := config.WriteAtomic(path, c); err != nil {
		t.Fatal(err)
	}
	for _, token := range []string{previousViewer, previousAgent} {
		if w := request(s, "GET", "/api/devices", token, nil); w.Code != 401 {
			t.Fatalf("revoked/read-ineligible token accepted: %d", w.Code)
		}
	}
	if w := request(s, "GET", "/api/devices", "", nil, cookie); w.Code != 401 {
		t.Fatalf("old session accepted after rotation: %d", w.Code)
	}
	if w := request(s, "POST", "/api/report", previousAgent, snapshot()); w.Code != 401 {
		t.Fatalf("revoked agent accepted: %d", w.Code)
	}
	if w := request(s, "POST", "/api/report", c.Peers[0].Token, snapshot()); w.Code != 200 {
		t.Fatalf("new agent credential rejected: %d", w.Code)
	}
	if devices := getDevices(t, s, c.ViewerToken).Devices; len(devices) != 3 {
		t.Fatalf("new peer not visible: %d devices", len(devices))
	}
}

func TestFailedPersistenceDoesNotAcknowledgeUnstoredMetrics(t *testing.T) {
	s, c := fixture(t)
	if w := request(s, "POST", "/api/report", c.Peers[0].Token, snapshot()); w.Code != 200 {
		t.Fatalf("first report=%d", w.Code)
	}
	before := getDevices(t, s, c.ViewerToken).Devices[0]
	// An existing directory cannot be replaced by the JSON state file.
	s.cfg.StatePath = t.TempDir()
	now := s.now()
	s.now = func() time.Time { return now.Add(30 * time.Second) }
	p := snapshot()
	p.CPUPercent = 99
	if w := request(s, "POST", "/api/report", c.Peers[0].Token, p); w.Code != 500 {
		t.Fatalf("failed disk write acknowledged: %d", w.Code)
	}
	after := getDevices(t, s, c.ViewerToken).Devices[0]
	if !after.LastSeen.Equal(*before.LastSeen) || after.Snapshot.CPUPercent != before.Snapshot.CPUPercent {
		t.Fatal("failed report replaced previously persisted metrics")
	}
}
