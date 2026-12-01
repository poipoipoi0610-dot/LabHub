package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"labhub/internal/collector"
	"labhub/internal/config"
	"labhub/internal/diaglog"
	"labhub/internal/hub"
	"labhub/internal/model"
	"labhub/internal/pullcollector"
)

func main() {
	log.SetOutput(diaglog.BoundedStderr(os.Stderr))
	if err := run(os.Args[1:]); err != nil {
		log.Print(err)
		os.Exit(1)
	}
}

func run(args []string) error {
	if len(args) == 0 {
		usage()
		return nil
	}
	switch args[0] {
	case "init":
		return initialize(args[1:])
	case "pair":
		return pair(args[1:])
	case "hub":
		return serve(args[1:])
	case "agent":
		return agent(args[1:])
	case "collector":
		return serveCollector(args[1:])
	case "token":
		return token(args[1:])
	case "sample":
		return sample()
	case "version", "--version":
		fmt.Println("LabHub", hub.Version)
		return nil
	case "help", "--help", "-h":
		usage()
		return nil
	default:
		return fmt.Errorf("unknown command %q; run labhub help", args[0])
	}
}

func usage() {
	fmt.Print(`LabHub — lightweight private device monitor

  labhub init   --config hub.json
  labhub pair   --config hub.json --id macbook --name "MacBook Pro" --url http://hub:7331 --out macbook.agent.json
  labhub hub    --config hub.json [--listen 127.0.0.1:7331] [--viewer-listen 127.0.0.1:17331]
  labhub agent  --config macbook.agent.json [--once]
  labhub collector                       Serve metrics on this device's Tailscale IPs (TCP 7332)
  labhub token  --config hub.json       Print the dashboard sign-in token
  labhub sample                        Print this device's metrics once
  labhub hub    --demo --listen 127.0.0.1:3000

Use --log-dir PATH with hub, agent or collector for rotating diagnostic logs.
Use Tailscale or a trusted LAN; HTTP has no transport encryption outside a VPN.
macOS native menu bar companion: macos/build.sh
`)
}

func initialize(args []string) error {
	f := commandFlags("init")
	path := f.String("config", "hub.json", "hub configuration path")
	if err := f.Parse(args); err != nil {
		return err
	}
	t, err := config.Token()
	if err != nil {
		return err
	}
	c := config.Hub{Listen: "127.0.0.1:7331", ViewerToken: t, StatePath: "data/state.json", StaleAfterSeconds: 60, Peers: []config.Peer{}}
	if err = config.WriteNew(*path, c); err != nil {
		return err
	}
	fmt.Printf("Created %s. Run labhub hub to discover Tailscale devices and labhub token for the dashboard credential.\n", *path)
	return nil
}

func pair(args []string) error {
	f := commandFlags("pair")
	path := f.String("config", "hub.json", "hub configuration path")
	id := f.String("id", "", "unique device ID")
	name := f.String("name", "", "display name")
	url := f.String("url", "", "hub origin")
	out := f.String("out", "", "new agent config path")
	if err := f.Parse(args); err != nil {
		return err
	}
	if !config.ValidID(*id) || *out == "" {
		return errors.New("--id and --out are required; ID uses letters, digits, - and _")
	}
	if err := config.ValidURL(*url); err != nil {
		return err
	}
	if len(*name) > 128 {
		return errors.New("name is too long")
	}
	if *name == "" {
		*name = *id
	}
	unlock, err := config.LockPair(*path)
	if err != nil {
		return err
	}
	defer unlock()
	c, err := config.ReadHub(*path)
	if err != nil {
		return err
	}
	var original config.Hub
	if err = config.Read(*path, &original); err != nil {
		return err
	}
	c.StatePath = original.StatePath
	for _, p := range c.Peers {
		if p.ID == *id {
			return errors.New("device ID already exists; use a new ID or remove the existing entry first")
		}
	}
	t, err := config.Token()
	if err != nil {
		return err
	}
	a := config.Agent{ID: *id, Name: *name, URL: strings.TrimRight(*url, "/"), Token: t, IntervalSeconds: 15}
	if err = config.WriteNew(*out, a); err != nil {
		return err
	}
	c.Peers = append(c.Peers, config.Peer{ID: *id, Name: *name, Token: t})
	if err = config.WriteAtomic(*path, c); err != nil {
		_ = os.Remove(*out)
		return err
	}
	fmt.Printf("Registered %s. Transfer only %s to that device, then run labhub agent --config <that-file>. The hub reloads peers automatically.\n", *name, *out)
	return nil
}

func token(args []string) error {
	f := commandFlags("token")
	path := f.String("config", "hub.json", "hub configuration path")
	if err := f.Parse(args); err != nil {
		return err
	}
	c, err := config.ReadHub(*path)
	if err != nil {
		return err
	}
	fmt.Println(c.ViewerToken)
	return nil
}

func contextForSignals() (context.Context, context.CancelFunc) {
	return signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
}

func serveCollector(args []string) error {
	f := newServiceFlags("collector")
	return f.run(args, func() error {
		if f.NArg() != 0 {
			return errors.New("labhub collector takes no positional arguments")
		}
		ctx, cancel := contextForSignals()
		defer cancel()
		return pullcollector.Run(ctx)
	})
}

func serve(args []string) error {
	f := newServiceFlags("hub")
	path := f.String("config", "hub.json", "hub configuration path")
	listen := f.String("listen", "", "listen address override")
	viewerListen := f.String("viewer-listen", "", "additional proxy listener for viewers and paired agents; device selection is read-only")
	demo := f.Bool("demo", false, "read-only synthetic data, no credentials")
	return f.run(args, func() error { return runHub(*path, *listen, *viewerListen, *demo) })
}

func runHub(path, listen, viewerListen string, demo bool) error {
	c := config.Hub{Listen: "127.0.0.1:7331", StaleAfterSeconds: 60}
	configPath := ""
	if !demo {
		var err error
		configPath, err = filepath.Abs(path)
		if err != nil {
			return err
		}
		c, err = config.ReadHub(configPath)
		if err != nil {
			return err
		}
	}
	if listen != "" {
		c.Listen = listen
	}
	if viewerListen != "" {
		c.ViewerListen = viewerListen
	}
	s, err := hub.New(c, configPath, demo)
	if err != nil {
		return err
	}
	servers := []*http.Server{{Addr: c.Listen, Handler: s.Handler()}}
	if c.ViewerListen != "" {
		servers = append(servers, &http.Server{Addr: c.ViewerListen, Handler: s.ViewerHandler()})
	}
	// Reserve every address before serving. A port conflict must leave neither
	// a half-running hub nor an accidentally writable proxy target.
	listeners := make([]net.Listener, len(servers))
	for i, server := range servers {
		server.ReadHeaderTimeout = 5 * time.Second
		server.ReadTimeout = 15 * time.Second
		server.WriteTimeout = 15 * time.Second
		server.IdleTimeout = 60 * time.Second
		server.MaxHeaderBytes = 16 << 10
		listeners[i], err = net.Listen("tcp", server.Addr)
		if err != nil {
			return err
		}
		defer listeners[i].Close()
		defer server.Close()
	}
	ctx, cancel := contextForSignals()
	defer cancel()
	go s.RunTailscale(ctx)
	done := make(chan error, len(servers))
	for i, server := range servers {
		go func() { done <- server.Serve(listeners[i]) }()
	}
	log.Printf("LabHub %s listening on %s (demo=%t)", hub.Version, c.Listen, demo)
	if c.ViewerListen != "" {
		log.Printf("dashboard and paired agent listener on %s (read-only device selection)", c.ViewerListen)
	}
	select {
	case err = <-done:
		if errors.Is(err, http.ErrServerClosed) {
			err = nil
		}
	case <-ctx.Done():
	}
	cancel()
	stop, finish := context.WithTimeout(context.Background(), 5*time.Second)
	defer finish()
	for _, server := range servers {
		err = errors.Join(err, server.Shutdown(stop))
	}
	return err
}

func sample() error {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	name, _ := os.Hostname()
	s, err := collector.Collect(ctx, "local", name)
	if err != nil {
		return err
	}
	e := json.NewEncoder(os.Stdout)
	e.SetIndent("", "  ")
	return e.Encode(s)
}

func agent(args []string) error {
	f := newServiceFlags("agent")
	path := f.String("config", "", "agent configuration path")
	once := f.Bool("once", false, "collect and report once")
	return f.run(args, func() error { return runAgent(*path, *once) })
}

func runAgent(path string, once bool) error {
	if path == "" {
		return errors.New("--config is required")
	}
	c, err := config.ReadAgent(path)
	if err != nil {
		return err
	}
	ctx, cancel := contextForSignals()
	defer cancel()
	client := &http.Client{Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return errors.New("hub redirects are not allowed") }}
	defer client.CloseIdleConnections()
	interval := time.Duration(c.IntervalSeconds) * time.Second
	log.Printf("LabHub agent %s: sample every %s", c.ID, interval)
	report := func(p model.Snapshot) error {
		b, err := json.Marshal(p)
		if err != nil {
			return err
		}
		req, err := http.NewRequestWithContext(ctx, "POST", strings.TrimRight(c.URL, "/")+"/api/report", bytes.NewReader(b))
		if err != nil {
			return err
		}
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+c.Token)
		res, err := client.Do(req)
		if err != nil {
			return fmt.Errorf("report failed: %w", err)
		}
		defer res.Body.Close()
		_, _ = io.Copy(io.Discard, io.LimitReader(res.Body, 4096))
		if res.StatusCode != http.StatusOK {
			return fmt.Errorf("hub returned HTTP %d", res.StatusCode)
		}
		return nil
	}
	var sampling, reporting diaglog.Incident
	for {
		sampleCtx, stopSample := context.WithTimeout(ctx, 8*time.Second)
		p, err := collector.Collect(sampleCtx, c.ID, c.Name)
		stopSample()
		if once {
			if err != nil {
				return fmt.Errorf("collect: %w", err)
			}
			return report(p)
		}
		if ctx.Err() != nil {
			return nil
		}
		sampling.Observe("agent sampling", err)
		if err == nil {
			err = report(p)
			if ctx.Err() != nil {
				return nil
			}
			reporting.Observe("agent report", err)
		}
		timer := time.NewTimer(interval)
		select {
		case <-ctx.Done():
			timer.Stop()
			return nil
		case <-timer.C:
		}
	}
}
