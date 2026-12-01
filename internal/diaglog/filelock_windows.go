package diaglog

import (
	"errors"
	"fmt"
	"io"
	"os"

	"golang.org/x/sys/windows"
)

func tryLockFile(f *os.File) (bool, error) {
	// Locking a byte beyond the data neither extends the file nor denies
	// access to its contents.
	err := windows.LockFileEx(windows.Handle(f.Fd()), windows.LOCKFILE_EXCLUSIVE_LOCK|windows.LOCKFILE_FAIL_IMMEDIATELY, 0, 1, 0, &windows.Overlapped{Offset: FileLimit})
	if errors.Is(err, windows.ERROR_LOCK_VIOLATION) {
		return false, nil
	}
	return err == nil, err
}

func unlockFile(f *os.File) error {
	return windows.UnlockFileEx(windows.Handle(f.Fd()), 0, 1, 0, &windows.Overlapped{Offset: FileLimit})
}

func tryStderrLock(f *os.File) (func(), error) {
	// Append-only redirects need not have the access rights for LockFileEx.
	// The first creator of a per-file kernel object owns this short write.
	// All handles close on process exit, including after an abnormal exit.
	var info windows.ByHandleFileInformation
	if err := windows.GetFileInformationByHandle(windows.Handle(f.Fd()), &info); err != nil {
		return nil, err
	}
	name, err := windows.UTF16PtrFromString(fmt.Sprintf(`Global\LabHub.Stderr.%08x.%08x%08x`, info.VolumeSerialNumber, info.FileIndexHigh, info.FileIndexLow))
	if err != nil {
		return nil, err
	}
	handle, err := windows.CreateEventEx(nil, name, 0, windows.SYNCHRONIZE)
	if errors.Is(err, windows.ERROR_ALREADY_EXISTS) {
		_ = windows.CloseHandle(handle)
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return func() { _ = windows.CloseHandle(handle) }, nil
}

func seekStderrEnd(f *os.File) (int64, error) {
	size, err := f.Seek(0, io.SeekEnd)
	if !errors.Is(err, windows.ERROR_ACCESS_DENIED) {
		return size, err
	}
	// A writable append-only handle cannot reposition; Windows itself forces
	// each write to EOF. Obtain just the size for this kind of redirection.
	info, err := f.Stat()
	if err != nil {
		return 0, err
	}
	return info.Size(), nil
}
