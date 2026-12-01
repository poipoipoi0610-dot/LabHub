package hub

import (
	"encoding/hex"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"
)

const ticketsPath = "/api/console/tickets"
const exchangePath = "/api/console/session"

func newConsoleTicket(t *testing.T, s *Server, viewerToken string) string {
	t.Helper()
	response := request(s, "POST", ticketsPath, viewerToken, nil)
	var body struct {
		Ticket string `json:"ticket"`
	}
	if response.Code != http.StatusOK || json.Unmarshal(response.Body.Bytes(), &body) != nil {
		t.Fatalf("ticket issue status %d", response.Code)
	}
	raw, err := hex.DecodeString(body.Ticket)
	if err != nil || len(raw) != 32 || body.Ticket == viewerToken || response.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("expected an uncached, random 256-bit ticket")
	}
	return body.Ticket
}

func TestConsoleSession(t *testing.T) {
	s, c := fixture(t)
	for _, token := range []string{"", "invalid", c.Peers[0].Token} {
		if r := request(s, "POST", ticketsPath, token, nil); r.Code != http.StatusUnauthorized {
			t.Errorf("non-viewer issued a ticket: %d", r.Code)
		}
	}
	ticket := newConsoleTicket(t, s, c.ViewerToken)
	body := map[string]string{"ticket": ticket}
	exchange := request(s, "POST", exchangePath, "", body)
	cookies := exchange.Result().Cookies()
	if exchange.Code != http.StatusOK || len(cookies) != 1 || !cookies[0].HttpOnly || cookies[0].SameSite != http.SameSiteStrictMode || exchange.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("browser session not established: %d", exchange.Code)
	}
	if r := request(s, "GET", "/api/devices", "", nil, cookies[0]); r.Code != http.StatusOK {
		t.Fatalf("session could not open dashboard: %d", r.Code)
	}
	if r := request(s, "POST", ticketsPath, "", nil, cookies[0]); r.Code != http.StatusUnauthorized {
		t.Error("cookie alone could mint another login ticket")
	}
	if r := request(s, "POST", exchangePath, "", body, cookies[0]); r.Code != http.StatusUnauthorized || len(r.Result().Cookies()) != 0 {
		t.Error("replay accepted or changed existing session")
	}
	body["ticket"] = newConsoleTicket(t, s, c.ViewerToken)
	if r := request(s, "POST", exchangePath, "", body, cookies[0]); r.Code != http.StatusOK || len(r.Result().Cookies()) != 0 {
		t.Error("existing valid browser session should be preserved")
	}
	s.demo = true
	if r := request(s, "POST", ticketsPath, c.ViewerToken, nil); r.Code != http.StatusUnauthorized {
		t.Error("demo server issued a ticket")
	}
}

func TestConsoleTicketInvalidation(t *testing.T) {
	s, c := fixture(t)
	body := map[string]string{"ticket": newConsoleTicket(t, s, c.ViewerToken)}
	now := s.now()
	s.now = func() time.Time { return now.Add(consoleTicketTTL) }
	if r := request(s, "POST", exchangePath, "", body); r.Code != http.StatusUnauthorized {
		t.Fatal("expired ticket accepted")
	}
	body["ticket"] = newConsoleTicket(t, s, c.ViewerToken)
	s.cfg.ViewerToken = strings.Repeat("r", 64)
	if r := request(s, "POST", exchangePath, "", body); r.Code != http.StatusUnauthorized {
		t.Fatal("ticket survived viewer credential rotation")
	}
	body["ticket"] = newConsoleTicket(t, s, s.cfg.ViewerToken)
	restarted, err := New(s.cfg, "", false)
	if err != nil {
		t.Fatal(err)
	}
	if r := request(restarted, "POST", exchangePath, "", body); r.Code != http.StatusUnauthorized {
		t.Fatal("ticket survived hub restart")
	}
}

func TestConsoleTicketBoundAndRace(t *testing.T) {
	s, c := fixture(t)
	for i := 0; i < maxConsoleTickets; i++ {
		newConsoleTicket(t, s, c.ViewerToken)
	}
	if r := request(s, "POST", ticketsPath, c.ViewerToken, nil); r.Code != http.StatusTooManyRequests {
		t.Fatal("pending ticket limit not enforced")
	}
	now := s.now()
	s.now = func() time.Time { return now.Add(consoleTicketTTL) }
	body := map[string]string{"ticket": newConsoleTicket(t, s, c.ViewerToken)}
	const clients = 12
	start := make(chan struct{})
	results := make(chan int, clients)
	for i := 0; i < clients; i++ {
		go func() {
			<-start
			results <- request(s, "POST", exchangePath, "", body).Code
		}()
	}
	close(start)
	winners := 0
	for i := 0; i < clients; i++ {
		switch result := <-results; result {
		case http.StatusOK:
			winners++
		case http.StatusUnauthorized:
		default:
			t.Fatalf("unexpected exchange response %d", result)
		}
	}
	if winners != 1 || len(s.tickets) != 0 {
		t.Fatalf("%d exchanges succeeded, %d entries remain", winners, len(s.tickets))
	}
}
