// Package pullcollector serves locally sampled metrics over Tailscale.
package pullcollector

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/netip"
	"slices"
	"sync/atomic"
	"time"

	"labhub/internal/collector"
	"labhub/internal/diaglog"
	"labhub/internal/model"
	"labhub/internal/tailscale"
)

const sampleInterval = 15 * time.Second

type metrics struct {
	latest atomic.Pointer[model.Snapshot]
}

type sampler func(context.Context, string, string) (model.Snapshot, error)

func (m *metrics) refresh(ctx context.Context, self tailscale.Device, collect sampler) error {
	sample, err := collect(ctx, self.ID, self.Name)
	if err != nil {
		m.latest.Store(nil)
		return err
	}
	m.latest.Store(&sample)
	return nil
}

func (m *metrics) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET "+tailscale.MetricsPath, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		sample := m.latest.Load()
		if sample == nil || time.Since(sample.Timestamp) > 2*sampleInterval {
			http.Error(w, "metrics unavailable", http.StatusServiceUnavailable)
			return
		}
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		_ = json.NewEncoder(w).Encode(sample)
	})
	return mux
}

func localDevice(ctx context.Context) (tailscale.Device, error) {
	devices, err := tailscale.Discover(ctx)
	if err != nil {
		return tailscale.Device{}, err
	}
	for _, device := range devices {
		if device.Self && device.ID != "" && len(device.IPs) > 0 {
			return device, nil
		}
	}
	return tailscale.Device{}, errors.New("local Tailscale device has no usable IP; connect the Tailscale client")
}

type binding struct {
	device tailscale.Device
	server *http.Server
	cache  metrics
	errors chan error
}

func localAddresses(device tailscale.Device) ([]netip.AddrPort, error) {
	if !device.Self || device.ID == "" || len(device.IPs) == 0 {
		return nil, errors.New("a local Tailscale identity and address are required")
	}
	addrs := make([]netip.AddrPort, 0, len(device.IPs))
	for _, raw := range device.IPs {
		ip, err := netip.ParseAddr(raw)
		if err != nil || !tailscale.IsOverlayIP(ip) {
			return nil, fmt.Errorf("invalid local Tailscale IP %q", raw)
		}
		addrs = append(addrs, netip.AddrPortFrom(ip, tailscale.Port))
	}
	return addrs, nil
}

type tcpListener func(context.Context, string, string) (net.Listener, error)

func listen(ctx context.Context, device tailscale.Device, open tcpListener) (*binding, error) {
	addrs, err := localAddresses(device)
	if err != nil {
		return nil, err
	}
	b := &binding{device: device, errors: make(chan error, len(device.IPs))}
	b.server = &http.Server{
		Handler: b.cache.handler(), ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout: 10 * time.Second, WriteTimeout: 10 * time.Second,
		IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16 << 10,
	}
	var listeners []net.Listener
	for _, addr := range addrs {
		ln, err := open(ctx, "tcp", addr.String())
		if err != nil {
			for _, previous := range listeners {
				_ = previous.Close()
			}
			return nil, fmt.Errorf("listen on Tailscale address %s: %w", addr, err)
		}
		listeners = append(listeners, ln)
	}
	for _, ln := range listeners {
		log.Printf("LabHub collector listening on %s, sampling every %s", ln.Addr(), sampleInterval)
		go func() { b.errors <- b.server.Serve(ln) }()
	}
	return b, nil
}

// Run refreshes both the cached sample and the local identity. A tailnet
// account or address change closes old connections before opening new ones.
func Run(ctx context.Context) error {
	ticker := time.NewTicker(sampleInterval)
	defer ticker.Stop()
	var lc net.ListenConfig
	return run(ctx, ticker.C, localDevice, lc.Listen, collector.Collect)
}

func run(ctx context.Context, ticks <-chan time.Time, self func(context.Context) (tailscale.Device, error), open tcpListener, collect sampler) error {
	var active *binding
	defer func() {
		if active != nil {
			_ = active.server.Close()
		}
	}()
	var connection, sampling diaglog.Incident
	started := false
	for {
		device, err := self(ctx)
		if ctx.Err() != nil {
			return nil
		}
		if active != nil && (err != nil || active.device.ID != device.ID || !slices.Equal(active.device.IPs, device.IPs)) {
			_ = active.server.Close()
			active = nil
		}
		if err == nil && active == nil {
			active, err = listen(ctx, device, open)
		}
		if ctx.Err() != nil {
			return nil
		}
		if err != nil && !started {
			return err
		}
		connection.Observe("Tailscale collector connection", err)
		var serveErrors <-chan error
		if err == nil {
			started = true
			serveErrors = active.errors
			sampleErr := active.cache.refresh(ctx, device, collect)
			if ctx.Err() == nil {
				sampling.Observe("Tailscale collector sampling", sampleErr)
			}
		}
		select {
		case <-ctx.Done():
			return nil
		case err := <-serveErrors:
			return err
		case <-ticks:
		}
	}
}
