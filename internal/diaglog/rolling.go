package diaglog

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sync"
)

// FileLimit is the maximum size of each current or previous log file.
const FileLimit = 1 << 20

type rollingWriter struct {
	mu     sync.Mutex
	path   string
	lock   *os.File
	active *os.File
	size   int64
}

// OpenRolling appends to the log for one role. A second writer for the same
// role and directory is rejected. The OS releases the lock on process exit.
func OpenRolling(dir, role string) (io.WriteCloser, error) {
	switch role {
	case "hub", "collector", "agent":
	default:
		return nil, fmt.Errorf("invalid diagnostic log role %q", role)
	}
	if dir == "" {
		return nil, errors.New("diagnostic log directory is empty")
	}
	dir, err := filepath.Abs(dir)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	base := "labhub-" + role
	lock, err := openPrivateFile(filepath.Join(dir, "."+base+".lock"))
	if err != nil {
		return nil, err
	}
	ok, err := tryLockFile(lock)
	if err != nil || !ok {
		lock.Close()
		if err != nil {
			return nil, err
		}
		return nil, fmt.Errorf("diagnostic log for %s already has a writer", role)
	}
	w := &rollingWriter{path: filepath.Join(dir, base+".log"), lock: lock}
	// Older runs or external tools may have left an oversized log. Repair
	// only the two exact filenames, before accepting any new data.
	for _, path := range []string{w.path + ".1", w.path} {
		if err := limitExisting(path); err != nil {
			w.Close()
			return nil, err
		}
	}
	if err := w.openActive(); err != nil {
		w.Close()
		return nil, err
	}
	return w, nil
}

// Always leave the lock file in place: removing it can let two processes lock
// two different inodes under the same name.
func (w *rollingWriter) Close() error {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.lock == nil {
		return nil
	}
	var activeErr error
	if w.active != nil {
		activeErr = w.active.Close()
		w.active = nil
	}
	err := errors.Join(activeErr, unlockFile(w.lock), w.lock.Close())
	w.lock = nil
	return err
}

func openPrivateFile(path string) (*os.File, error) {
	if info, err := os.Lstat(path); err == nil {
		if !info.Mode().IsRegular() {
			return nil, fmt.Errorf("diagnostic log path is not a regular file: %s", path)
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR|os.O_APPEND, 0600)
	if err != nil {
		return nil, err
	}
	// Check the opened file before changing permissions or writing through it.
	info, err := f.Stat()
	if err == nil {
		var named os.FileInfo
		named, err = os.Lstat(path)
		if err == nil && (!named.Mode().IsRegular() || !os.SameFile(named, info)) {
			err = fmt.Errorf("diagnostic log path changed while opening: %s", path)
		}
	}
	if err == nil && info.Mode().Perm() != 0600 {
		err = f.Chmod(0600)
	}
	if err != nil {
		f.Close()
		return nil, err
	}
	return f, nil
}

func limitExisting(path string) error {
	info, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() {
		return fmt.Errorf("diagnostic log path is not a regular file: %s", path)
	}
	if info.Size() <= FileLimit && info.Mode().Perm() == 0600 {
		return nil
	}
	f, err := openPrivateFile(path)
	if err != nil {
		return err
	}
	if info.Size() <= FileLimit {
		return f.Close()
	}
	// Write the tail to a sibling before replacing the original. A failed
	// copy or rename leaves the previous contents intact.
	tmp, err := os.CreateTemp(filepath.Dir(path), "."+filepath.Base(path)+"-")
	if err != nil {
		f.Close()
		return err
	}
	defer os.Remove(tmp.Name())
	_, copyErr := io.CopyN(tmp, io.NewSectionReader(f, info.Size()-FileLimit, FileLimit), FileLimit)
	if err = errors.Join(copyErr, tmp.Close(), f.Close()); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

func (w *rollingWriter) openActive() error {
	f, err := openPrivateFile(w.path)
	if err != nil {
		return err
	}
	info, err := f.Stat()
	if err != nil {
		f.Close()
		return err
	}
	w.active, w.size = f, info.Size()
	return nil
}

func (w *rollingWriter) rotate() error {
	// Close before rename on Windows. On failure, the next Write reopens the
	// current path and uses its actual size, regardless of which step failed.
	err := w.active.Close()
	w.active = nil
	if err != nil {
		return err
	}
	if err := os.Rename(w.path, w.path+".1"); err != nil {
		return err
	}
	return w.openActive()
}

func (w *rollingWriter) Write(p []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.lock == nil {
		return 0, os.ErrClosed
	}
	n := 0
	for len(p) > 0 {
		if w.active == nil {
			if err := w.openActive(); err != nil {
				return n, err
			}
		}
		// Keep ordinary log records together. An oversized record starts on
		// a fresh file and spans as many bounded files as it needs.
		if w.size > 0 && int64(len(p)) > FileLimit-w.size {
			if err := w.rotate(); err != nil {
				return n, err
			}
		}
		chunk := p[:min(int64(len(p)), FileLimit-w.size)]
		written, err := w.active.Write(chunk)
		n += written
		w.size += int64(written)
		if err != nil {
			return n, err
		}
		if written != len(chunk) {
			return n, io.ErrShortWrite
		}
		p = p[written:]
	}
	return n, nil
}
