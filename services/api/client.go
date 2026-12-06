package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"net"
	"net/http"
	"net/netip"
	"slices"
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
	proxySecret  []byte
	trustedHops  int
	trustedPeers []netip.Prefix
	now          func() time.Time
}

func (c *clientAddress) configurePeers(value string) error {
	if c.trustedHops == 0 && value == "" {
		return nil
	}
	if c.trustedHops == 0 || value == "" {
		return errors.New("configure trusted proxy hops and peer CIDRs together")
	}
	for _, item := range strings.Split(value, ",") {
		prefix, err := netip.ParsePrefix(strings.TrimSpace(item))
		if err != nil || prefix.Bits() == 0 {
			return errors.New("invalid trusted proxy CIDR")
		}
		c.trustedPeers = append(c.trustedPeers, prefix)
	}
	return nil
}

func (c clientAddress) trusted(addr netip.Addr) bool {
	return slices.ContainsFunc(c.trustedPeers, func(prefix netip.Prefix) bool { return prefix.Contains(addr.Unmap()) })
}

func proxyProof(secret []byte, ip, timestamp string) string {
	mac := hmac.New(sha256.New, secret)
	mac.Write([]byte(ip + "\n" + timestamp))
	return hex.EncodeToString(mac.Sum(nil))
}

// limitKey groups IPv6 addresses by their /64, the block one subscriber typically controls.
func limitKey(ip string) string {
	addr, err := netip.ParseAddr(ip)
	if err != nil || !addr.Is6() || addr.Is4In6() {
		return ip
	}
	prefix, _ := addr.Prefix(64)
	return prefix.String()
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
	peer, _ := netip.ParseAddrPort(r.RemoteAddr)
	if c.trustedHops > 0 && c.trusted(peer.Addr()) {
		var hops []string
		for _, value := range r.Header.Values("X-Forwarded-For") {
			for _, part := range strings.Split(value, ",") {
				hops = append(hops, strings.TrimSpace(part))
			}
		}
		if len(hops) >= c.trustedHops {
			chain := hops[len(hops)-c.trustedHops:]
			for i := len(chain) - 1; i >= 0; i-- {
				addr, err := netip.ParseAddr(chain[i])
				if err != nil {
					break
				}
				if i == 0 {
					return addr.Unmap().String()
				}
				if !c.trusted(addr) {
					break
				}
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
	swept    time.Time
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
	if len(l.buckets) > 50_000 && now.Sub(l.swept) > time.Minute {
		// Bound memory under a spray of distinct keys: drop refilled buckets at most once a minute,
		// and if that is not enough, start over (limits briefly reset rather than memory growing).
		l.swept = now
		for k, b := range l.buckets {
			if now.Sub(b.seen).Seconds()*l.refill+b.tokens >= l.capacity {
				delete(l.buckets, k)
			}
		}
		if len(l.buckets) > 100_000 {
			clear(l.buckets)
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
