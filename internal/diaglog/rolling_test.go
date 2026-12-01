package diaglog

import (
	"bufio"
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
)

func openTestLog(t *testing.T, dir, role string) io.WriteCloser {
	t.Helper()
	w, err := OpenRolling(dir, role)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := w.Close(); err != nil {
			t.Error(err)
		}
	})
	return w
}

func writeTestLog(t *testing.T, w io.Writer, b []byte) {
	t.Helper()
	n, err := w.Write(b)
	if n != len(b) || err != nil {
		t.Fatalf("write %d bytes: n=%d, err=%v", len(b), n, err)
	}
}

func checkLogBytes(t *testing.T, name string, want []byte) {
	t.Helper()
	got, err := os.ReadFile(name)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(want, got) {
		t.Fatalf("%s contents differ; expected %d bytes, got %d", name, len(want), len(got))
	}
}

func TestRollingRetainsCompleteRecordsAndResumes(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "logs")
	w := openTestLog(t, dir, "collector")
	name := filepath.Join(dir, "labhub-collector.log")
	first := bytes.Repeat([]byte{'a'}, FileLimit-2)
	writeTestLog(t, w, first)
	writeTestLog(t, w, []byte("z\n"))
	writeTestLog(t, w, nil)
	if _, err := os.Stat(name + ".1"); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("rotated at exact limit: %v", err)
	}
	for path, perm := range map[string]os.FileMode{dir: 0700, name: 0600, filepath.Join(dir, ".labhub-collector.lock"): 0600} {
		info, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		if runtime.GOOS != "windows" && info.Mode().Perm() != perm {
			t.Fatalf("%s: permissions %v", path, info.Mode().Perm())
		}
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	if n, err := w.Write([]byte("closed")); n != 0 || !errors.Is(err, os.ErrClosed) {
		t.Fatalf("write after close: n=%d err=%v", n, err)
	}
	w = openTestLog(t, dir, "collector")
	short := bytes.Repeat([]byte{'b'}, FileLimit-1)
	writeTestLog(t, w, short)
	checkLogBytes(t, name+".1", append(first, 'z', '\n'))
	// The next UTF-8 record doesn't fit in the remaining byte.
	writeTestLog(t, w, []byte("新记录\n"))
	checkLogBytes(t, name+".1", short)
	checkLogBytes(t, name, []byte("新记录\n"))
}

func TestRollingOversizedWrite(t *testing.T) {
	dir := t.TempDir()
	w := openTestLog(t, dir, "hub")
	name := filepath.Join(dir, "labhub-hub.log")
	payload := append(bytes.Repeat([]byte{'x'}, 2*FileLimit), bytes.Repeat([]byte{'y'}, FileLimit)...)
	payload = append(payload, 'z', '\n')
	writeTestLog(t, w, payload)
	checkLogBytes(t, name+".1", payload[2*FileLimit:3*FileLimit])
	checkLogBytes(t, name, []byte("z\n"))
}

func TestRollingRetriesPartialWriteAfterRotationError(t *testing.T) {
	dir := t.TempDir()
	w := openTestLog(t, dir, "hub")
	name := filepath.Join(dir, "labhub-hub.log")
	// A directory refuses replacement on Unix and Windows, including when
	// tests run as root. The previous contents and byte count must survive.
	if err := os.Mkdir(name+".1", 0700); err != nil {
		t.Fatal(err)
	}
	payload := bytes.Repeat([]byte{'p'}, FileLimit+1)
	n, err := w.Write(payload)
	if err == nil || n != FileLimit {
		t.Fatalf("partial write: n=%d err=%v", n, err)
	}
	checkLogBytes(t, name, payload[:n])
	if err := os.Remove(name + ".1"); err != nil {
		t.Fatal(err)
	}
	writeTestLog(t, w, payload[n:])
	checkLogBytes(t, name+".1", payload[:n])
	checkLogBytes(t, name, payload[n:])
}

func TestRollingRepairsOversizedFilesWithoutChangingOtherFiles(t *testing.T) {
	dir := t.TempDir()
	name := filepath.Join(dir, "labhub-agent.log")
	body := append([]byte("irrelevant prefix"), bytes.Repeat([]byte{'r'}, FileLimit)...)
	for _, file := range []string{name, name + ".1", name + ".2"} {
		if err := os.WriteFile(file, body, 0600); err != nil {
			t.Fatal(err)
		}
	}
	w := openTestLog(t, dir, "agent")
	checkLogBytes(t, name, body[len(body)-FileLimit:])
	checkLogBytes(t, name+".1", body[len(body)-FileLimit:])
	writeTestLog(t, w, []byte("latest\n"))
	checkLogBytes(t, name, []byte("latest\n"))
	checkLogBytes(t, name+".2", body)
}

func TestRollingRejectsUnsafeNamesAndConcurrentWriters(t *testing.T) {
	dir := t.TempDir()
	if _, err := OpenRolling(dir, "../unrelated"); err == nil {
		t.Fatal("accepted invalid role")
	}
	w := openTestLog(t, dir, "hub")
	if second, err := OpenRolling(dir, "hub"); err == nil {
		second.Close()
		t.Fatal("accepted concurrent writer")
	}
	openTestLog(t, dir, "collector")
	const count = 24
	var group sync.WaitGroup
	for i := 0; i < count; i++ {
		group.Add(1)
		go func() {
			defer group.Done()
			_, err := fmt.Fprintf(w, "line %d\n", i)
			if err != nil {
				t.Error(err)
			}
		}()
	}
	group.Wait()
	data, err := os.ReadFile(filepath.Join(dir, "labhub-hub.log"))
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSuffix(string(data), "\n"), "\n")
	got := map[string]bool{}
	for _, line := range lines {
		got[line] = true
	}
	for i := 0; i < count; i++ {
		if !got[fmt.Sprintf("line %d", i)] {
			t.Fatalf("missing or corrupted record %d", i)
		}
	}
}

func TestRollingRefusesSymlink(t *testing.T) {
	dir := t.TempDir()
	other := filepath.Join(dir, "unrelated")
	if err := os.WriteFile(other, []byte("keep"), 0600); err != nil {
		t.Fatal(err)
	}
	name := filepath.Join(dir, "labhub-hub.log")
	if err := os.Symlink(other, name); err != nil {
		t.Skipf("symlinks unavailable: %v", err)
	}
	if w, err := OpenRolling(dir, "hub"); err == nil {
		w.Close()
		t.Fatal("followed symlink")
	}
	checkLogBytes(t, other, []byte("keep"))
	if err := os.Remove(name); err != nil {
		t.Fatal(err)
	}
	openTestLog(t, dir, "hub")
}

func TestRollingLockSurvivesContentionAndReleasesOnProcessDeath(t *testing.T) {
	const childDir = "LABHUB_TEST_ROLLING_LOCK_DIR"
	if dir := os.Getenv(childDir); dir != "" {
		w := openTestLog(t, dir, "hub")
		writeTestLog(t, w, []byte("child\n"))
		fmt.Println("ready")
		_, _ = io.Copy(io.Discard, os.Stdin)
		return
	}
	dir := t.TempDir()
	cmd := exec.CommandContext(t.Context(), os.Args[0], "-test.run=^TestRollingLockSurvivesContentionAndReleasesOnProcessDeath$")
	cmd.Env = append(os.Environ(), childDir+"="+dir)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	defer stdin.Close()
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		if cmd.ProcessState == nil {
			_ = cmd.Process.Kill()
			_ = cmd.Wait()
		}
	}()
	line, err := bufio.NewReader(stdout).ReadString('\n')
	if err != nil || strings.TrimSpace(line) != "ready" {
		t.Fatalf("child didn't acquire lock: %q (%v)", line, err)
	}
	if second, err := OpenRolling(dir, "hub"); err == nil {
		second.Close()
		t.Fatal("second process acquired the lock")
	}
	if err := cmd.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	if err := cmd.Wait(); err == nil {
		t.Fatal("child did not exit abnormally")
	}
	w := openTestLog(t, dir, "hub")
	writeTestLog(t, w, []byte("parent\n"))
	checkLogBytes(t, filepath.Join(dir, "labhub-hub.log"), []byte("child\nparent\n"))
}
