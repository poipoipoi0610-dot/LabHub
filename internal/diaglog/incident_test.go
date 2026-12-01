package diaglog

import (
	"bytes"
	"errors"
	"log"
	"strings"
	"testing"
	"time"
)

func TestIncident(t *testing.T) {
	var output bytes.Buffer
	writer, flags := log.Writer(), log.Flags()
	log.SetOutput(&output)
	log.SetFlags(0)
	t.Cleanup(func() {
		log.SetOutput(writer)
		log.SetFlags(flags)
	})
	var sampling, delivery Incident
	start := time.Unix(100, 0)
	for _, step := range []struct {
		incident *Incident
		time     time.Duration
		source   string
		err      string
		want     string
	}{
		{&sampling, 0, "sample", "", ""},
		{&sampling, 0, "sample", "disk error 1", "sample: disk error 1"},
		{&sampling, time.Second, "sample", "disk error 2", ""},
		{&delivery, time.Second, "report", "timeout", "report: timeout"},
		{&sampling, reminderInterval - time.Nanosecond, "sample", "disk error 3", ""},
		{&sampling, reminderInterval, "sample", "disk error 4", "sample: disk error 4 (repeats since last log: 3)"},
		{&sampling, reminderInterval + time.Second, "sample", "disk error 5", ""},
		{&sampling, 2 * reminderInterval, "sample", "", "sample recovered (repeats since last log: 1)"},
		{&sampling, 2 * reminderInterval, "sample", "", ""},
		{&sampling, 2 * reminderInterval, "sample", "disk error 6", "sample: disk error 6"},
		{&delivery, 2 * reminderInterval, "report", "", "report recovered (repeats since last log: 0)"},
	} {
		var err error
		if step.err != "" {
			err = errors.New(step.err)
		}
		output.Reset()
		step.incident.observe(start.Add(step.time), step.source, err)
		got := strings.TrimSuffix(output.String(), "\n")
		if got != step.want {
			t.Errorf("observe(%s, %v) at %s logged %q; want %q", step.source, err, step.time, got, step.want)
		}
	}
}
