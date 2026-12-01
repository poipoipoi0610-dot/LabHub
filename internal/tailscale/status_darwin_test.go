package tailscale

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

func TestDarwinDiscoveryForcesCLIOnlyForChild(t *testing.T) {
	dir := t.TempDir()
	script := `#!/bin/sh
if [ "$TAILSCALE_BE_CLI" = true ] && [ "$1" = status ] && [ "$2" = --json ]; then
	echo '{"BackendState":"Running","Self":{"ID":"mac","OS":"macOS"}}'
else
	echo 'The Tailscale GUI failed to start'
fi
`
	if err := os.WriteFile(filepath.Join(dir, "tailscale"), []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir)
	t.Setenv("TAILSCALE_BE_CLI", "false")
	devices, err := Discover(context.Background())
	if err != nil || len(devices) != 1 || !devices[0].Self {
		t.Fatalf("headless discovery: %v, %v", devices, err)
	}
	if os.Getenv("TAILSCALE_BE_CLI") != "false" {
		t.Fatal("changed the parent process environment")
	}
}
