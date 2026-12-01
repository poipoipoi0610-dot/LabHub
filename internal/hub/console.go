package hub

import (
	"net/http"
	"strconv"
	"time"

	"labhub/internal/config"
)

const consoleTicketTTL = time.Minute
const maxConsoleTickets = 64

func (s *Server) issueConsoleTicket(w http.ResponseWriter, r *http.Request) {
	c, err := s.configuration()
	if err != nil {
		failure(w, http.StatusServiceUnavailable, "configuration unavailable")
		return
	}
	if s.demo || !equal(bearer(r), c.ViewerToken) {
		failure(w, http.StatusUnauthorized, "viewer token required")
		return
	}
	ticket, err := config.Token()
	if err != nil {
		failure(w, http.StatusInternalServerError, "unable to create console ticket")
		return
	}
	// Store a digest keyed by the current credential so rotation also revokes
	// pending tickets. Only the short-lived random ticket reaches the browser.
	key := signature(ticket, c.ViewerToken)
	if !s.storeTicket(key) {
		w.Header().Set("Retry-After", strconv.Itoa(int(consoleTicketTTL.Seconds())))
		failure(w, http.StatusTooManyRequests, "too many pending console tickets")
		return
	}
	reply(w, http.StatusOK, map[string]string{"ticket": ticket})
}

func (s *Server) storeTicket(key string) bool {
	s.ticketMu.Lock()
	defer s.ticketMu.Unlock()
	now := s.now()
	for k, expiry := range s.tickets {
		if !now.Before(expiry) {
			delete(s.tickets, k)
		}
	}
	if len(s.tickets) >= maxConsoleTickets {
		return false
	}
	s.tickets[key] = now.Add(consoleTicketTTL)
	return true
}

func (s *Server) redeemConsoleTicket(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Ticket string `json:"ticket"`
	}
	if decode(w, r, &body) != nil {
		failure(w, http.StatusBadRequest, "invalid JSON")
		return
	}
	c, err := s.configuration()
	if err != nil {
		failure(w, http.StatusServiceUnavailable, "configuration unavailable")
		return
	}
	if s.demo || len(body.Ticket) != 64 || !s.consumeTicket(signature(body.Ticket, c.ViewerToken)) {
		failure(w, http.StatusUnauthorized, "invalid or expired console ticket")
		return
	}
	if !s.validSession(r, c.ViewerToken) {
		s.setViewerSession(w, r, c.ViewerToken)
	}
	reply(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) consumeTicket(key string) bool {
	s.ticketMu.Lock()
	defer s.ticketMu.Unlock()
	expiry, ok := s.tickets[key]
	delete(s.tickets, key)
	return ok && s.now().Before(expiry)
}
