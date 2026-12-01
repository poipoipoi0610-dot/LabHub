package config

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func validHub() Hub {
	return Hub{ViewerToken: strings.Repeat("v", 64), StaleAfterSeconds: 60, StatePath: "data/state.json", Peers: []Peer{{ID: "device", Name: "Device", Token: strings.Repeat("a", 64)}}}
}

func TestRejectAmbiguousCredentials(t *testing.T) {
	for _, tc := range []struct {
		name   string
		change func(*Hub)
	}{
		{"viewer_as_agent", func(c *Hub) { c.Peers[0].Token = c.ViewerToken }},
		{"duplicate_agent_token", func(c *Hub) { c.Peers = append(c.Peers, Peer{ID: "other", Token: c.Peers[0].Token}) }},
		{"duplicate_id", func(c *Hub) { c.Peers = append(c.Peers, Peer{ID: "device", Token: strings.Repeat("b", 64)}) }},
		{"invalid_id", func(c *Hub) { c.Peers[0].ID = "../device" }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := validHub()
			tc.change(&c)
			path := filepath.Join(t.TempDir(), "hub.json")
			if err := WriteNew(path, c); err != nil {
				t.Fatal(err)
			}
			if _, err := ReadHub(path); err == nil {
				t.Fatal("invalid credentials accepted")
			}
		})
	}
}

func TestConfigRequiresSingleJSONValue(t *testing.T) {
	b, err := json.Marshal(validHub())
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "hub.json")
	if err := os.WriteFile(path, append(b, []byte("\n{}")...), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := ReadHub(path); err == nil {
		t.Fatal("trailing JSON value accepted")
	}
}

func TestValidURLRequiresUsableOrigin(t *testing.T) {
	for _, raw := range []string{"http://hub:7331", "https://my-host.example", "http://100.70.8.9:7331/", "http://[fd7a:115c:a1e0::1]:7331"} {
		if err := ValidURL(raw); err != nil {
			t.Errorf("valid origin %q: %v", raw, err)
		}
	}
	for _, raw := range []string{"file:///tmp/hub", "http://name:secret@hub:7331", "http://hub:7331/api", "http://hub:7331/?token=secret", "http://hub:7331/#token", "http://:7331"} {
		if err := ValidURL(raw); err == nil {
			t.Errorf("invalid origin %q accepted", raw)
		}
	}
}

func TestCredentialWritesPreserveExistingAndPrivateMode(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hub.json")
	c := validHub()
	if err := WriteNew(path, c); err != nil {
		t.Fatal(err)
	}
	original, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := WriteNew(path, map[string]string{"replacement": "bad"}); err == nil {
		t.Fatal("existing credential overwritten")
	}
	current, _ := os.ReadFile(path)
	if string(current) != string(original) {
		t.Fatal("existing credential changed")
	}
	if runtime.GOOS != "windows" {
		info, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		if info.Mode().Perm() != 0600 {
			t.Fatalf("credential mode = %o", info.Mode().Perm())
		}
	}
	c.Peers = append(c.Peers, Peer{ID: "new", Token: strings.Repeat("b", 64)})
	if err := WriteAtomic(path, c); err != nil {
		t.Fatal(err)
	}
	got, err := ReadHub(path)
	if err != nil {
		t.Fatal(err)
	}
	if len(got.Peers) != 2 {
		t.Fatal("atomic replacement lost registrations")
	}
}

func TestPairLockExcludesConcurrentWriterAndCanBeReacquired(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hub.json")
	unlock, err := LockPair(path)
	if err != nil {
		t.Fatal(err)
	}
	released := false
	t.Cleanup(func() {
		if !released {
			unlock()
		}
	})
	if otherUnlock, err := LockPair(path); err == nil {
		otherUnlock()
		t.Fatal("second writer acquired active pairing lock")
	}
	if _, err := os.Stat(path + ".pair.lock"); err != nil {
		t.Fatalf("failed acquisition disturbed existing lock: %v", err)
	}
	unlock()
	released = true
	if _, err := os.Stat(path + ".pair.lock"); !os.IsNotExist(err) {
		t.Fatalf("release left lock file: %v", err)
	}
	lastUnlock, err := LockPair(path)
	if err != nil {
		t.Fatalf("cannot reacquire released lock: %v", err)
	}
	lastUnlock()
}
