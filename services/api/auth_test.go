package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestSupabaseAuthentication(t *testing.T) {
	aID := testID(1)
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("apikey") != "test-key" {
			t.Error("missing provider key")
			w.WriteHeader(http.StatusForbidden)
			return
		}
		switch r.URL.Path {
		case "/auth/v1/token":
			var values map[string]string
			if err := json.NewDecoder(r.Body).Decode(&values); err != nil {
				t.Error(err)
			}
			switch r.URL.Query().Get("grant_type") {
			case "password":
				if len(values) != 2 || values["email"] != "person@example.test" || values["password"] != "generated password" {
					t.Error("unexpected provider credentials")
				}
			case "refresh_token":
				if len(values) != 1 || values["refresh_token"] != "refresh" {
					t.Error("unexpected provider refresh request")
				}
			default:
				t.Error("unknown auth grant")
			}
			fmt.Fprintf(w, `{"access_token":"test-token","refresh_token":"next-refresh","expires_in":3600,
				"user":{"id":%q,"email":"person@example.test","is_anonymous":false}}`, aID)
		case "/auth/v1/user":
			switch r.Header.Get("Authorization") {
			case "Bearer test-token":
				fmt.Fprintf(w, `{"id":%q,"email":"person@example.test"}`, aID)
			case "Bearer throttled":
				w.WriteHeader(http.StatusTooManyRequests)
			case "Bearer anonymous":
				fmt.Fprintf(w, `{"id":%q,"is_anonymous":true}`, aID)
			case "Bearer redirected":
				w.Header().Set("Location", "/unexpected")
				w.WriteHeader(http.StatusFound)
			default:
				w.WriteHeader(http.StatusUnauthorized)
			}
		default:
			t.Error("followed an authentication redirect")
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer remote.Close()
	auth, err := newAuthenticator(remote.URL, "test-key", "")
	if err != nil {
		t.Fatal(err)
	}
	handler := server{auth: auth}.handler()
	for _, data := range []string{
		`{"email":"person@example.test","password":"generated password"}`,
		`{"refreshToken":"refresh"}`,
	} {
		response := perform(handler, http.MethodPost, "/v1/session", "", data)
		if response.Code != http.StatusOK || response.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("session status = %d", response.Code)
		}
		var session session
		if err := json.Unmarshal(response.Body.Bytes(), &session); err != nil ||
			session.User.ID != aID || session.ExpiresIn != 3600 || session.RefreshToken != "next-refresh" {
			t.Fatal("unexpected session response", err)
		}
	}
	for _, attempt := range []struct {
		token string
		code  int
	}{
		{"test-token", http.StatusOK},
		{"expired", http.StatusUnauthorized},
		{"anonymous", http.StatusUnauthorized},
		{"", http.StatusUnauthorized},
		{"throttled", http.StatusTooManyRequests},
		{"redirected", http.StatusServiceUnavailable},
	} {
		response := perform(handler, http.MethodGet, "/v1/me", attempt.token, "")
		if response.Code != attempt.code {
			t.Errorf("GET /v1/me for %q returned %d, want %d", attempt.token, response.Code, attempt.code)
		}
	}
}

func TestDemoAuthenticationIsolation(t *testing.T) {
	if _, err := newAuthenticator("https://auth.example.test", "test-key", "test-only-demo-key"); err == nil {
		t.Fatal("demo allowed with configured real auth")
	}
	auth, err := newAuthenticator("", "", "test-only-demo-key")
	if err != nil {
		t.Fatal(err)
	}
	handler := server{auth: auth}.handler()
	for _, attempt := range []struct {
		token string
		code  int
	}{{"test-only-demo-key", http.StatusOK}, {"wrong-demo-value", http.StatusUnauthorized}} {
		response := perform(handler, http.MethodGet, "/v1/me", attempt.token, "")
		if response.Code != attempt.code {
			t.Errorf("demo authentication status = %d, want %d", response.Code, attempt.code)
		}
	}
}

func TestRecoveryGrantsAreSingleUseAndBoundToTheAddress(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	a := authenticator{webURL: "https://barya.example", grants: newMemoryGrants(func() time.Time { return now })}
	ctx := context.Background()
	issue := func(email string) string {
		t.Helper()
		link, err := a.recoveryLink(ctx, email)
		parsed, _ := url.Parse(link)
		if err != nil || parsed.Scheme+"://"+parsed.Host+parsed.Path != "https://barya.example/auth/confirm" {
			t.Fatalf("recovery link %q, %v", link, err)
		}
		return parsed.Query().Get("grant")
	}
	redeem := func(grant, email string) bool {
		t.Helper()
		ok, err := a.redeemRecovery(ctx, grant, email)
		if err != nil {
			t.Fatal(err)
		}
		return ok
	}

	grant := issue("Avery@Example.com")
	if redeem(grant, "someone@example.com") {
		t.Fatal("a grant redeemed for another address")
	}
	if !redeem(grant, " avery@example.com ") {
		t.Fatal("the grant did not redeem for its own address after a refused attempt")
	}
	if redeem(grant, "avery@example.com") {
		t.Fatal("a grant redeemed twice")
	}
	older, newer := issue("avery@example.com"), issue("avery@example.com")
	if !redeem(older, "avery@example.com") || redeem(newer, "avery@example.com") {
		t.Fatal("an earlier link must still work, and one reset must spend every grant for the address")
	}
	stale := issue("avery@example.com")
	now = now.Add(recoveryGrantLifetime)
	if redeem(stale, "avery@example.com") {
		t.Fatal("an expired grant redeemed")
	}
	for _, missing := range []string{"", strings.Repeat("a", 129), "not-issued"} {
		if redeem(missing, "avery@example.com") {
			t.Fatalf("grant %q redeemed", missing)
		}
	}
	if link, err := (authenticator{grants: newMemoryGrants(time.Now)}).recoveryLink(ctx, "avery@example.com"); link != "" || err != nil {
		t.Fatalf("without a web origin no grant is issued: %q, %v", link, err)
	}
}

func TestWebOriginAcceptsOnlyAnOrigin(t *testing.T) {
	for raw, want := range map[string]string{
		"": "", "https://barya.example": "https://barya.example", "https://barya.example/": "https://barya.example",
		"http://127.0.0.1:3000": "http://127.0.0.1:3000",
	} {
		if got, err := webOrigin(raw); err != nil || got != want {
			t.Errorf("webOrigin(%q) = %q, %v", raw, got, err)
		}
	}
	for _, raw := range []string{"http://barya.example", "https://barya.example/app", "https://barya.example?x=1", "https://u@barya.example", "barya.example", "javascript:alert(1)"} {
		if _, err := webOrigin(raw); err == nil {
			t.Errorf("webOrigin(%q) accepted", raw)
		}
	}
}

func TestVerifyLinkTakesExactlyOneLinkCredential(t *testing.T) {
	auth, err := newAuthenticator("http://127.0.0.1:1", "publishable", "")
	if err != nil {
		t.Fatal(err)
	}
	api := httptest.NewServer(server{auth: auth}.handler())
	defer api.Close()
	for _, body := range []string{
		`{"type":"recovery"}`,
		`{"type":"recovery","tokenHash":"abc","refreshToken":"def"}`,
		`{"type":"other","refreshToken":"def"}`,
		`{"type":"recovery","refreshToken":"` + strings.Repeat("a", 513) + `"}`,
	} {
		response, err := http.Post(api.URL+"/v1/account/verify", "application/json", strings.NewReader(body))
		if err != nil {
			t.Fatal(err)
		}
		response.Body.Close()
		if response.StatusCode != http.StatusBadRequest {
			t.Fatalf("%s: %d", body, response.StatusCode)
		}
	}
}
