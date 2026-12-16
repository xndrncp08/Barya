package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func testPool(t *testing.T) *pgxpool.Pool {
	t.Helper()
	databaseURL := os.Getenv("BARYA_TEST_DATABASE_URL")
	if databaseURL == "" {
		t.Skip("run supabase/tests/local-postgres.sh for the isolated database tests")
	}
	config, err := pgxpool.ParseConfig(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	config.ConnConfig.DefaultQueryExecMode = pgx.QueryExecModeExec
	pool, err := pgxpool.NewWithConfig(context.Background(), config)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	return pool
}

func TestSharedLimitsHoldAcrossInstances(t *testing.T) {
	pool := testPool(t)
	// Two limiters over one database stand in for two API instances.
	first := newSharedLimiter(pool, "test-sign-in", 10, 5*time.Minute)
	second := newSharedLimiter(testPool(t), "test-sign-in", 10, 5*time.Minute)
	var allowed atomic.Int32
	var wait sync.WaitGroup
	for i := range 40 {
		wait.Add(1)
		go func() {
			defer wait.Done()
			limiter := first
			if i%2 == 1 {
				limiter = second
			}
			if limiter.take(context.Background(), "203.0.113.50") == nil {
				allowed.Add(1)
			}
		}()
	}
	wait.Wait()
	if allowed.Load() != 10 {
		t.Fatalf("two instances allowed %d of a shared budget of 10", allowed.Load())
	}
	if first.take(context.Background(), "198.51.100.50") != nil {
		t.Fatal("another key must have its own budget")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := first.take(ctx, "192.0.2.25"); !errors.Is(err, errAuthUnavailable) {
		t.Fatalf("unavailable shared budget: %v", err)
	}
	h := server{auth: authenticator{demoKey: "demo-key-for-readiness"}, store: walletStore{pool: pool}}.handler()
	if ready := perform(h, http.MethodGet, "/readyz", "", ""); ready.Code != http.StatusOK || ready.Header().Get("X-Request-ID") == "" {
		t.Fatalf("readiness %d", ready.Code)
	}
}

func TestReadinessRequiresConfiguredSessionAccess(t *testing.T) {
	auth := authenticator{sessions: func(context.Context, string, string) (bool, error) { return false, errors.New("missing grant") }}
	handler := server{auth: auth, store: walletStore{pool: testPool(t)}}.handler()
	if r := perform(handler, http.MethodGet, "/readyz", "", ""); r.Code != http.StatusServiceUnavailable {
		t.Fatalf("readiness with missing session access: %d", r.Code)
	}
}

func TestRevokedSessionsAreRejected(t *testing.T) {
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		x, y := base64.RawURLEncoding.EncodeToString(key.X.FillBytes(make([]byte, 32))), base64.RawURLEncoding.EncodeToString(key.Y.FillBytes(make([]byte, 32)))
		fmt.Fprintf(w, `{"keys":[{"kid":"k","kty":"EC","crv":"P-256","x":%q,"y":%q}]}`, x, y)
	}))
	defer remote.Close()
	auth, _ := newAuthenticator(remote.URL, "sb_publishable_test", "")
	auth, _ = auth.hosting("", "", 0, true)
	revoked := map[string]bool{testID(61): true}
	var failing bool
	auth.sessions = func(_ context.Context, userID, sessionID string) (bool, error) {
		if failing {
			return false, errors.New("storage down")
		}
		return userID == testID(5) && !revoked[sessionID], nil
	}
	auth.factorCheck = func(context.Context, string) (bool, error) { return false, nil }

	token := func(session string) string {
		return "Bearer " + signES256(t, key, "k", map[string]any{"sub": testID(5), "iss": remote.URL + "/auth/v1", "aud": "authenticated",
			"role": "authenticated", "exp": time.Now().Unix() + 600, "session_id": session})
	}
	if _, err := auth.authenticate(context.Background(), token(testID(60))); err != nil {
		t.Fatalf("active session rejected: %v", err)
	}
	if _, err := auth.authenticate(context.Background(), token(testID(61))); !errors.Is(err, errUnauthorized) {
		t.Fatalf("signed-out session accepted: %v", err)
	}
	if _, err := auth.authenticate(context.Background(), token("not-a-uuid")); !errors.Is(err, errUnauthorized) {
		t.Fatalf("malformed session accepted: %v", err)
	}
	if _, err := auth.authenticate(context.Background(), token("")); !errors.Is(err, errUnauthorized) {
		t.Fatalf("missing session ID: %v", err)
	}
	failing = true
	if _, err := auth.authenticate(context.Background(), token(testID(60))); !errors.Is(err, errAuthUnavailable) {
		t.Fatalf("an unverifiable session must fail closed: %v", err)
	}
}

func TestRecoveryGrantsAreSharedAcrossInstances(t *testing.T) {
	pool := testPool(t)
	ctx := context.Background()
	first := authenticator{webURL: "https://barya.example", grants: sharedGrants{pool}}
	second := authenticator{webURL: "https://barya.example", grants: sharedGrants{pool}}
	link, err := first.recoveryLink(ctx, "shared-grant@barya.test")
	parsed, _ := url.Parse(link)
	if err != nil || parsed.Query().Get("grant") == "" {
		t.Fatalf("issue: %q, %v", link, err)
	}
	grant := parsed.Query().Get("grant")
	if ok, err := second.redeemRecovery(ctx, grant, "other@barya.test"); ok || err != nil {
		t.Fatalf("redeemed for another address: %v, %v", ok, err)
	}
	if ok, err := second.redeemRecovery(ctx, grant, "Shared-Grant@barya.test"); !ok || err != nil {
		t.Fatalf("not redeemed on another instance: %v, %v", ok, err)
	}
	if ok, err := first.redeemRecovery(ctx, grant, "shared-grant@barya.test"); ok || err != nil {
		t.Fatalf("redeemed twice: %v, %v", ok, err)
	}
}
