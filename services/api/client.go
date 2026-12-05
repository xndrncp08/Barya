package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"net"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"time"
)

// clientAddress identifies the end user's IP for rate limiting. It trusts, in order:
//  1. an IP the web proxy signed with the shared proxy secret within the last minute;
//  2. the address the configured number of trusted reverse proxies appended to X-Forwarded-For;
//  3. the TCP peer.
//
// A client-supplied X-Forwarded-For is never trusted on its own.
type clientAddress struct {
	proxySecret []byte
	trustedHops int
	now         func() time.Time
}

func proxyProof(secret []byte, ip, timestamp string) string {
	mac := hmac.New(sha256.New, secret)
	mac.Write([]byte(ip + "\n" + timestamp))
	return hex.EncodeToString(mac.Sum(nil))
}

func (c clientAddress) of(r *http.Request) string {
	if len(c.proxySecret) > 0 {
		ip, stamp, proof := r.Header.Get("X-Barya-Client-IP"), r.Header.Get("X-Barya-Client-Time"), r.Header.Get("X-Barya-Client-Proof")
		seconds, err := strconv.ParseInt(stamp, 10, 64)
		age := c.now().Unix() - seconds
		if _, parseErr := netip.ParseAddr(ip); err == nil && parseErr == nil && age >= -5 && age <= 60 &&
			hmac.Equal([]byte(proof), []byte(proxyProof(c.proxySecret, ip, stamp))) {
			return ip
		}
	}
	if c.trustedHops > 0 {
		var hops []string
		for _, value := range r.Header.Values("X-Forwarded-For") {
			for _, part := range strings.Split(value, ",") {
				hops = append(hops, strings.TrimSpace(part))
			}
		}
		if len(hops) >= c.trustedHops {
			if addr, err := netip.ParseAddr(hops[len(hops)-c.trustedHops]); err == nil {
				return addr.String()
			}
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

// limiter is a token bucket per key. Buckets live in memory, so limits apply per API instance.
type limiter struct {
	mu       sync.Mutex
	capacity float64
	refill   float64 // tokens per second
	buckets  map[string]*bucket
	now      func() time.Time
}

type bucket struct {
	tokens float64
	seen   time.Time
}

func newLimiter(capacity int, per time.Duration, now func() time.Time) *limiter {
	return &limiter{capacity: float64(capacity), refill: float64(capacity) / per.Seconds(), buckets: map[string]*bucket{}, now: now}
}

func (l *limiter) allow(key string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := l.now()
	if len(l.buckets) > 50_000 {
		// Bound memory under a spray of distinct keys; full buckets carry no state worth keeping.
		for k, b := range l.buckets {
			if now.Sub(b.seen).Seconds()*l.refill+b.tokens >= l.capacity {
				delete(l.buckets, k)
			}
		}
	}
	b, ok := l.buckets[key]
	if !ok {
		b = &bucket{tokens: l.capacity, seen: now}
		l.buckets[key] = b
	}
	b.tokens = min(l.capacity, b.tokens+now.Sub(b.seen).Seconds()*l.refill)
	b.seen = now
	if b.tokens < 1 {
		return false
	}
	b.tokens--
	return true
}
