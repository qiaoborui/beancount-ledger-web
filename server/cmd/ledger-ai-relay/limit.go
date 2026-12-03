package main

import (
	"net"
	"net/http"
	"strings"
	"sync"
	"time"
)

// freeSessionLimit caps how many distinct device ids one address may open
// free-tier sessions for in an hour, so a script cannot mint allowance by
// inventing ids. A device refreshing its own token does not count, and
// subscribers are never limited. It is per instance and forgets on restart:
// a brake, not an account system.
type freeSessionLimit struct {
	perHour int
	// trustProxy takes the client address from X-Forwarded-For, as behind
	// Cloud Run or another proxy that sets it; otherwise the TCP peer.
	trustProxy bool
	now        func() time.Time

	mu      sync.Mutex
	windows map[string]*sessionWindow
}

type sessionWindow struct {
	start   time.Time
	devices map[string]struct{}
}

func newFreeSessionLimit(perHour int, trustProxy bool, now func() time.Time) *freeSessionLimit {
	return &freeSessionLimit{perHour: perHour, trustProxy: trustProxy, now: now, windows: map[string]*sessionWindow{}}
}

// allow reports whether address may open a session for device now.
func (l *freeSessionLimit) allow(address, device string) bool {
	if l == nil || l.perHour <= 0 {
		return true
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	now := l.now()
	if len(l.windows) > 50_000 {
		for key, window := range l.windows {
			if now.Sub(window.start) >= time.Hour {
				delete(l.windows, key)
			}
		}
	}
	window := l.windows[address]
	if window == nil || now.Sub(window.start) >= time.Hour {
		window = &sessionWindow{start: now, devices: map[string]struct{}{}}
		l.windows[address] = window
	}
	if _, seen := window.devices[device]; seen {
		return true
	}
	if len(window.devices) >= l.perHour {
		return false
	}
	window.devices[device] = struct{}{}
	return true
}

func (l *freeSessionLimit) clientAddress(r *http.Request) string {
	if l != nil && l.trustProxy {
		if forwarded := r.Header.Get("X-Forwarded-For"); forwarded != "" {
			first, _, _ := strings.Cut(forwarded, ",")
			return strings.TrimSpace(first)
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}
