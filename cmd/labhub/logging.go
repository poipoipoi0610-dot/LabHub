package main

import (
	"errors"
	"flag"
	"io"
	"log"

	"labhub/internal/diaglog"
)

func commandFlags(name string) *flag.FlagSet {
	flags := flag.NewFlagSet(name, flag.ContinueOnError)
	flags.SetOutput(log.Writer())
	return flags
}

type serviceFlags struct {
	*flag.FlagSet
	logDir string
}

func newServiceFlags(name string) *serviceFlags {
	f := &serviceFlags{FlagSet: commandFlags(name)}
	f.StringVar(&f.logDir, "log-dir", "", "directory for rotating diagnostics (two 1 MiB files per service)")
	return f
}

func (f *serviceFlags) run(args []string, start func() error) (err error) {
	if err := f.Parse(args); err != nil {
		return err
	}
	if f.logDir == "" {
		return start()
	}
	file, err := diaglog.OpenRolling(f.logDir, f.Name())
	if err != nil {
		return err
	}
	stderr := log.Writer()
	log.SetOutput(fallbackWriter{file: file, stderr: stderr})
	defer func() {
		if err != nil {
			log.Print(err)
		}
		log.SetOutput(stderr)
		err = errors.Join(err, file.Close())
	}()
	return start()
}

// Keep diagnostics visible if storage becomes unavailable after startup.
type fallbackWriter struct {
	file   io.Writer
	stderr io.Writer
}

func (w fallbackWriter) Write(p []byte) (int, error) {
	if n, err := w.file.Write(p); err == nil {
		return n, nil
	}
	return w.stderr.Write(p)
}
