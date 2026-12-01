package diaglog

import (
	"io"
	"os"
	"sync"
)

const limitNotice = "\n[LabHub] stderr has reached the 1 MiB file limit. Clear the file to resume logging.\n"

// Unix record locks belong to the process. Serialize independent wrappers of
// the same process too, without queuing collectors behind a slow log write.
var stderrWrite sync.Mutex

type boundedStderr struct {
	file *os.File
}

// BoundedStderr leaves pipes and terminals alone. For a direct redirection it
// appends at EOF and derives the remaining budget from the actual file length.
func BoundedStderr(f *os.File) io.Writer {
	if f == nil {
		return io.Discard
	}
	info, err := f.Stat()
	if err != nil {
		return io.Discard
	}
	if !info.Mode().IsRegular() {
		return f
	}
	return boundedStderr{file: f}
}

func (w boundedStderr) Write(p []byte) (int, error) {
	if len(p) == 0 || !stderrWrite.TryLock() {
		return len(p), nil
	}
	defer stderrWrite.Unlock()
	// Most writes to a saturated redirect stop here without locking the
	// file or altering the seek position of an inherited descriptor.
	info, err := w.file.Stat()
	if err != nil {
		return 0, err
	}
	if info.Size() > FileLimit-int64(len(limitNotice)) {
		return len(p), nil
	}
	unlock, err := tryStderrLock(w.file)
	if err != nil {
		return 0, err
	}
	if unlock == nil {
		return len(p), nil // Another process is writing to this file.
	}
	defer unlock()

	size, err := seekStderrEnd(w.file)
	if err != nil {
		return 0, err
	}
	room := FileLimit - size
	if room < int64(len(limitNotice)) {
		// Also preserves a pre-existing file already too large for the notice.
		return len(p), nil
	}
	budget := room - int64(len(limitNotice))
	if int64(len(p)) <= budget {
		return w.file.Write(p)
	}
	// Fill the remaining budget once. The final size suppresses duplicate
	// notices on later writes, even after a process restart.
	n, err := w.file.Write(p[:budget])
	if err != nil {
		return n, err
	}
	if _, err = io.WriteString(w.file, limitNotice); err != nil {
		return n, err
	}
	return len(p), nil
}
