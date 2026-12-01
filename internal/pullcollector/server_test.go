package pullcollector

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"slices"
	"strings"
	"testing"
	"time"

	"labhub/internal/model"
	"labhub/internal/tailscale"
)

func TestLocalAddresses(t *testing.T) {
	d := tailscale.Device{Self: true, ID: "n1", IPs: []string{"100.76.1.2", "fd7a:115c:a1e0::1234"}}
	got, err := localAddresses(d)
	want := []netip.AddrPort{netip.MustParseAddrPort("100.76.1.2:7332"), netip.MustParseAddrPort("[fd7a:115c:a1e0::1234]:7332")}
	if err != nil || !slices.Equal(got, want) {
		t.Fatalf("listen addresses = %v, %v; want %v", got, err, want)
	}
	d.Self = false
	if _, err := localAddresses(d); err == nil {
		t.Fatal("accepted peer as listener identity")
	}
	d.Self = true
	for _, raw := range []string{"", "::", "0.0.0.0", "127.0.0.1", "192.168.0.1", "example.org"} {
		d.IPs = []string{"100.76.1.2", raw}
		if addrs, err := localAddresses(d); err == nil || addrs != nil {
			t.Errorf("accepted invalid or partial binding for %q", raw)
		}
	}
}

func TestMetricsServesOnlyFreshCachedSamples(t *testing.T) {
	var m metrics
	server := httptest.NewServer(m.handler())
	defer server.Close()
	get := func(wantStatus int) model.Snapshot {
		t.Helper()
		res, err := server.Client().Get(server.URL + tailscale.MetricsPath)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		if res.StatusCode != wantStatus || res.Header.Get("Cache-Control") != "no-store" {
			t.Fatalf("response = %d, %v", res.StatusCode, res.Header)
		}
		var sample model.Snapshot
		if res.StatusCode == http.StatusOK {
			if err := json.NewDecoder(res.Body).Decode(&sample); err != nil {
				t.Fatal(err)
			}
		}
		return sample
	}
	get(http.StatusServiceUnavailable)
	m.latest.Store(&model.Snapshot{ID: "n1", Timestamp: time.Now().Add(-3 * sampleInterval)})
	get(http.StatusServiceUnavailable)
	now := time.Now().UTC()
	m.latest.Store(&model.Snapshot{ID: "n1", Timestamp: now})
	if sample := get(http.StatusOK); sample.ID != "n1" || !sample.Timestamp.Equal(now) {
		t.Fatalf("sample = %+v", sample)
	}
	res, err := server.Client().Post(server.URL+tailscale.MetricsPath, "application/json", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("POST response = %d", res.StatusCode)
	}
}

func TestRefreshRebindAndShutdown(t *testing.T) {
	type update struct {
		node                    tailscale.Device
		discoveryErr, sampleErr error
	}
	type opened struct{ target, url string }
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	changes := make(chan update)
	ticks := make(chan time.Time)
	listeners := make(chan opened, 2)
	done := make(chan error, 1)
	var current update
	// Only the worker goroutine accesses current and the counter.
	self := func(ctx context.Context) (tailscale.Device, error) {
		select {
		case current = <-changes:
			return current.node, current.discoveryErr
		case <-ctx.Done():
			return tailscale.Device{}, ctx.Err()
		}
	}
	open := func(ctx context.Context, network, addr string) (net.Listener, error) {
		var lc net.ListenConfig
		ln, err := lc.Listen(ctx, network, "127.0.0.1:0")
		if err == nil {
			listeners <- opened{addr, "http://" + ln.Addr().String() + tailscale.MetricsPath}
		}
		return ln, err
	}
	samples := 0
	collect := func(ctx context.Context, id, name string) (model.Snapshot, error) {
		samples++
		return model.Snapshot{ID: id, Name: name, CPUPercent: float64(samples), Timestamp: time.Now().UTC()}, current.sampleErr
	}
	go func() { done <- run(ctx, ticks, self, open, collect) }()
	advance := func(next update) {
		t.Helper()
		select {
		case changes <- next:
		case err := <-done:
			t.Fatalf("premature exit: %v", err)
		case <-ctx.Done():
			t.Fatal(ctx.Err())
		}
		// The next tick is consumed after the update and sample finish. The
		// worker then waits for the next status while requests read the cache.
		select {
		case ticks <- time.Now():
		case err := <-done:
			t.Fatalf("premature exit: %v", err)
		case <-ctx.Done():
			t.Fatal(ctx.Err())
		}
	}
	nextURL := func(target string) string {
		t.Helper()
		select {
		case bound := <-listeners:
			if bound.target != target {
				t.Fatalf("bound %q, want %q", bound.target, target)
			}
			return bound.url
		default:
			t.Fatalf("no listener opened for %s", target)
			return ""
		}
	}
	client := &http.Client{Timeout: time.Second}
	defer client.CloseIdleConnections()
	check := func(url string, status int, id string, sampleNumber int) {
		t.Helper()
		res, err := client.Get(url)
		if err != nil {
			if status == 0 {
				return
			}
			t.Fatal(err)
		}
		defer res.Body.Close()
		if res.StatusCode != status {
			t.Fatalf("GET = %d; want %d", res.StatusCode, status)
		}
		if status == http.StatusOK {
			var sample model.Snapshot
			if err := json.NewDecoder(res.Body).Decode(&sample); err != nil {
				t.Fatal(err)
			}
			if sample.ID != id || sample.CPUPercent != float64(sampleNumber) {
				t.Fatalf("unexpected sample %+v", sample)
			}
		}
	}
	first := tailscale.Device{Self: true, ID: "n1", IPs: []string{"100.76.1.2"}}
	second := tailscale.Device{Self: true, ID: "n2", IPs: []string{"100.76.1.3"}}
	advance(update{node: first})
	oldURL := nextURL("100.76.1.2:7332")
	check(oldURL, http.StatusOK, first.ID, 1)
	advance(update{node: first, sampleErr: errors.New("cannot sample memory")})
	check(oldURL, http.StatusServiceUnavailable, "", 0)
	advance(update{node: first})
	check(oldURL, http.StatusOK, first.ID, 3)
	advance(update{node: second})
	newURL := nextURL("100.76.1.3:7332")
	check(oldURL, 0, "", 0)
	check(newURL, http.StatusOK, second.ID, 4)
	advance(update{discoveryErr: errors.New("disconnected")})
	check(newURL, 0, "", 0)
	advance(update{node: second})
	newURL = nextURL("100.76.1.3:7332")
	check(newURL, http.StatusOK, second.ID, 5)
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("collector failed to stop after cancellation")
	}
	check(newURL, 0, "", 0)
}

func TestCollectorIncidentsAcrossReconnectAndStop(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	var output bytes.Buffer
	writer := log.Writer()
	log.SetOutput(&output)
	t.Cleanup(func() { log.SetOutput(writer) })
	node := tailscale.Device{Self: true, ID: "node", IPs: []string{"100.76.1.2"}}
	startupErr := errors.New("client unavailable")
	if err := run(ctx, nil, func(context.Context) (tailscale.Device, error) {
		return tailscale.Device{}, startupErr
	}, nil, nil); err != startupErr || output.Len() != 0 {
		t.Fatalf("startup error = %v, logs = %q", err, output.String())
	}
	type cycle struct{ discoverErr, sampleErr error }
	cycles := []cycle{
		{sampleErr: errors.New("sensor A")},
		{discoverErr: errors.New("disconnected")},
		{discoverErr: errors.New("client restarting")},
		{sampleErr: errors.New("sensor B")},
		{},
		{sampleErr: errors.New("sensor C")},
		{}, // The sampler stops in this cycle before the result is published.
	}
	i := -1
	self := func(context.Context) (tailscale.Device, error) {
		i++
		return node, cycles[i].discoverErr
	}
	open := func(ctx context.Context, network, _ string) (net.Listener, error) {
		var lc net.ListenConfig
		return lc.Listen(ctx, network, "127.0.0.1:0")
	}
	sample := func(context.Context, string, string) (model.Snapshot, error) {
		if i == len(cycles)-1 {
			cancel()
		}
		return model.Snapshot{}, cycles[i].sampleErr
	}
	ticks := make(chan time.Time, len(cycles)-1)
	for i := 0; i < cap(ticks); i++ {
		ticks <- time.Now()
	}
	if err := run(ctx, ticks, self, open, sample); err != nil {
		t.Fatal(err)
	}
	got := output.String()
	for _, want := range []string{"sampling: sensor A", "connection: disconnected", "connection recovered (repeats since last log: 1)", "sampling recovered (repeats since last log: 1)", "sampling: sensor C"} {
		if strings.Count(got, want) != 1 {
			t.Errorf("want one %q in %s", want, got)
		}
	}
	if strings.Contains(got, "sensor B") || strings.Contains(got, "client restarting") || strings.Count(got, " recovered ") != 2 {
		t.Errorf("unexpected repeat or recovery in %s", got)
	}
}
