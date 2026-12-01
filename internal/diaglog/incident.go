package diaglog

import (
	"log"
	"sync"
	"time"
)

const reminderInterval = 15 * time.Minute

// Incident tracks failures from one operation. Its zero value is ready to use.
type Incident struct {
	mu      sync.Mutex
	last    time.Time
	repeats uint64
}

// Observe records the result of an attempted operation. Pass nil on success.
func (i *Incident) Observe(source string, err error) {
	i.observe(time.Now(), source, err)
}

func (i *Incident) observe(now time.Time, source string, err error) {
	i.mu.Lock()
	defer i.mu.Unlock()
	if err == nil {
		if !i.last.IsZero() {
			log.Printf("%s recovered (repeats since last log: %d)", source, i.repeats)
			i.last = time.Time{}
			i.repeats = 0
		}
		return
	}
	if i.last.IsZero() {
		log.Printf("%s: %v", source, err)
	} else {
		i.repeats++
		if now.Sub(i.last) < reminderInterval {
			return
		}
		log.Printf("%s: %v (repeats since last log: %d)", source, err, i.repeats)
	}
	i.last = now
	i.repeats = 0
}
