package main

import (
	"bytes"
	"errors"
	"log"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestServicesLogTerminalErrorsAndReleaseFile(t *testing.T) {
	dir := t.TempDir()
	original := log.Writer()
	for _, role := range []string{"hub", "agent", "collector"} {
		t.Run(role, func(t *testing.T) {
			args := []string{role, "--log-dir", dir}
			switch role {
			case "hub", "agent":
				args = append(args, "--config", filepath.Join(dir, "missing.json"))
			case "collector":
				args = append(args, "unexpected")
			}
			for attempt := 0; attempt < 2; attempt++ {
				err := run(args)
				if err == nil {
					t.Fatal("expected service startup to fail")
				}
				if log.Writer() != original {
					t.Fatal("service did not restore diagnostic output")
				}
				data, readErr := os.ReadFile(filepath.Join(dir, "labhub-"+role+".log"))
				if readErr != nil || strings.Count(string(data), err.Error()) != attempt+1 {
					t.Fatalf("startup error missing after run %d: %q, %v", attempt+1, data, readErr)
				}
			}
		})
	}
}

type failedLog struct{}

func (failedLog) Write([]byte) (int, error) { return 0, errors.New("disk unavailable") }

func TestLogStorageFailureFallsBackToDiagnosticOutput(t *testing.T) {
	var stderr bytes.Buffer
	w := fallbackWriter{file: failedLog{}, stderr: &stderr}
	n, err := w.Write([]byte("failed to collect\n"))
	if err != nil || n != stderr.Len() || stderr.String() != "failed to collect\n" {
		t.Fatalf("fallback wrote %d bytes, %v: %q", n, err, stderr.String())
	}
}
