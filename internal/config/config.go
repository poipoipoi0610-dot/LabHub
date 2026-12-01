package config

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
)

type Peer struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Token string `json:"token"`
}

type Hub struct {
	Listen            string `json:"listen"`
	ViewerListen      string `json:"viewer_listen,omitempty"`
	ViewerToken       string `json:"viewer_token"`
	StatePath         string `json:"state_path"`
	StaleAfterSeconds int    `json:"stale_after_seconds"`
	Peers             []Peer `json:"peers"`
}

type Agent struct {
	ID              string `json:"id"`
	Name            string `json:"name"`
	URL             string `json:"url"`
	Token           string `json:"token"`
	IntervalSeconds int    `json:"interval_seconds"`
}

var validID = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$`)

func Token() (string, error) {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

func ValidID(id string) bool { return validID.MatchString(id) }

func Read(path string, out any) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	d := json.NewDecoder(f)
	d.DisallowUnknownFields()
	if err = d.Decode(out); err != nil {
		return fmt.Errorf("read config: %w", err)
	}
	if err = d.Decode(&struct{}{}); err != io.EOF {
		return errors.New("unexpected data after configuration JSON")
	}
	return nil
}

func ReadHub(path string) (Hub, error) {
	var c Hub
	if err := Read(path, &c); err != nil {
		return c, err
	}
	if len(c.ViewerToken) < 32 {
		return c, errors.New("viewer token must contain at least 32 characters")
	}
	if c.Listen == "" {
		c.Listen = "127.0.0.1:7331"
	}
	if c.StaleAfterSeconds < 15 {
		return c, errors.New("stale_after_seconds must be at least 15")
	}
	if c.StatePath == "" {
		c.StatePath = "data/state.json"
	}
	if !filepath.IsAbs(c.StatePath) {
		var err error
		c.StatePath, err = filepath.Abs(filepath.Join(filepath.Dir(path), c.StatePath))
		if err != nil {
			return c, err
		}
	}
	ids := map[string]bool{}
	tokens := map[string]bool{c.ViewerToken: true}
	for _, p := range c.Peers {
		if !ValidID(p.ID) || ids[p.ID] {
			return c, errors.New("invalid or duplicate peer ID")
		}
		if len(p.Token) < 32 || tokens[p.Token] {
			return c, errors.New("peer tokens must be unique and at least 32 characters")
		}
		ids[p.ID] = true
		tokens[p.Token] = true
	}
	return c, nil
}

func ReadAgent(path string) (Agent, error) {
	var c Agent
	if err := Read(path, &c); err != nil {
		return c, err
	}
	if !ValidID(c.ID) || len(c.Token) < 32 {
		return c, errors.New("invalid agent ID or token")
	}
	if err := ValidURL(c.URL); err != nil {
		return c, err
	}
	if c.IntervalSeconds < 5 || c.IntervalSeconds > 300 {
		return c, errors.New("interval_seconds must be 5–300")
	}
	return c, nil
}

func ValidURL(raw string) error {
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" || (u.Scheme != "http" && u.Scheme != "https") || u.User != nil || u.RawQuery != "" || u.Fragment != "" || (u.Path != "" && u.Path != "/") {
		return errors.New("hub URL must be an http(s) origin without credentials, query or path")
	}
	if u.Port() != "" {
		port, err := strconv.Atoi(u.Port())
		if err != nil || port < 1 || port > 65535 {
			return errors.New("invalid hub port")
		}
	}
	return nil
}

// LockPair serializes CLI pairing transactions across processes.
func LockPair(path string) (func(), error) {
	lockPath := path + ".pair.lock"
	f, err := os.OpenFile(lockPath, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return nil, fmt.Errorf("cannot lock pairing config (if a previous pair crashed, remove %s after confirming no pair process is running): %w", lockPath, err)
	}
	_ = f.Close()
	return func() { _ = os.Remove(lockPath) }, nil
}

// WriteNew never overwrites a credential file.
func WriteNew(path string, value any) error {
	b, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	if err = os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	_, err = f.Write(append(b, '\n'))
	closeErr := f.Close()
	if err != nil {
		return err
	}
	return closeErr
}

// WriteAtomic keeps both tokens and state private on POSIX systems.
func WriteAtomic(path string, value any) error {
	b, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	if err = os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".labhub-*")
	if err != nil {
		return err
	}
	tmp := f.Name()
	defer os.Remove(tmp)
	if _, err = f.Write(append(b, '\n')); err != nil {
		f.Close()
		return err
	}
	if err = f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err = f.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}
