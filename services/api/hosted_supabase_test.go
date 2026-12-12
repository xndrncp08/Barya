package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"
)

// TestHostedModeAgainstSupabase rehearses staging against a real Supabase stack with asymmetric signing keys:
// local token verification, revocation through the session check, cross-origin refusal and the shared limiter.
func TestHostedModeAgainstSupabase(t *testing.T) {
	l := newLocalAuth(t, defaultRecentWindow)
	if l.pool == nil {
		t.Skip("set BARYA_HOSTED_DATABASE_URL to the runtime login on a Supabase database with Barya's migrations")
	}
	email, password := fmt.Sprintf("hosted-%d@barya.test", time.Now().UnixNano()), "orbit lantern river 2026"
	l.confirmedAccount(email, password)
	token, _ := l.signIn(email, password)["accessToken"].(string)

	header, _ := base64.RawURLEncoding.DecodeString(strings.Split(token, ".")[0])
	var claims struct{ Alg, Kid string }
	if json.Unmarshal(header, &claims) != nil || claims.Alg != "ES256" || claims.Kid == "" {
		t.Fatalf("Supabase must issue asymmetric tokens for local verification, got %s", header)
	}
	if status, me := l.call(http.MethodGet, "/v1/me", token, nil); status != http.StatusOK || me["email"] != email {
		t.Fatalf("a valid session was refused: %d %v", status, me)
	}
	// Change the signature's first character: its leading bits always reach the decoded signature.
	parts := strings.Split(token, ".")
	parts[2] = map[bool]string{true: "B", false: "A"}[parts[2][0] == 'A'] + parts[2][1:]
	tampered := strings.Join(parts, ".")
	if status, _ := l.call(http.MethodGet, "/v1/me", tampered, nil); status != http.StatusUnauthorized {
		t.Fatalf("a tampered token got %d", status)
	}

	// The API is never called from browsers, so it grants no cross-origin access.
	for _, method := range []string{http.MethodOptions, http.MethodGet} {
		request, _ := http.NewRequest(method, l.api.URL+"/v1/me", nil)
		request.Header.Set("Origin", "https://attacker.example")
		request.Header.Set("Access-Control-Request-Method", "GET")
		request.Header.Set("Authorization", "Bearer "+token)
		response, err := http.DefaultClient.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		response.Body.Close()
		for name := range response.Header {
			if strings.HasPrefix(name, "Access-Control-") {
				t.Fatalf("%s returned %s", method, name)
			}
		}
	}

	// Signing out revokes the session in Supabase; the still-unexpired token is refused through the session check.
	if status, _ := l.post("/v1/session/logout", token, nil); status != http.StatusNoContent && status != http.StatusOK {
		t.Fatalf("sign-out returned %d", status)
	}
	if status, _ := l.call(http.MethodGet, "/v1/me", token, nil); status != http.StatusUnauthorized {
		t.Fatalf("a revoked session got %d", status)
	}

	// Limits are shared through the database, so every instance draws from the same budget.
	limiter := newSharedLimiter(l.pool, fmt.Sprintf("rehearsal-%d", time.Now().UnixNano()), 3, time.Minute)
	for attempt := 1; attempt <= 4; attempt++ {
		err := limiter.take(context.Background(), "client")
		if (attempt <= 3) != (err == nil) || (attempt == 4 && !errors.Is(err, errAuthLimited)) {
			t.Fatalf("attempt %d: %v", attempt, err)
		}
	}
}
