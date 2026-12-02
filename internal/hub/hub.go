package hub

import (
	"crypto/hmac"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"labhub/internal/config"
	"labhub/internal/diaglog"
	"labhub/internal/model"
	"labhub/web"
)

const Version = "0.3.3"
const maxBody = 1024 * 1024

type stored struct {
	Snapshot model.Snapshot       `json:"snapshot"`
	LastSeen time.Time            `json:"last_seen"`
	History  []model.HistoryPoint `json:"history"`
}

type Server struct {
	mu         sync.Mutex
	cfg        config.Hub
	configPath string
	demo       bool
	names      map[string]string
	state      map[string]stored
	now        func() time.Time
	tail       tailMonitor
	ticketMu   sync.Mutex
	tickets    map[string]time.Time

	reportPersistLog diaglog.Incident
}

func New(c config.Hub, configPath string, demo bool) (*Server, error) {
	s := &Server{cfg: c, configPath: configPath, demo: demo, state: map[string]stored{}, names: map[string]string{}, now: time.Now, tickets: make(map[string]time.Time)}
	if !demo && c.StatePath != "" {
		b, err := os.ReadFile(c.StatePath)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return nil, err
		}
		if err == nil {
			if err = json.Unmarshal(b, &s.state); err != nil {
				return nil, fmt.Errorf("read state: %w", err)
			}
		}
		if s.state == nil {
			s.state = map[string]stored{}
		}
		err = config.Read(c.StatePath+".names.json", &s.names)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return nil, fmt.Errorf("read device names: %w", err)
		}
		if s.names == nil {
			return nil, errors.New("invalid device names file")
		}
	}
	if err := s.initTailscale(); err != nil {
		return nil, err
	}
	return s, nil
}

func (s *Server) configuration() (config.Hub, error) {
	if s.configPath != "" {
		return config.ReadHub(s.configPath)
	}
	return s.cfg, nil
}

func equal(a, b string) bool {
	return len(a) > 0 && len(b) > 0 && subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1
}
func bearer(r *http.Request) string {
	v := r.Header.Get("Authorization")
	if strings.HasPrefix(v, "Bearer ") {
		return strings.TrimPrefix(v, "Bearer ")
	}
	return ""
}

func signature(value, secret string) string {
	h := hmac.New(sha256.New, []byte(secret))
	h.Write([]byte(value))
	return hex.EncodeToString(h.Sum(nil))
}
func (s *Server) viewer(r *http.Request, c config.Hub) bool {
	return s.demo || equal(bearer(r), c.ViewerToken) || s.validSession(r, c.ViewerToken)
}

func (s *Server) validSession(r *http.Request, viewerToken string) bool {
	cookie, err := r.Cookie("labhub_session")
	if err != nil {
		return false
	}
	parts := strings.Split(cookie.Value, ".")
	if len(parts) != 2 {
		return false
	}
	exp, err := strconv.ParseInt(parts[0], 10, 64)
	return err == nil && s.now().Unix() < exp && equal(parts[1], signature(parts[0], viewerToken))
}

func reply(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}
func failure(w http.ResponseWriter, status int, message string) {
	reply(w, status, map[string]string{"error": message})
}
func decode(w http.ResponseWriter, r *http.Request, value any) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxBody)
	d := json.NewDecoder(r.Body)
	if err := d.Decode(value); err != nil {
		return err
	}
	if err := d.Decode(&struct{}{}); err != io.EOF {
		return errors.New("unexpected data after JSON")
	}
	return nil
}

func (s *Server) Handler() http.Handler {
	return s.handler(true)
}

// ViewerHandler serves the same dashboard and paired agents through a proxy.
// A TCP forwarder may hide the peer's address, so this listener cannot change device names or selections.
func (s *Server) ViewerHandler() http.Handler {
	return s.handler(false)
}

func (s *Server) handler(allowManagement bool) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) {
		reply(w, 200, map[string]any{"status": "ok", "version": Version, "demo": s.demo})
	})
	mux.HandleFunc("POST /api/login", s.login)
	mux.HandleFunc("POST /api/console/tickets", s.issueConsoleTicket)
	mux.HandleFunc("POST /api/console/session", s.redeemConsoleTicket)
	mux.HandleFunc("DELETE /api/session", func(w http.ResponseWriter, r *http.Request) {
		http.SetCookie(w, &http.Cookie{Name: "labhub_session", Value: "", Path: "/", HttpOnly: true, SameSite: http.SameSiteStrictMode, MaxAge: -1, Secure: r.TLS != nil})
		reply(w, 200, map[string]bool{"ok": true})
	})
	mux.HandleFunc("GET /api/devices", func(w http.ResponseWriter, r *http.Request) {
		s.devices(w, r, allowManagement)
	})
	mux.HandleFunc("PUT /api/devices/{id}/name", func(w http.ResponseWriter, r *http.Request) {
		s.renameDevice(w, r, allowManagement)
	})
	tailDevices := func(w http.ResponseWriter, r *http.Request) { s.tailDevices(w, r, allowManagement) }
	mux.HandleFunc("GET /api/tailscale/devices", tailDevices)
	mux.HandleFunc("PUT /api/tailscale/selection", tailDevices)
	mux.HandleFunc("POST /api/report", s.report)
	mux.HandleFunc("/api/", func(w http.ResponseWriter, r *http.Request) { failure(w, 404, "not found") })
	assets, _ := fs.Sub(web.Assets, ".")
	static := http.FileServer(http.FS(assets))
	mux.Handle("/", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			failure(w, http.StatusMethodNotAllowed, "method not allowed")
			return
		}
		static.ServeHTTP(w, r)
	}))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("X-Frame-Options", "DENY")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("Content-Security-Policy", "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
		if strings.HasPrefix(r.URL.Path, "/api/") {
			w.Header().Set("Cache-Control", "no-store")
		}
		// JSON mutations and same-origin cookies keep web sessions out of cross-site forms.
		if r.Method == "POST" || r.Method == "PUT" {
			if !strings.HasPrefix(r.Header.Get("Content-Type"), "application/json") {
				failure(w, 415, "application/json required")
				return
			}
		}
		mux.ServeHTTP(w, r)
	})
}

func (s *Server) login(w http.ResponseWriter, r *http.Request) {
	c, err := s.configuration()
	if err != nil {
		failure(w, 503, "configuration unavailable")
		return
	}
	var body struct {
		Token string `json:"token"`
	}
	if decode(w, r, &body) != nil {
		failure(w, 400, "invalid JSON")
		return
	}
	if !equal(body.Token, c.ViewerToken) {
		failure(w, 401, "invalid viewer token")
		return
	}
	s.setViewerSession(w, r, c.ViewerToken)
	reply(w, 200, map[string]bool{"ok": true})
}

func (s *Server) setViewerSession(w http.ResponseWriter, r *http.Request, viewerToken string) {
	exp := strconv.FormatInt(s.now().Add(12*time.Hour).Unix(), 10)
	http.SetCookie(w, &http.Cookie{Name: "labhub_session", Value: exp + "." + signature(exp, viewerToken), Path: "/", HttpOnly: true, SameSite: http.SameSiteStrictMode, Secure: r.TLS != nil, MaxAge: 43200})
}

func validate(p model.Snapshot) error {
	if !config.ValidID(p.ID) || len(p.Name) > 128 || len(p.Hostname) > 256 || len(p.OS) > 32 || len(p.Arch) > 32 {
		return errors.New("invalid identity")
	}
	if p.Timestamp.IsZero() || p.Memory.Total == 0 || (p.OS != "darwin" && p.OS != "windows" && p.OS != "linux") {
		return errors.New("missing timestamp, platform or memory measurement")
	}
	if p.CPUPercent < 0 || p.CPUPercent > 100 || p.Memory.Percent < 0 || p.Memory.Percent > 100 || p.Memory.Used > p.Memory.Total || p.Memory.Available > p.Memory.Total {
		return errors.New("invalid metrics")
	}
	if len(p.Disks) > 256 || len(p.GPUs) > 64 || len(p.IPs) > 128 || len(p.Temperatures) > 256 || len(p.Warnings) > 64 {
		return errors.New("too many metrics")
	}
	for _, d := range p.Disks {
		if d.Percent < 0 || d.Percent > 100 || d.Used > d.Total || d.Free > d.Total || len(d.Path) > 4096 {
			return errors.New("invalid disk")
		}
	}
	for _, g := range p.GPUs {
		if g.MemoryUsedKnown && (g.MemoryTotal == 0 || g.MemoryUsed > g.MemoryTotal) {
			return errors.New("invalid GPU memory")
		}
		if g.UtilizationPercent != nil && (*g.UtilizationPercent < 0 || *g.UtilizationPercent > 100) {
			return errors.New("invalid GPU utilization")
		}
	}
	return nil
}

func (s *Server) report(w http.ResponseWriter, r *http.Request) {
	if s.demo {
		failure(w, 403, "demo is read-only")
		return
	}
	c, err := s.configuration()
	if err != nil {
		failure(w, 503, "configuration unavailable")
		return
	}
	var peer *config.Peer
	for i := range c.Peers {
		if equal(bearer(r), c.Peers[i].Token) {
			peer = &c.Peers[i]
			break
		}
	}
	if peer == nil {
		failure(w, 401, "invalid agent token")
		return
	}
	var p model.Snapshot
	if err = decode(w, r, &p); err != nil {
		failure(w, 400, "invalid or oversized JSON")
		return
	}
	if p.ID != peer.ID {
		failure(w, 403, "token does not belong to this device")
		return
	}
	if err = validate(p); err != nil {
		failure(w, 400, err.Error())
		return
	}
	// Registered names are authoritative; last-seen always uses the hub clock.
	p.Name = peer.Name
	if p.Name == "" {
		p.Name = p.ID
	}
	now := s.now().UTC()
	s.mu.Lock()
	defer s.mu.Unlock()
	previous := s.state[p.ID]
	s.state[p.ID] = recordSample(previous, p, now)
	if c.StatePath != "" {
		err = config.WriteAtomic(c.StatePath, s.state)
		s.reportPersistLog.Observe("persist report", err)
		if err != nil {
			s.state[p.ID] = previous
			failure(w, 500, "unable to persist report")
			return
		}
	}
	reply(w, 200, map[string]bool{"ok": true})
}

func recordSample(previous stored, p model.Snapshot, now time.Time) stored {
	history := append([]model.HistoryPoint(nil), previous.History...)
	maxDisk := 0.0
	for _, d := range p.Disks {
		if d.Percent > maxDisk {
			maxDisk = d.Percent
		}
	}
	point := model.HistoryPoint{Timestamp: now, CPUPercent: p.CPUPercent, MemoryPercent: p.Memory.Percent, DiskPercent: maxDisk}
	if len(history) > 0 && history[len(history)-1].Timestamp.Truncate(time.Minute).Equal(now.Truncate(time.Minute)) {
		history[len(history)-1] = point
	} else {
		history = append(history, point)
	}
	if len(history) > 120 {
		history = history[len(history)-120:]
	}
	return stored{Snapshot: p, LastSeen: now, History: history}
}

func (s *Server) devices(w http.ResponseWriter, r *http.Request, allowManagement bool) {
	c, err := s.configuration()
	if err != nil {
		failure(w, 503, "configuration unavailable")
		return
	}
	if !s.viewer(r, c) {
		failure(w, 401, "viewer authentication required")
		return
	}
	now := s.now().UTC()
	response := model.DevicesResponse{CanRename: s.canManage(r, allowManagement), Devices: []model.Device{}, ServerTime: now, Demo: s.demo, Version: Version, PollIntervalSeconds: 5, StaleAfterSeconds: c.StaleAfterSeconds}
	includeHistory := r.URL.Query().Get("history") != "0"
	if s.demo {
		response.Devices = demoDevices(now, includeHistory)
		reply(w, 200, response)
		return
	}
	s.mu.Lock()
	for _, p := range c.Peers {
		d := model.Device{ID: p.ID, DeviceName: s.deviceName(p.ID, p.Name), Status: "pending", History: []model.HistoryPoint{}, Alerts: []model.Alert{}}
		if v, ok := s.state[p.ID]; ok && !v.LastSeen.IsZero() {
			d.Snapshot = &v.Snapshot
			d.LastSeen = &v.LastSeen
			if includeHistory {
				d.History = v.History
			}
			d.Status = "online"
			if now.Sub(v.LastSeen) > time.Duration(c.StaleAfterSeconds)*time.Second {
				d.Status = "offline"
			}
			d.Alerts = alerts(d)
		}
		response.Devices = append(response.Devices, d)
	}
	response.Devices = append(response.Devices, s.tailOverview(now, includeHistory, c.StaleAfterSeconds)...)
	s.mu.Unlock()
	sort.Slice(response.Devices, func(i, j int) bool {
		a, b := response.Devices[i], response.Devices[j]
		if a.Name == b.Name {
			return a.ID < b.ID
		}
		return a.Name < b.Name
	})
	reply(w, 200, response)
}

func alerts(d model.Device) []model.Alert {
	out := []model.Alert{}
	if d.Status == "offline" {
		return append(out, model.Alert{Level: "warning", Code: "offline", Message: "设备离线，以下为最后一次上报的数据"})
	}
	if d.Snapshot == nil {
		return out
	}
	for _, v := range d.Snapshot.Disks {
		level := ""
		if v.Percent >= 90 || (v.Total >= 32<<30 && v.Free < 10<<30) {
			level = "warning"
		}
		if v.Percent >= 97 {
			level = "critical"
		}
		if level != "" {
			label := v.VolumeName
			if label == "" {
				label = v.Path
			}
			out = append(out, model.Alert{Level: level, Code: "disk", Resource: v.Path, Message: fmt.Sprintf("%s 剩余 %s（已用 %.0f%%）", label, diskSize(v.Free), v.Percent)})
		}
	}
	if d.Snapshot.Memory.Percent >= 92 {
		out = append(out, model.Alert{Level: "warning", Code: "memory", Message: fmt.Sprintf("内存使用率 %.0f%%", d.Snapshot.Memory.Percent)})
	}
	for index, g := range d.Snapshot.GPUs {
		if g.MemoryKind != "unified" && g.MemoryUsedKnown && g.MemoryTotal > 0 && float64(g.MemoryUsed)/float64(g.MemoryTotal) >= .95 {
			out = append(out, model.Alert{Level: "warning", Code: "vram", Resource: fmt.Sprint(index), Message: g.Name + " 显存使用率超过 95%"})
		}
	}
	return out
}

func diskSize(bytes uint64) string {
	if bytes < 1000 {
		return fmt.Sprintf("%d B", bytes)
	}
	units := [...]string{"kB", "MB", "GB", "TB", "PB"}
	value := float64(bytes) / 1000
	i := 0
	for value >= 1000 && i+1 < len(units) {
		value /= 1000
		i++
	}
	return fmt.Sprintf("%.2f %s", value, units[i])
}
