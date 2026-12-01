package diaglog

import (
	"bytes"
	"context"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func writeDiagnostic(t *testing.T, w io.Writer, line string) {
	t.Helper()
	if n, err := io.WriteString(w, line); n != len(line) || err != nil {
		t.Fatalf("write accepted %d of %d bytes: %v", n, len(line), err)
	}
}

func readDiagnostic(t *testing.T, path string) []byte {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func openDiagnostic(t *testing.T, path string, flags int) *os.File {
	t.Helper()
	f, err := os.OpenFile(path, flags, 0600)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = f.Close() })
	return f
}

func TestBoundedStderrPreservesAndResumes(t *testing.T) {
	path := filepath.Join(t.TempDir(), "manual.log")
	f := openDiagnostic(t, path, os.O_CREATE|os.O_RDWR)
	writeDiagnostic(t, f, "already here\n")
	w := BoundedStderr(f)
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		t.Fatal(err)
	}
	writeDiagnostic(t, w, "one\n")
	reopened := BoundedStderr(openDiagnostic(t, path, os.O_WRONLY|os.O_APPEND))
	writeDiagnostic(t, reopened, "two\n")
	writeDiagnostic(t, reopened, strings.Repeat("x", 2*FileLimit))
	full := readDiagnostic(t, path)
	if len(full) != FileLimit || !bytes.HasPrefix(full, []byte("already here\none\ntwo\n")) || !bytes.HasSuffix(full, []byte(limitNotice)) || bytes.Count(full, []byte(limitNotice)) != 1 {
		t.Fatal("cap, preserved content or final notice is incorrect")
	}
	writeDiagnostic(t, reopened, "ignored after cap\n")
	writeDiagnostic(t, BoundedStderr(f), "ignored on restart\n")
	if !bytes.Equal(full, readDiagnostic(t, path)) {
		t.Fatal("later writes changed a full file")
	}
	if err := os.Truncate(path, 0); err != nil {
		t.Fatal(err)
	}
	writeDiagnostic(t, w, "resumed\n")
	if string(readDiagnostic(t, path)) != "resumed\n" {
		t.Fatal("stderr did not restart at the actual EOF after external truncation")
	}
}

func TestBoundedStderrAlreadyFull(t *testing.T) {
	path := filepath.Join(t.TempDir(), "existing.log")
	content := strings.Repeat("prior data\n", FileLimit/10+10)
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
	f := openDiagnostic(t, path, os.O_WRONLY)
	writeDiagnostic(t, BoundedStderr(f), "too late\n")
	if offset, err := f.Seek(0, io.SeekCurrent); err != nil || offset != 0 {
		t.Fatalf("oversized file's existing offset changed: %v, %v", offset, err)
	}
	if string(readDiagnostic(t, path)) != content {
		t.Fatal("oversized manual redirect was modified")
	}
}

func TestBoundedStderrLeavesNonFilesAlone(t *testing.T) {
	in, out, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer in.Close()
	defer out.Close()
	if BoundedStderr(out) != out {
		t.Fatal("pipe output was wrapped")
	}
	f := openDiagnostic(t, os.DevNull, os.O_WRONLY)
	if BoundedStderr(f) != f {
		t.Fatal("character device output was wrapped")
	}
}

func TestBoundedStderrConcurrentWriters(t *testing.T) {
	path := filepath.Join(t.TempDir(), "shared.log")
	var writers []io.Writer
	for i := 0; i < 8; i++ {
		writers = append(writers, BoundedStderr(openDiagnostic(t, path, os.O_CREATE|os.O_WRONLY|os.O_APPEND)))
	}
	start := make(chan struct{})
	var group sync.WaitGroup
	line := strings.Repeat("x", 4096)
	for _, w := range writers {
		group.Add(1)
		go func() {
			defer group.Done()
			<-start
			for i := 0; i < 1000; i++ {
				if n, err := io.WriteString(w, line); err != nil || n != len(line) {
					t.Errorf("write %d: %v", n, err)
					return
				}
			}
		}()
	}
	close(start)
	group.Wait()
	// Contention can drop records; fill whatever remains after the race.
	writeDiagnostic(t, writers[0], strings.Repeat("z", FileLimit))
	content := readDiagnostic(t, path)
	if len(content) != FileLimit || bytes.Count(content, []byte(limitNotice)) != 1 {
		t.Fatal("concurrent wrappers did not enforce one cap")
	}
}

const stderrChildFlag = "LABHUB_TEST_INHERITED_STDERR"

func TestInheritedStderrWrite(t *testing.T) {
	if os.Getenv(stderrChildFlag) == "1" {
		writeDiagnostic(t, BoundedStderr(os.Stderr), "child\n")
		return
	}
	path := filepath.Join(t.TempDir(), "inherited.log")
	f := openDiagnostic(t, path, os.O_CREATE|os.O_APPEND|os.O_WRONLY)
	runChild := func() {
		t.Helper()
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestInheritedStderrWrite$")
		cmd.Env = append(os.Environ(), stderrChildFlag+"=1")
		cmd.Stderr = f
		if out, err := cmd.Output(); err != nil {
			t.Fatalf("child write: %v %s", err, out)
		}
	}
	func() {
		unlock, err := tryStderrLock(f)
		if err != nil || unlock == nil {
			t.Fatalf("lock redirected stderr: %v", err)
		}
		defer unlock()
		runChild() // The inherited open file description is the parent's.
		if len(readDiagnostic(t, path)) != 0 {
			t.Fatal("child wrote through the parent's locked stderr")
		}
	}()
	runChild()
	if string(readDiagnostic(t, path)) != "child\n" {
		t.Fatal("child did not resume after the parent released the lock")
	}
	writeDiagnostic(t, BoundedStderr(f), strings.Repeat("x", FileLimit))
	before := readDiagnostic(t, path)
	runChild()
	if len(before) != FileLimit || !bytes.Equal(before, readDiagnostic(t, path)) {
		t.Fatal("new process failed to honor the existing file limit")
	}
}
