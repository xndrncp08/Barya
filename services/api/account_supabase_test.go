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

	// Supabase's default email links go to its own /verify, which signs the person in and returns to the site with
	// the session, or the reason it failed, in the URL fragment. Barya completes them from the refresh token.
	generate := func(body map[string]string) string {
		data, _ := json.Marshal(body)
		request, _ := http.NewRequest(http.MethodPost, base+"/auth/v1/admin/generate_link", strings.NewReader(string(data)))
		request.Header.Set("apikey", secret)
		request.Header.Set("Content-Type", "application/json")
		response, err := http.DefaultClient.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		var generated struct {
			ActionLink string `json:"action_link"`
		}
		if json.NewDecoder(response.Body).Decode(&generated) != nil || generated.ActionLink == "" {
			t.Fatalf("generate_link: %d", response.StatusCode)
		}
		return generated.ActionLink
	}
	follow := func(link string) url.Values {
		client := &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
		response, err := client.Get(link)
		if err != nil {
			t.Fatal(err)
		}
		response.Body.Close()
		location, err := url.Parse(response.Header.Get("Location"))
		if err != nil {
			t.Fatal(err)
		}
		fragment, _ := url.ParseQuery(location.Fragment)
		return fragment
	}
	// Password sign-ins straight to Supabase Auth, so Barya's per-account sign-in budget, already spent above, does
	// not stand between the test and the password state it checks.
	passwordGrant := func(password string) (int, string) {
		data, _ := json.Marshal(map[string]string{"email": email, "password": password})
		request, _ := http.NewRequest(http.MethodPost, base+"/auth/v1/token?grant_type=password", strings.NewReader(string(data)))
		request.Header.Set("apikey", publishable)
		request.Header.Set("Content-Type", "application/json")
		response, err := http.DefaultClient.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		var grant struct {
			RefreshToken string `json:"refresh_token"`
		}
		_ = json.NewDecoder(response.Body).Decode(&grant)
		return response.StatusCode, grant.RefreshToken
	}
	actionLink := func(kind string) string { return generate(map[string]string{"type": kind, "email": email}) }
	asRecovery := func(fragment url.Values) (int, map[string]any) {
		return post("/v1/account/verify", "", map[string]string{"refreshToken": fragment.Get("refresh_token"), "type": "recovery"})
	}
	// Other email links sign in the same way. A magic link shares the recovery token, so it proves the same inbox;
	// signup and invitation links do not count as a recovery.
	if status, result := asRecovery(follow(actionLink("magiclink"))); status != http.StatusOK || result["recovery"] != true {
		t.Fatalf("a magic link session as a recovery: %d %v", status, result)
	}
	stamp := time.Now().UnixNano()
	for kind, body := range map[string]map[string]string{
		"signup": {"type": "signup", "email": fmt.Sprintf("link-signup-%d@barya.test", stamp), "password": "Signup-orbit-2029"},
		"invite": {"type": "invite", "email": fmt.Sprintf("link-invite-%d@barya.test", stamp)},
	} {
		fragment := follow(generate(body))
		if fragment.Get("refresh_token") == "" {
			t.Fatalf("%s link returned %v", kind, fragment)
		}
		if status, problem := asRecovery(fragment); status != http.StatusGone || problem["code"] != "link_expired" {
			t.Fatalf("a %s link session passed as a recovery: %d %v", kind, status, problem)
		}
	}
	_, before := passwordGrant(next)
	defaultLink := actionLink("recovery")
	fragment := follow(defaultLink)
	if fragment.Get("type") != "recovery" || fragment.Get("refresh_token") == "" {
		t.Fatalf("default recovery link returned %v", fragment)
	}
	status, adopted := asRecovery(fragment)
	if status != http.StatusOK || adopted["recovery"] != true {
		t.Fatalf("default recovery link: %d %v", status, adopted)
	}
	latest := "Default-link-orbit-2029"
	if status, result := post("/v1/account/password", adopted["accessToken"].(string), map[string]string{"password": latest}); status != http.StatusOK || result["changed"] != true {
		t.Fatalf("reset from a default link: %d %v", status, result)
	}
	if status, _ := passwordGrant(next); status != http.StatusBadRequest {
		t.Fatalf("the password before the default-link reset still works: %d", status)
	}
	// A used link comes back with an error, which the confirm page shows as expired.
	if used := follow(defaultLink); used.Get("error_code") != "otp_expired" {
		t.Fatalf("a used default link returned %v", used)
	}
	// The reset signs out everywhere: the link's session cannot be replayed, its reset token cannot set another
	// password, and a session opened before the reset no longer refreshes.
	if status, problem := asRecovery(fragment); status != http.StatusGone {
		t.Fatalf("a replayed default link: %d %v", status, problem)
	}
	if status, result := post("/v1/account/password", adopted["accessToken"].(string), map[string]string{"password": "Replayed-orbit-2030"}); status == http.StatusOK {
		t.Fatalf("a used reset token set another password: %v", result)
	}
	if status, _ := post("/v1/session", "", map[string]string{"refreshToken": before}); status != http.StatusUnauthorized {
		t.Fatalf("a session from before the reset still refreshes: %d", status)
	}
	// An ordinary session cannot pose as a recovery link.
	status, ordinary := passwordGrant(latest)
	if status != http.StatusOK || ordinary == "" {
		t.Fatalf("sign in after the default-link reset: %d", status)
	}
	if status, problem := post("/v1/account/verify", "", map[string]string{"refreshToken": ordinary, "type": "recovery"}); status != http.StatusGone || problem["code"] != "link_expired" {
		t.Fatalf("an ordinary session passed as a recovery link: %d %v", status, problem)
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
