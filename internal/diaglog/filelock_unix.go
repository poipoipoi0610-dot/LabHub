//go:build darwin || linux || freebsd || netbsd || openbsd || dragonfly

package diaglog

import (
	"errors"
	"io"
	"os"

	"golang.org/x/sys/unix"
)

// Rolling logs open a separate lock file for each handle. flock also excludes
// a second open of that file by the same process.
func tryLockFile(f *os.File) (bool, error) {
	err := unix.Flock(int(f.Fd()), unix.LOCK_EX|unix.LOCK_NB)
	if errors.Is(err, unix.EWOULDBLOCK) {
		return false, nil
	}
	return err == nil, err
}

func unlockFile(f *os.File) error {
	return unix.Flock(int(f.Fd()), unix.LOCK_UN)
}

func tryStderrLock(f *os.File) (func(), error) {
	// A shell can pass the same open file description to multiple children.
	// POSIX record locks distinguish their PIDs even for an inherited fd.
	region := unix.Flock_t{Type: unix.F_WRLCK, Whence: io.SeekStart, Start: FileLimit, Len: 1}
	err := unix.FcntlFlock(f.Fd(), unix.F_SETLK, &region)
	if errors.Is(err, unix.EAGAIN) || errors.Is(err, unix.EACCES) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return func() {
		region.Type = unix.F_UNLCK
		_ = unix.FcntlFlock(f.Fd(), unix.F_SETLK, &region)
	}, nil
}

func seekStderrEnd(f *os.File) (int64, error) {
	return f.Seek(0, io.SeekEnd)
}
