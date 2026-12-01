package main

import (
	"net"
	"os"
	"path/filepath"
	"testing"

	"labhub/internal/config"
)

func TestHubConflictingListenerPortsLeaveNoPartialService(t *testing.T) {
	probe, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := probe.Addr().String()
	probe.Close()
	if err := serve([]string{"--demo", "--listen", addr, "--viewer-listen", addr}); err == nil {
		t.Fatal("hub should refuse conflicting listener ports")
	}
	probe, err = net.Listen("tcp", addr)
	if err != nil {
		t.Fatalf("hub retained the primary address after a startup failure: %v", err)
	}
	probe.Close()
}

func TestInitDoesNotOverwriteConfiguration(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hub.json")
	if err := initialize([]string{"--config", path}); err != nil {
		t.Fatal(err)
	}
	original, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := initialize([]string{"--config", path}); err == nil {
		t.Fatal("second init should refuse existing credentials")
	}
	current, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if string(current) != string(original) {
		t.Fatal("init replaced existing configuration")
	}
}

func TestPairPreservesPeersAndScopesTokens(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "hub.json")
	if err := initialize([]string{"--config", path}); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"macbook", "workstation"} {
		out := filepath.Join(dir, id+".agent.json")
		if err := pair([]string{"--config", path, "--id", id, "--name", id, "--url", "http://hub:7331", "--out", out}); err != nil {
			t.Fatal(err)
		}
	}
	c, err := config.ReadHub(path)
	if err != nil {
		t.Fatal(err)
	}
	if len(c.Peers) != 2 {
		t.Fatalf("peers = %d", len(c.Peers))
	}
	for _, peer := range c.Peers {
		a, err := config.ReadAgent(filepath.Join(dir, peer.ID+".agent.json"))
		if err != nil {
			t.Fatal(err)
		}
		if a.Token != peer.Token || a.ID != peer.ID {
			t.Fatal("agent credential does not match registration")
		}
		if a.Token == c.ViewerToken {
			t.Fatal("viewer token reused as agent token")
		}
	}
	before, _ := os.ReadFile(path)
	if err := pair([]string{"--config", path, "--id", "macbook", "--url", "http://hub:7331", "--out", filepath.Join(dir, "duplicate.json")}); err == nil {
		t.Fatal("duplicate ID accepted")
	}
	after, _ := os.ReadFile(path)
	if string(before) != string(after) {
		t.Fatal("failed pair changed hub configuration")
	}
}

func TestPairPreservesNestedRelativeStatePath(t *testing.T) {
	t.Chdir(t.TempDir())
	path := filepath.Join("settings", "hub.json")
	if err := initialize([]string{"--config", path}); err != nil {
		t.Fatal(err)
	}
	before, err := config.ReadHub(path)
	if err != nil {
		t.Fatal(err)
	}
	beforePath, err := filepath.Abs(before.StatePath)
	if err != nil {
		t.Fatal(err)
	}
	if err := pair([]string{"--config", path, "--id", "macbook", "--url", "http://hub:7331", "--out", "macbook.agent.json"}); err != nil {
		t.Fatal(err)
	}
	after, err := config.ReadHub(path)
	if err != nil {
		t.Fatal(err)
	}
	afterPath, err := filepath.Abs(after.StatePath)
	if err != nil {
		t.Fatal(err)
	}
	if afterPath != beforePath {
		t.Fatalf("pair moved state path from %q to %q", beforePath, afterPath)
	}
}

func TestPairFailureReleasesLockAndExistingLockDoesNotCreateAgent(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "hub.json")
	out := filepath.Join(dir, "device.agent.json")
	if err := initialize([]string{"--config", path}); err != nil {
		t.Fatal(err)
	}
	args := []string{"--config", path, "--id", "device", "--url", "http://hub:7331", "--out", out}
	unlock, err := config.LockPair(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := pair(args); err == nil {
		unlock()
		t.Fatal("pair ignored active writer lock")
	}
	if _, err := os.Stat(out); !os.IsNotExist(err) {
		unlock()
		t.Fatal("blocked pair created an agent file")
	}
	unlock()
	if err := os.WriteFile(out, []byte("existing credential"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := pair(args); err == nil {
		t.Fatal("pair overwrote an existing agent file")
	}
	lastUnlock, err := config.LockPair(path)
	if err != nil {
		t.Fatalf("failed pair leaked lock: %v", err)
	}
	lastUnlock()
	c, err := config.ReadHub(path)
	if err != nil {
		t.Fatal(err)
	}
	if len(c.Peers) != 0 {
		t.Fatal("failed pair registered a device")
	}
}
