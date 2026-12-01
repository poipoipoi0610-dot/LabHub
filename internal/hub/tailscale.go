package hub

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"labhub/internal/config"
	"labhub/internal/diaglog"
	"labhub/internal/model"
	"labhub/internal/tailscale"
)

type tailRecord struct {
	Node   tailscale.Device `json:"node"`
	Sample *stored          `json:"sample,omitempty"`
	status string
	cancel context.CancelFunc
}

// The sidecar keeps selections and their last successful measurements in one
// atomic file. The existing push-agent state and pairing config stay independent.
type tailMonitor struct {
	dirty    bool
	path     string
	selected map[string]*tailRecord
	visible  map[string]tailscale.Device
	problem  string
	discover func(context.Context) ([]tailscale.Device, error)
	client   *http.Client
	wake     chan struct{}

	persistLog diaglog.Incident
}

func (s *Server) initTailscale() error {
	t := &s.tail
	t.selected = make(map[string]*tailRecord)
	t.problem = "正在读取本机 Tailscale 状态"
	t.discover = tailscale.Discover
	t.wake = make(chan struct{}, 1)
	// Use direct connections to discovered overlay addresses. Never follow a
	// collector's redirect or send samples through an environment HTTP proxy.
	t.client = &http.Client{Transport: &http.Transport{IdleConnTimeout: 30 * time.Second}, CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}}
	if s.demo || s.cfg.StatePath == "" {
		return nil
	}
	t.path = s.cfg.StatePath + ".tailscale.json"
	b, err := os.ReadFile(t.path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if err := json.Unmarshal(b, &t.selected); err != nil {
		return err
	}
	if t.selected == nil {
		return errors.New("invalid Tailscale selection file")
	}
	for id, record := range t.selected {
		if record == nil || id == "" || record.Node.ID != id {
			return errors.New("invalid Tailscale selection entry")
		}
		record.status = "pending"
	}
	return nil
}

// RunTailscale refreshes the local inventory even when no dashboard is open.
// The HTTP request destination always comes from the current discovery cycle.
func (s *Server) RunTailscale(ctx context.Context) {
	if s.demo {
		return
	}
	ticker := time.NewTicker(15 * time.Second)
	defer ticker.Stop()
	defer s.tail.client.CloseIdleConnections()
	for ctx.Err() == nil {
		s.pollTail(ctx)
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		case <-s.tail.wake:
		}
	}
}

func (s *Server) pollTail(ctx context.Context) {
	devices, err := s.tail.discover(ctx)
	if ctx.Err() != nil {
		return
	}
	t := &s.tail
	s.mu.Lock()
	t.visible = make(map[string]tailscale.Device, len(devices))
	if err != nil {
		t.problem = err.Error()
		for _, rec := range t.selected {
			rec.status = "discovery_unavailable"
		}
		s.mu.Unlock()
		return
	}
	t.problem = ""
	for _, device := range devices {
		t.visible[device.ID] = device
	}
	type job struct {
		node tailscale.Device
		rec  *tailRecord
	}
	jobs := make(chan job, len(t.selected))
	for id, rec := range t.selected {
		d, visible := t.visible[id]
		if !visible {
			rec.status = "discovery_unavailable"
			continue
		}
		old := rec.Node
		if old.Name != d.Name || old.OS != d.OS || old.Self != d.Self || old.Online != d.Online || !slices.Equal(old.IPs, d.IPs) {
			rec.Node = d
			t.dirty = true
		}
		if !d.Online {
			rec.status = "offline"
			continue
		}
		if rec.status == "offline" || rec.status == "discovery_unavailable" {
			rec.status = "pending"
		}
		jobs <- job{d, rec}
	}
	close(jobs)
	workers := min(len(jobs), 8)
	s.mu.Unlock()

	var group sync.WaitGroup
	for i := 0; i < workers; i++ {
		group.Add(1)
		go func() {
			defer group.Done()
			for j := range jobs {
				s.pullSelected(ctx, j.node, j.rec)
			}
		}()
	}
	group.Wait()
	s.mu.Lock()
	defer s.mu.Unlock()
	if t.dirty && t.path != "" && ctx.Err() == nil {
		if err := t.persist(t.selected); err == nil {
			t.dirty = false
		}
	}
}

// Both selection changes and background samples write the same state file.
func (t *tailMonitor) persist(records map[string]*tailRecord) error {
	err := config.WriteAtomic(t.path, records)
	t.persistLog.Observe("persist Tailscale state", err)
	return err
}

func (s *Server) pullSelected(ctx context.Context, node tailscale.Device, rec *tailRecord) {
	s.mu.Lock()
	if s.tail.selected[node.ID] != rec || ctx.Err() != nil {
		s.mu.Unlock()
		return
	}
	requestCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
	rec.cancel = cancel
	s.mu.Unlock()
	sample, status := s.fetchTail(requestCtx, node)
	cancel()
	s.mu.Lock()
	defer s.mu.Unlock()
	rec.cancel = nil
	if s.tail.selected[node.ID] != rec || ctx.Err() != nil {
		return
	}
	rec.status = status
	if status == "online" {
		var previous stored
		if rec.Sample != nil {
			previous = *rec.Sample
			if sample.Timestamp.Equal(previous.Snapshot.Timestamp) {
				return // Two polls can read the same cached measurement.
			}
		}
		value := recordSample(previous, sample, s.now().UTC())
		rec.Sample = &value
		s.tail.dirty = true
	}
}

func (s *Server) fetchTail(ctx context.Context, node tailscale.Device) (model.Snapshot, string) {
	var empty model.Snapshot
	if len(node.IPs) == 0 {
		return empty, "metrics_unavailable"
	}
	for _, raw := range node.IPs {
		if ctx.Err() != nil {
			break
		}
		ip, err := netip.ParseAddr(raw)
		if err != nil || !tailscale.IsOverlayIP(ip) {
			continue
		}
		target := "http://" + net.JoinHostPort(ip.String(), strconv.Itoa(tailscale.Port)) + tailscale.MetricsPath
		attempt, cancel := context.WithTimeout(ctx, 4*time.Second)
		req, err := http.NewRequestWithContext(attempt, http.MethodGet, target, nil)
		if err != nil {
			cancel()
			return empty, "metrics_unavailable"
		}
		resp, err := s.tail.client.Do(req)
		if err != nil {
			cancel()
			continue
		}
		data, err := io.ReadAll(io.LimitReader(resp.Body, maxBody+1))
		resp.Body.Close()
		cancel()
		// Zero is a real measurement; reject missing or null percentages.
		p := model.Snapshot{CPUPercent: -1, Memory: model.Memory{Percent: -1}}
		if resp.StatusCode != http.StatusOK || err != nil || len(data) > maxBody ||
			json.Unmarshal(data, &p) != nil || p.ID != node.ID || validate(p) != nil {
			return empty, "metrics_unavailable"
		}
		age := s.now().Sub(p.Timestamp)
		if age > time.Duration(s.cfg.StaleAfterSeconds)*time.Second || age < -time.Minute {
			return empty, "metrics_unavailable"
		}
		p.ID, p.Name = "ts:"+node.ID, node.Name
		return p, "online"
	}
	return empty, "collector_unavailable"
}

// tailOverview must be called with the server mutex held.
func (s *Server) tailOverview(now time.Time, history bool, staleSeconds int) []model.Device {
	out := make([]model.Device, 0, len(s.tail.selected))
	for id, rec := range s.tail.selected {
		d := model.Device{
			ID: "ts:" + id, DeviceName: s.deviceName("ts:"+id, rec.Node.Name), OS: rec.Node.OS, IPs: rec.Node.IPs, Status: rec.status,
			History: []model.HistoryPoint{}, Alerts: []model.Alert{},
		}
		if v := rec.Sample; v != nil {
			d.LastSeen, d.Snapshot = &v.LastSeen, &v.Snapshot
			if history {
				d.History = v.History
			}
			if d.Status == "online" && now.Sub(v.Snapshot.Timestamp) > time.Duration(staleSeconds)*time.Second {
				d.Status = "metrics_unavailable"
			}
		}
		switch d.Status {
		case "online":
			d.Alerts = alerts(d)
		case "offline":
			d.Alerts = append(d.Alerts, model.Alert{Level: "warning", Code: d.Status, Message: "Tailscale 显示设备离线"})
		case "collector_unavailable":
			d.Alerts = append(d.Alerts, model.Alert{Level: "warning", Code: d.Status, Message: "设备在 Tailscale 在线，Hub 无法连接采集器"})
		case "metrics_unavailable":
			d.Alerts = append(d.Alerts, model.Alert{Level: "warning", Code: d.Status, Message: "采集器未提供有效的近期指标"})
		case "discovery_unavailable":
			d.Alerts = append(d.Alerts, model.Alert{Level: "warning", Code: d.Status, Message: "本机当前无法确认此 Tailscale 设备的状态"})
		}
		out = append(out, d)
	}
	return out
}

type selectionDevice struct {
	tailscale.Device
	SourceName string `json:"source_name"`
	CustomName string `json:"custom_name"`
	Selected   bool   `json:"selected"`
	Visible    bool   `json:"visible"`
}

type inventory struct {
	Devices        []selectionDevice `json:"devices"`
	DiscoveryError string            `json:"discovery_error"`
	CanManage      bool              `json:"can_manage"`
}

func (s *Server) inventory(manage bool) inventory {
	result := inventory{Devices: []selectionDevice{}, DiscoveryError: s.tail.problem, CanManage: manage}
	if s.demo {
		result.DiscoveryError = "演示模式不读取本机 Tailscale 设备"
		return result
	}
	for id, d := range s.tail.visible {
		result.Devices = append(result.Devices, selectionDevice{Device: d, Visible: true, Selected: s.tail.selected[id] != nil})
	}
	for id, rec := range s.tail.selected {
		if _, visible := s.tail.visible[id]; !visible {
			node := rec.Node
			node.Online = false
			result.Devices = append(result.Devices, selectionDevice{Device: node, Selected: true})
		}
	}
	for i := range result.Devices {
		d := &result.Devices[i]
		label := s.deviceName("ts:"+d.ID, d.Name)
		d.Name, d.SourceName, d.CustomName = label.Name, label.SourceName, label.CustomName
	}
	sort.Slice(result.Devices, func(i, j int) bool {
		a, b := result.Devices[i], result.Devices[j]
		if a.Name == b.Name {
			return a.ID < b.ID
		}
		return a.Name < b.Name
	})
	return result
}

func localManagement(r *http.Request) bool {
	for k := range r.Header {
		key := strings.ToLower(k)
		if key == "forwarded" || strings.HasPrefix(key, "x-forwarded-") ||
			key == "x-real-ip" || strings.HasPrefix(key, "tailscale-user-") {
			return false
		}
	}
	if origin := r.Header.Get("Origin"); origin != "" {
		u, err := url.Parse(origin)
		scheme := "http"
		if r.TLS != nil {
			scheme = "https"
		}
		if err != nil || u.Scheme != scheme || !strings.EqualFold(u.Host, r.Host) || u.User != nil || u.Path != "" || u.RawQuery != "" || u.Fragment != "" {
			return false
		}
	}
	remote, err := netip.ParseAddrPort(r.RemoteAddr)
	if err != nil {
		return false
	}
	host := r.Host
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	host = strings.Trim(host, "[]")
	src := remote.Addr().Unmap()
	dst, _ := netip.ParseAddr(host)
	if src.IsLoopback() {
		return strings.EqualFold(host, "localhost") || dst.Unmap().IsLoopback()
	}
	local, ok := r.Context().Value(http.LocalAddrContextKey).(*net.TCPAddr)
	return ok && dst.Unmap() == src && local.AddrPort().Addr().Unmap() == src
}

func (s *Server) tailDevices(w http.ResponseWriter, r *http.Request, allowManagement bool) {
	c, err := s.configuration()
	if err != nil {
		failure(w, 503, "configuration unavailable")
		return
	}
	if !s.viewer(r, c) {
		failure(w, 401, "viewer authentication required")
		return
	}
	manage := s.canManage(r, allowManagement)
	if r.Method == http.MethodGet || r.Method == http.MethodHead {
		s.mu.Lock()
		result := s.inventory(manage)
		s.mu.Unlock()
		reply(w, 200, result)
		return
	}
	if !manage {
		failure(w, 403, "只能在 Hub 本机已登录的控制台修改监控设备")
		return
	}
	var body struct {
		IDs         []string `json:"ids"`
		PreviousIDs []string `json:"previous_ids"`
	}
	if decode(w, r, &body) != nil || body.IDs == nil {
		failure(w, 400, "ids must be an array of node IDs")
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	t := &s.tail
	if body.PreviousIDs != nil && !sameSelection(t.selected, body.PreviousIDs) {
		failure(w, 409, "其他窗口已更新选择，请重新读取设备列表")
		return
	}
	next := make(map[string]*tailRecord, len(body.IDs))
	for _, id := range body.IDs {
		if next[id] != nil {
			failure(w, 400, "duplicate node ID")
			return
		}
		if rec := t.selected[id]; rec != nil {
			next[id] = rec
		} else if d, ok := t.visible[id]; ok {
			next[id] = &tailRecord{Node: d, status: "pending"}
			if !d.Online {
				next[id].status = "offline"
			}
		} else {
			failure(w, 400, "unknown node ID")
			return
		}
	}
	if !sameSelection(t.selected, body.IDs) {
		if t.path != "" {
			if err := t.persist(next); err != nil {
				failure(w, 500, "unable to persist Tailscale selection")
				return
			}
		}
		for id, rec := range t.selected {
			if next[id] == nil && rec.cancel != nil {
				rec.cancel()
			}
		}
		t.selected = next
		t.dirty = false
		select {
		case t.wake <- struct{}{}:
		default:
		}
	}
	reply(w, 200, s.inventory(manage))
}

func sameSelection(records map[string]*tailRecord, ids []string) bool {
	if len(records) != len(ids) {
		return false
	}
	seen := make(map[string]bool, len(ids))
	for _, id := range ids {
		if records[id] == nil || seen[id] {
			return false
		}
		seen[id] = true
	}
	return true
}
