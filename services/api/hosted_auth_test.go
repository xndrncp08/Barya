package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func signES256(t *testing.T, key *ecdsa.PrivateKey, kid string, claims map[string]any) string {
	t.Helper()
	header, _ := json.Marshal(map[string]string{"alg": "ES256", "kid": kid, "typ": "JWT"})
	payload, _ := json.Marshal(claims)
	signing := base64.RawURLEncoding.EncodeToString(header) + "." + base64.RawURLEncoding.EncodeToString(payload)
	digest := sha256.Sum256([]byte(signing))
	r, s, err := ecdsa.Sign(rand.Reader, key, digest[:])
	if err != nil {
		t.Fatal(err)
	}
	signature := make([]byte, 64)
	r.FillBytes(signature[:32])
	s.FillBytes(signature[32:])
	return signing + "." + base64.RawURLEncoding.EncodeToString(signature)
}

func TestLocalTokenVerification(t *testing.T) {
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	other, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	var fetches atomic.Int32
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/auth/v1/.well-known/jwks.json" {
			t.Errorf("unexpected upstream call %s", r.URL.Path)
			w.WriteHeader(http.StatusTeapot)
			return
		}
		fetches.Add(1)
		x, y := base64.RawURLEncoding.EncodeToString(key.X.FillBytes(make([]byte, 32))), base64.RawURLEncoding.EncodeToString(key.Y.FillBytes(make([]byte, 32)))
		fmt.Fprintf(w, `{"keys":[{"kid":"current","kty":"EC","crv":"P-256","alg":"ES256","x":%q,"y":%q}]}`, x, y)
	}))
	defer remote.Close()
	auth, _ := newAuthenticator(remote.URL, "sb_publishable_test", "")
	auth, err := auth.hosting("", "", 0, true)
	if err != nil {
		t.Fatal(err)
	}
	// Hosted deployments read factors from the database, so verification makes no provider call.
	auth.factorCheck = func(context.Context, string) (bool, error) { return false, nil }
	now := time.Now().Unix()
	claims := func(change func(map[string]any)) map[string]any {
		c := map[string]any{"sub": testID(5), "iss": remote.URL + "/auth/v1", "aud": "authenticated", "role": "authenticated",
			"exp": now + 600, "email": "synthetic@example.test"}
		if change != nil {
			change(c)
		}
		return c
	}
	valid := signES256(t, key, "current", claims(nil))
	var wait sync.WaitGroup
	for range 50 {
		wait.Add(1)
		go func() {
			defer wait.Done()
			if identity, err := auth.authenticate(context.Background(), "Bearer "+valid); err != nil || identity.ID != testID(5) {
				t.Errorf("valid token rejected: %v", err)
			}
		}()
	}
	wait.Wait()
	if fetches.Load() != 1 {
		t.Fatalf("50 concurrent requests fetched signing keys %d times", fetches.Load())
	}
	for name, token := range map[string]string{
		"expired":     signES256(t, key, "current", claims(func(c map[string]any) { c["exp"] = now - 120 })),
		"issuer":      signES256(t, key, "current", claims(func(c map[string]any) { c["iss"] = "https://elsewhere.example/auth/v1" })),
		"audience":    signES256(t, key, "current", claims(func(c map[string]any) { c["aud"] = "service" })),
		"role":        signES256(t, key, "current", claims(func(c map[string]any) { c["role"] = "service_role" })),
		"anonymous":   signES256(t, key, "current", claims(func(c map[string]any) { c["is_anonymous"] = true })),
		"other key":   signES256(t, other, "current", claims(nil)),
		"unknown kid": signES256(t, key, "rotated-away", claims(nil)),
		"alg none":    base64.RawURLEncoding.EncodeToString([]byte(`{"alg":"none","kid":"current"}`)) + "." + strings.Split(valid, ".")[1] + ".",
	} {
		if _, err := auth.authenticate(context.Background(), "Bearer "+token); !errors.Is(err, errUnauthorized) {
			t.Errorf("%s token: %v", name, err)
		}
	}
	// Unknown key IDs cannot force fetches within 30 seconds; afterwards one refreshes the set.
	if fetches.Load() != 1 {
		t.Fatalf("signing keys fetched %d times", fetches.Load())
	}
	later := time.Now().Add(31 * time.Second)
	auth.keys.now = func() time.Time { return later }
	if _, err := auth.authenticate(context.Background(), "Bearer "+signES256(t, key, "rotated-away", claims(nil))); !errors.Is(err, errUnauthorized) || fetches.Load() != 2 {
		t.Fatalf("refresh after the throttle: %v, %d fetches", err, fetches.Load())
	}
}

func TestSessionsForwardEachClientAndLimitAbuse(t *testing.T) {
	var mu sync.Mutex
	forwarded := map[string]int{}
	var calls atomic.Int32
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		if r.Header.Get("apikey") != "sb_secret_test-key" {
			t.Errorf("token grant without the secret key: %q", r.Header.Get("apikey"))
		}
		mu.Lock()
		forwarded[r.Header.Get("Sb-Forwarded-For")]++
		mu.Unlock()
		fmt.Fprintf(w, `{"access_token":"a","refresh_token":"r","expires_in":3600,"user":{"id":%q}}`, testID(7))
	}))
	defer remote.Close()
	auth, _ := newAuthenticator(remote.URL, "sb_publishable_test", "")
	auth, err := auth.hosting("sb_secret_test-key", strings.Repeat("p", 32), 0, false)
	if err != nil {
		t.Fatal(err)
	}
	h := server{auth: auth}.handler()
	signIn := func(email, ip string, spoof string) int {
		r := httptest.NewRequest(http.MethodPost, "/v1/session", strings.NewReader(fmt.Sprintf(`{"email":%q,"password":"synthetic"}`, email)))
		r.Header.Set("Content-Type", "application/json")
		r.RemoteAddr = net.JoinHostPort(ip, "51000")
		if spoof != "" {
			r.Header.Set("X-Forwarded-For", spoof)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w.Code
	}

	// Twenty simultaneous sign-ins from one address: ten pass the per-IP bucket.
	var allowed atomic.Int32
	var wait sync.WaitGroup
	for i := range 20 {
		wait.Add(1)
		go func() {
			defer wait.Done()
			if signIn(fmt.Sprintf("person%d@example.test", i), "203.0.113.9", "") == http.StatusOK {
				allowed.Add(1)
			}
		}()
	}
	wait.Wait()
	if allowed.Load() != 10 || forwarded["203.0.113.9"] != 10 {
		t.Fatalf("allowed %d, forwarded %v", allowed.Load(), forwarded)
	}
	// A spoofed X-Forwarded-For neither escapes the limit nor reaches Supabase.
	if code := signIn("spoof@example.test", "203.0.113.9", "198.51.100.1"); code != http.StatusTooManyRequests || forwarded["198.51.100.1"] != 0 {
		t.Fatalf("spoofed header: %d %v", code, forwarded)
	}
	// A stranger guessing one account cannot lock its owner out from the owner's own address.
	attacker := []int{}
	for range 6 {
		attacker = append(attacker, signIn("victim@example.test", "198.51.100.7", ""))
	}
	if attacker[4] != http.StatusOK || attacker[5] != http.StatusTooManyRequests || signIn("victim@example.test", "192.0.2.200", "") != http.StatusOK {
		t.Fatalf("lockout resistance %v", attacker)
	}
	// Guessing spread across many addresses still meets a per-email ceiling of 30 attempts.
	spread := []int{}
	for i := range 32 {
		spread = append(spread, signIn("target@example.test", fmt.Sprintf("198.18.%d.%d", i/200, 10+i%200), ""))
	}
	if spread[29] != http.StatusOK || spread[30] != http.StatusTooManyRequests {
		t.Fatalf("per-email ceiling %v", spread)
	}
	// One IPv6 /64 is one client for limiting purposes.
	v6 := []int{}
	for i := range 11 {
		v6 = append(v6, signIn(fmt.Sprintf("v6-%d@example.test", i), fmt.Sprintf("2001:db8:1:2::%x", i+1), ""))
	}
	if v6[9] != http.StatusOK || v6[10] != http.StatusTooManyRequests {
		t.Fatalf("IPv6 /64 grouping %v", v6)
	}

	// The web proxy's signed client address is honoured only with a valid, fresh proof.
	proxied := func(ip string, age time.Duration, secret string) string {
		r := httptest.NewRequest(http.MethodPost, "/v1/session", strings.NewReader(`{"refreshToken":"r"}`))
		r.RemoteAddr = "10.0.0.2:443"
		stamp := strconv.FormatInt(time.Now().Add(-age).Unix(), 10)
		r.Header.Set("X-Barya-Client-IP", ip)
		r.Header.Set("X-Barya-Client-Time", stamp)
		r.Header.Set("X-Barya-Client-Proof", proxyProof([]byte(secret), ip, stamp))
		return auth.address.of(r)
	}
	if got := proxied("192.0.2.44", 0, strings.Repeat("p", 32)); got != "192.0.2.44" {
		t.Fatalf("signed address %s", got)
	}
	if got := proxied("192.0.2.44", 0, strings.Repeat("x", 32)); got != "10.0.0.2" {
		t.Fatalf("forged proof accepted: %s", got)
	}
	if got := proxied("192.0.2.44", 5*time.Minute, strings.Repeat("p", 32)); got != "10.0.0.2" {
		t.Fatalf("replayed proof accepted: %s", got)
	}
	// Behind one trusted reverse proxy, the address it appended is used.
	hop := clientAddress{trustedHops: 1, now: time.Now}
	r := httptest.NewRequest(http.MethodGet, "/", nil)
	if err := hop.configurePeers("192.0.2.0/24"); err != nil {
		t.Fatal(err)
	}
	r.RemoteAddr = "192.0.2.10:443"
	r.Header.Set("X-Forwarded-For", "6.6.6.6, 192.0.2.80")
	if got := hop.of(r); got != "192.0.2.80" {
		t.Fatalf("trusted hop %s", got)
	}

	r.RemoteAddr = "198.51.100.2:443"
	if got := hop.of(r); got != "198.51.100.2" {
		t.Fatalf("untrusted peer %s", got)
	}

	// Refreshes have their own allowance, so ordinary token renewal is not blocked by sign-in attempts.
	before := calls.Load()
	refresh := httptest.NewRequest(http.MethodPost, "/v1/session", strings.NewReader(`{"refreshToken":"r"}`))
	refresh.Header.Set("Content-Type", "application/json")
	refresh.RemoteAddr = "203.0.113.9:51000"
	w := httptest.NewRecorder()
	h.ServeHTTP(w, refresh)
	if w.Code != http.StatusOK || calls.Load() != before+1 {
		t.Fatalf("refresh from a limited sign-in address: %d", w.Code)
	}
}

func TestHostingConfigurationIsValidated(t *testing.T) {
	auth, _ := newAuthenticator("https://project.supabase.co", "sb_publishable_test", "")
	for _, c := range []struct {
		secret, proxy string
		hops          int
	}{{"sb_publishable_wrong", "", 0}, {"", "short", 0}, {"", "", 9}} {
		if _, err := auth.hosting(c.secret, c.proxy, c.hops, true); err == nil {
			t.Errorf("accepted %+v", c)
		}
	}
}

func TestCurrentSessionLogout(t *testing.T) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	token := signES256(t, key, "a", map[string]any{"session_id": testID(7)})
	var status int
	var code string
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.RequestURI() != "/auth/v1/logout?scope=local" || r.Header.Get("Authorization") != "Bearer "+token || r.Header.Get("apikey") != "sb_publishable_test" {
			t.Error("unexpected logout request")
		}
		w.WriteHeader(status)
		if status != http.StatusNoContent {
			fmt.Fprintf(w, `{"error_code":%q}`, code)
		}
	}))
	defer remote.Close()
	auth, _ := newAuthenticator(remote.URL, "sb_publishable_test", "")
	handler := server{auth: auth}.handler()
	for _, tc := range []struct {
		status, want int
		code         string
	}{
		{204, 200, ""}, {403, 200, "session_not_found"}, {401, 401, "bad_jwt"}, {503, 503, ""},
	} {
		status, code = tc.status, tc.code
		r := perform(handler, http.MethodPost, "/v1/session/logout", token, "{}")
		if r.Code != tc.want || (r.Code == 200 && strings.TrimSpace(r.Body.String()) != `{"signedOut":true}`) {
			t.Fatalf("logout %d: %d", tc.status, r.Code)
		}
	}
	if r := perform(handler, http.MethodPost, "/v1/session/logout", signES256(t, key, "legacy", map[string]any{}), "{}"); r.Code != 401 {
		t.Fatalf("missing session ID: %d", r.Code)
	}
}

func TestExpiredKeyCacheRequiresRefresh(t *testing.T) {
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	unavailable := false
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if unavailable {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		x, y := base64.RawURLEncoding.EncodeToString(key.X.FillBytes(make([]byte, 32))), base64.RawURLEncoding.EncodeToString(key.Y.FillBytes(make([]byte, 32)))
		fmt.Fprintf(w, `{"keys":[{"kid":"a","kty":"EC","crv":"P-256","x":%q,"y":%q}]}`, x, y)
	}))
	defer remote.Close()
	keys := newKeySet(remote.Client(), remote.URL)
	now := time.Now()
	keys.now = func() time.Time { return now }
	if _, err := keys.key(context.Background(), "a"); err != nil {
		t.Fatal(err)
	}
	now = now.Add(10 * time.Minute)
	unavailable = true
	for range 2 {
		if _, err := keys.key(context.Background(), "a"); !errors.Is(err, errAuthUnavailable) {
			t.Fatalf("stale key: %v", err)
		}
	}
}

func TestStrictSessionsRequireSigningKeys(t *testing.T) {
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/auth/v1/.well-known/jwks.json" {
			t.Error("unexpected upstream fallback")
		}
		fmt.Fprint(w, `{"keys":[]}`)
	}))
	defer remote.Close()
	auth, _ := newAuthenticator(remote.URL, "sb_publishable_test", "")
	auth, _ = auth.hosting("", "", 0, true)
	auth.sessions = func(context.Context, string, string) (bool, error) {
		t.Fatal("unexpected session lookup")
		return true, nil
	}
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if _, err := auth.authenticate(context.Background(), "Bearer "+signES256(t, key, "k", map[string]any{})); !errors.Is(err, errAuthUnavailable) {
		t.Fatalf("missing signing keys: %v", err)
	}
}

func TestLogoutInvalidatesOnlyCurrentSessionAcrossInstances(t *testing.T) {
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	var revoked atomic.Bool
	var current string
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.RequestURI() {
		case "/auth/v1/.well-known/jwks.json":
			x := base64.RawURLEncoding.EncodeToString(key.X.FillBytes(make([]byte, 32)))
			y := base64.RawURLEncoding.EncodeToString(key.Y.FillBytes(make([]byte, 32)))
			fmt.Fprintf(w, `{"keys":[{"kid":"k","kty":"EC","crv":"P-256","x":%q,"y":%q}]}`, x, y)
		case "/auth/v1/logout?scope=local":
			if r.Method != http.MethodPost || r.Header.Get("Authorization") != "Bearer "+current {
				t.Error("unexpected logout credentials or method")
				w.WriteHeader(http.StatusUnauthorized)
				return
			}
			revoked.Store(true)
			w.WriteHeader(http.StatusNoContent)
		default:
			t.Errorf("unexpected provider call: %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer remote.Close()
	token := func(id string) string {
		return signES256(t, key, "k", map[string]any{"sub": testID(5), "iss": remote.URL + "/auth/v1", "aud": "authenticated",
			"role": "authenticated", "exp": time.Now().Unix() + 600, "session_id": id})
	}
	current, other := token(testID(60)), token(testID(61))
	instances := make([]http.Handler, 2)
	for i := range instances {
		auth, _ := newAuthenticator(remote.URL, "sb_publishable_test", "")
		auth, _ = auth.hosting("", "", 0, true)
		auth.sessions = func(_ context.Context, userID, sessionID string) (bool, error) {
			return userID == testID(5) && (sessionID == testID(61) || (sessionID == testID(60) && !revoked.Load())), nil
		}
		auth.factorCheck = func(context.Context, string) (bool, error) { return false, nil }
		instances[i] = server{auth: auth}.handler()
		if r := perform(instances[i], http.MethodGet, "/v1/me", current, ""); r.Code != 200 {
			t.Fatalf("active session on instance %d: %d", i, r.Code)
		}
	}
	if r := perform(instances[0], http.MethodPost, "/v1/session/logout", current, "{}"); r.Code != 200 {
		t.Fatalf("logout: %d", r.Code)
	}
	for i, instance := range instances {
		if r := perform(instance, http.MethodGet, "/v1/me", current, ""); r.Code != 401 {
			t.Fatalf("revoked token on instance %d: %d", i, r.Code)
		}
		if r := perform(instance, http.MethodGet, "/v1/me", other, ""); r.Code != 200 {
			t.Fatalf("other device on instance %d: %d", i, r.Code)
		}
	}
}
