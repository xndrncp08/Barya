package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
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

func TestRecoverySessionNeedsARecentRecoveryLink(t *testing.T) {
	now := time.Now()
	grant := func(method string, signedIn time.Time, sent *time.Time) tokenGrant {
		claims := fmt.Sprintf(`{"amr":[{"method":%q,"timestamp":%d}]}`, method, signedIn.Unix())
		return tokenGrant{AccessToken: "h." + base64.RawURLEncoding.EncodeToString([]byte(claims)) + ".s", User: upstreamUser{RecoverySentAt: sent}}
	}
	at := func(d time.Duration) *time.Time { value := now.Add(d); return &value }
	a := authenticator{}
	for _, c := range []struct {
		name  string
		grant tokenGrant
		want  bool
	}{
		{"recovery or magic link just verified", grant("otp", now, at(-5*time.Second)), true},
		{"verified in the second it was sent", grant("otp", now.Truncate(time.Second), at(0)), true},
		{"newer Supabase naming", grant("recovery", now, at(-time.Minute)), true},
		{"signup or invitation link", grant("otp", now, nil), false},
		{"password session after a recovery email", grant("password", now, at(-time.Minute)), false},
		{"link signed in too long ago", grant("otp", now.Add(-11*time.Minute), at(-12*time.Minute)), false},
		{"recovery email sent long before the sign-in", grant("otp", now, at(-20*time.Minute)), false},
		{"recovery email requested after an older link sign-in", grant("otp", now.Add(-time.Minute), at(-10*time.Second)), false},
		{"not a token", tokenGrant{AccessToken: "not-a-token", User: upstreamUser{RecoverySentAt: at(0)}}, false},
	} {
		if got := a.recoverySession(c.grant); got != c.want {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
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
