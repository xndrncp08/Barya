package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"regexp"
	"strings"
	"testing"
	"time"
)

// TestAccountLifecycleAgainstSupabase runs the account journeys against a local Supabase stack
// (`supabase start`) and reads the emails it sends from Mailpit. It is skipped unless configured.
func TestAccountLifecycleAgainstSupabase(t *testing.T) {
	base, publishable, secret, mailpit := os.Getenv("SUPABASE_URL"), os.Getenv("SUPABASE_PUBLISHABLE_KEY"), os.Getenv("SUPABASE_SECRET_KEY"), os.Getenv("MAILPIT_URL")
	if base == "" || mailpit == "" {
		t.Skip("set SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY, SUPABASE_SECRET_KEY and MAILPIT_URL for a local Supabase stack")
	}
	auth, err := newAuthenticator(base, publishable, "")
	if err != nil {
		t.Fatal(err)
	}
	if auth, err = auth.hosting(secret, "", 0, false); err != nil {
		t.Fatal(err)
	}
	api := httptest.NewServer(server{auth: auth}.handler())
	defer api.Close()
	post := func(path, token string, body any) (int, map[string]any) {
		data, _ := json.Marshal(body)
		request, _ := http.NewRequest(http.MethodPost, api.URL+path, strings.NewReader(string(data)))
		request.Header.Set("Content-Type", "application/json")
		if token != "" {
			request.Header.Set("Authorization", "Bearer "+token)
		}
		response, err := http.DefaultClient.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		var result map[string]any
		_ = json.NewDecoder(response.Body).Decode(&result)
		return response.StatusCode, result
	}
	link := regexp.MustCompile(`token_hash=([A-Za-z0-9_-]+)(?:&amp;|&)type=(signup|recovery)`)
	// latestLink waits for the newest email of a kind for an address and returns its token hash.
	latestLink := func(address, kind string, after int) (string, int) {
		for deadline := time.Now().Add(20 * time.Second); time.Now().Before(deadline); time.Sleep(300 * time.Millisecond) {
			response, err := http.Get(mailpit + "/api/v1/search?query=" + url.QueryEscape(`to:"`+address+`"`))
			if err != nil {
				t.Fatal(err)
			}
			var found struct {
				Messages []struct{ ID string }
			}
			_ = json.NewDecoder(response.Body).Decode(&found)
			response.Body.Close()
			if len(found.Messages) <= after {
				continue
			}
			message, err := http.Get(mailpit + "/api/v1/message/" + found.Messages[0].ID)
			if err != nil {
				t.Fatal(err)
			}
			var content struct{ HTML string }
			_ = json.NewDecoder(message.Body).Decode(&content)
			message.Body.Close()
			if match := link.FindStringSubmatch(content.HTML); match != nil && match[2] == kind {
				return match[1], len(found.Messages)
			}
		}
		t.Fatalf("no %s email reached %s", kind, address)
		return "", 0
	}
	email := fmt.Sprintf("pair-%d@barya.test", time.Now().UnixNano())
	password, next := "Orbit-check-2026", "Payday-orbit-2027"

	if status, problem := post("/v1/account", "", map[string]string{"email": email, "password": "short"}); status != http.StatusBadRequest || problem["code"] != "weak_password" {
		t.Fatalf("weak password: %d %v", status, problem)
	}
	if status, _ := post("/v1/account", "", map[string]string{"email": "not-an-email", "password": password}); status != http.StatusBadRequest {
		t.Fatalf("invalid email accepted: %d", status)
	}
	if status, _ := post("/v1/account", "", map[string]string{"email": email, "password": password}); status != http.StatusAccepted {
		t.Fatalf("sign-up: %d", status)
	}
	token, seen := latestLink(email, "signup", 0)
	if status, problem := post("/v1/session", "", map[string]string{"email": email, "password": password}); status != http.StatusForbidden || problem["code"] != "email_not_confirmed" {
		t.Fatalf("unconfirmed sign-in: %d %v", status, problem)
	}
	if status, _ := post("/v1/session", "", map[string]string{"email": email, "password": "Wrong-password-1"}); status != http.StatusUnauthorized {
		t.Fatalf("a wrong password must not reveal an unconfirmed account: %d", status)
	}
	// Signing up again with a registered address answers exactly as for a new one.
	if status, result := post("/v1/account", "", map[string]string{"email": email, "password": password}); status != http.StatusAccepted || result["status"] != "check_email" {
		t.Fatalf("duplicate sign-up: %d %v", status, result)
	}
	if status, result := post("/v1/account/verify", "", map[string]string{"tokenHash": token, "type": "signup"}); status != http.StatusOK || result["accessToken"] == "" || result["recovery"] != false {
		t.Fatalf("confirm: %d %v", status, result)
	}
	if status, problem := post("/v1/account/verify", "", map[string]string{"tokenHash": token, "type": "signup"}); status != http.StatusGone || problem["code"] != "link_expired" {
		t.Fatalf("reused link: %d %v", status, problem)
	}
	status, first := post("/v1/session", "", map[string]string{"email": email, "password": password})
	if status != http.StatusOK {
		t.Fatalf("confirmed sign-in: %d %v", status, first)
	}

	// Recovery answers the same for unknown addresses, and its session can only set a new password.
	if status, _ := post("/v1/account/recover", "", map[string]string{"email": "nobody-" + email}); status != http.StatusAccepted {
		t.Fatalf("unknown recovery: %d", status)
	}
	if status, _ := post("/v1/account/recover", "", map[string]string{"email": email}); status != http.StatusAccepted {
		t.Fatalf("recovery: %d", status)
	}
	recovery, _ := latestLink(email, "recovery", seen)
	status, granted := post("/v1/account/verify", "", map[string]string{"tokenHash": recovery, "type": "recovery"})
	if status != http.StatusOK || granted["recovery"] != true {
		t.Fatalf("recovery link: %d %v", status, granted)
	}
	resetToken := granted["accessToken"].(string)
	if status, problem := post("/v1/account/password", resetToken, map[string]string{"password": "weak"}); status != http.StatusBadRequest || problem["code"] != "weak_password" {
		t.Fatalf("weak reset: %d %v", status, problem)
	}
	if status, result := post("/v1/account/password", resetToken, map[string]string{"password": next}); status != http.StatusOK || result["changed"] != true {
		t.Fatalf("reset: %d %v", status, result)
	}
	if status, _ := post("/v1/session", "", map[string]string{"email": email, "password": password}); status != http.StatusUnauthorized {
		t.Fatalf("old password still works: %d", status)
	}
	// The recovery session itself ends with the reset.
	if status, _ := post("/v1/account/password", resetToken, map[string]string{"password": "Another-orbit-2028"}); status != http.StatusUnauthorized {
		t.Fatalf("the recovery session outlived the reset: %d", status)
	}
	if status, _ := post("/v1/session", "", map[string]string{"email": email, "password": next}); status != http.StatusOK {
		t.Fatalf("new password: %d", status)
	}
	// The password change ended the account's other sessions, so their refresh tokens no longer work.
	if status, _ := post("/v1/session", "", map[string]string{"refreshToken": first["refreshToken"].(string)}); status != http.StatusUnauthorized {
		t.Fatalf("an earlier session survived the password change: %d", status)
	}

	// Barya's per-recipient email budget applies to every address alike.
	limited := fmt.Sprintf("limit-%d@barya.test", time.Now().UnixNano())
	codes := []int{}
	for range 6 {
		status, _ := post("/v1/account/recover", "", map[string]string{"email": limited})
		codes = append(codes, status)
	}
	if codes[4] != http.StatusAccepted || codes[5] != http.StatusTooManyRequests {
		t.Fatalf("recipient limit: %v", codes)
	}
}
