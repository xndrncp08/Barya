package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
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
