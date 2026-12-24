package main

import (
	"context"
	"crypto/hmac"
	"crypto/sha1"
	"encoding/base32"
	"encoding/binary"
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

	"github.com/jackc/pgx/v5/pgxpool"
)

// totp computes an RFC 6238 code (SHA-1, 30-second steps, six digits), as an authenticator app does.
func totp(secret string, at time.Time) string {
	key, _ := base32.StdEncoding.WithPadding(base32.NoPadding).DecodeString(strings.ToUpper(strings.TrimRight(secret, "=")))
	var counter [8]byte
	binary.BigEndian.PutUint64(counter[:], uint64(at.Unix()/30))
	mac := hmac.New(sha1.New, key)
	mac.Write(counter[:])
	sum := mac.Sum(nil)
	offset := sum[len(sum)-1] & 0x0f
	value := binary.BigEndian.Uint32(sum[offset:offset+4]) & 0x7fffffff
	return fmt.Sprintf("%06d", value%1_000_000)
}

type localAuth struct {
	t       *testing.T
	api     *httptest.Server
	mailpit string
	lastUse int64
	pool    *pgxpool.Pool // set in hosted mode
}

func newLocalAuth(t *testing.T, window time.Duration) *localAuth {
	base, publishable, secret, mailpit := os.Getenv("SUPABASE_URL"), os.Getenv("SUPABASE_PUBLISHABLE_KEY"), os.Getenv("SUPABASE_SECRET_KEY"), os.Getenv("MAILPIT_URL")
	if base == "" || mailpit == "" {
		t.Skip("set SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY, SUPABASE_SECRET_KEY and MAILPIT_URL for a local Supabase stack")
	}
	// With BARYA_HOSTED_DATABASE_URL (the runtime login on a Supabase database with Barya's migrations), the API runs
	// as on staging: tokens verified against the published signing keys; sessions, authenticators and limits read
	// from the database. Otherwise each request asks Supabase Auth for the user.
	database := os.Getenv("BARYA_HOSTED_DATABASE_URL")
	auth, err := newAuthenticator(base, publishable, "")
	if err == nil {
		auth, err = auth.hosting(secret, "", 0, database != "")
	}
	if err != nil {
		t.Fatal(err)
	}
	var pool *pgxpool.Pool
	if database != "" {
		if pool, err = pgxpool.New(context.Background(), database); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(pool.Close)
		auth = auth.shared(pool, true)
	}
	auth.recentWindow = window
	// The flow signs in and verifies codes more often than the production limits allow in five minutes.
	auth.codes = newLimiter(100, time.Minute, time.Now)
	auth.accounts = newLimiter(100, time.Minute, time.Now)
	auth.targets = newLimiter(100, time.Minute, time.Now)
	auth.signIns = newLimiter(100, time.Minute, time.Now)
	api := server{auth: auth}
	if pool != nil {
		api.store = walletStore{pool: pool}
	}
	l := &localAuth{t: t, api: httptest.NewServer(api.handler()), mailpit: mailpit, pool: pool}
	t.Cleanup(l.api.Close)
	return l
}

func (l *localAuth) call(method, path, token string, body any) (int, map[string]any) {
	data, _ := json.Marshal(body)
	request, _ := http.NewRequest(method, l.api.URL+path, strings.NewReader(string(data)))
	if body == nil {
		request, _ = http.NewRequest(method, l.api.URL+path, nil)
	}
	request.Header.Set("Content-Type", "application/json")
	if token != "" {
		request.Header.Set("Authorization", "Bearer "+token)
	}
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		l.t.Fatal(err)
	}
	defer response.Body.Close()
	var result map[string]any
	_ = json.NewDecoder(response.Body).Decode(&result)
	return response.StatusCode, result
}

func (l *localAuth) post(path, token string, body any) (int, map[string]any) {
	return l.call(http.MethodPost, path, token, body)
}

// link waits for the newest email of a kind among those after the first `after` and returns its token hash.
func (l *localAuth) link(address, kind string, after int) (string, int) {
	pattern := regexp.MustCompile(`token_hash=([A-Za-z0-9_-]+)(?:&amp;|&)type=(signup|recovery)`)
	for deadline := time.Now().Add(20 * time.Second); time.Now().Before(deadline); time.Sleep(300 * time.Millisecond) {
		response, err := http.Get(l.mailpit + "/api/v1/search?query=" + url.QueryEscape(`to:"`+address+`"`))
		if err != nil {
			l.t.Fatal(err)
		}
		var found struct{ Messages []struct{ ID string } }
		_ = json.NewDecoder(response.Body).Decode(&found)
		response.Body.Close()
		if len(found.Messages) <= after {
			continue
		}
		// Security notifications arrive alongside link emails, so check each new message, newest first.
		for _, latest := range found.Messages[:len(found.Messages)-after] {
			message, err := http.Get(l.mailpit + "/api/v1/message/" + latest.ID)
			if err != nil {
				l.t.Fatal(err)
			}
			var content struct{ HTML string }
			_ = json.NewDecoder(message.Body).Decode(&content)
			message.Body.Close()
			if match := pattern.FindStringSubmatch(content.HTML); match != nil && match[2] == kind {
				return match[1], len(found.Messages)
			}
		}
	}
	l.t.Fatalf("no %s email reached %s", kind, address)
	return "", 0
}

// code returns a code from a 30-second window not used before, so each verification is a fresh code.
func (l *localAuth) code(secret string) string {
	for time.Now().Unix()/30 == l.lastUse {
		time.Sleep(500 * time.Millisecond)
	}
	l.lastUse = time.Now().Unix() / 30
	return totp(secret, time.Now())
}

func (l *localAuth) confirmedAccount(email, password string) {
	if status, _ := l.post("/v1/account", "", map[string]string{"email": email, "password": password}); status != http.StatusAccepted {
		l.t.Fatalf("sign-up: %d", status)
	}
	token, _ := l.link(email, "signup", 0)
	if status, _ := l.post("/v1/account/verify", "", map[string]string{"tokenHash": token, "type": "signup"}); status != http.StatusOK {
		l.t.Fatalf("confirm: %d", status)
	}
}

func (l *localAuth) signIn(email, password string) map[string]any {
	status, session := l.post("/v1/session", "", map[string]string{"email": email, "password": password})
	if status != http.StatusOK {
		l.t.Fatalf("sign-in: %d %v", status, session)
	}
	return session
}

func mfaOf(session map[string]any) any { return session["user"].(map[string]any)["mfa"] }

func TestTwoFactorSecurityAgainstSupabase(t *testing.T) {
	l := newLocalAuth(t, 4*time.Second)
	email := fmt.Sprintf("mfa-%d@barya.test", time.Now().UnixNano())
	password := "orbit lantern river 2026"
	l.confirmedAccount(email, password)
	first := l.signIn(email, password)
	token := first["accessToken"].(string)
	if mfaOf(first) != nil {
		t.Fatalf("an account without a factor must not need one: %v", first)
	}

	// Enrollment returns a secret, a provisioning URI and a QR code, and completes only with a valid code.
	status, enrolled := l.post("/v1/account/mfa/enroll", token, map[string]string{})
	if status != http.StatusOK || enrolled["secret"] == "" || !strings.HasPrefix(enrolled["uri"].(string), "otpauth://totp/") || enrolled["qrCode"] == "" {
		t.Fatalf("enroll: %d %v", status, enrolled)
	}
	factor, secret := enrolled["factorId"].(string), enrolled["secret"].(string)
	if status, problem := l.post("/v1/account/mfa/verify", token, map[string]string{"factorId": factor, "code": "000000"}); status != http.StatusBadRequest || problem["code"] != "invalid_code" {
		t.Fatalf("wrong code: %d %v", status, problem)
	}
	if status, problem := l.post("/v1/account/mfa/verify", token, map[string]string{"factorId": factor, "code": "12ab56"}); status != http.StatusBadRequest || problem["code"] != "invalid_code" {
		t.Fatalf("malformed code: %d %v", status, problem)
	}
	status, stepped := l.post("/v1/account/mfa/verify", token, map[string]string{"factorId": factor, "code": l.code(secret)})
	if status != http.StatusOK || mfaOf(stepped) != nil {
		t.Fatalf("verify: %d %v", status, stepped)
	}

	// The first session never used the factor, so protected routes now refuse it; /me says what is needed.
	if status, problem := l.post("/v1/account/password", token, map[string]string{"password": "weak"}); status != http.StatusForbidden || problem["code"] != "mfa_required" {
		t.Fatalf("aal1 session reached a protected route: %d %v", status, problem)
	}
	if status, me := l.call(http.MethodGet, "/v1/me", token, nil); status != http.StatusOK || me["mfa"] != "required" {
		t.Fatalf("me: %d %v", status, me)
	}

	// Signing in again asks for the code before anything else.
	again := l.signIn(email, password)
	if mfaOf(again) != "required" {
		t.Fatalf("sign-in did not require the factor: %v", again)
	}
	if status, problem := l.post("/v1/account/mfa/verify", again["accessToken"].(string), map[string]string{"code": "999999"}); status != http.StatusBadRequest || problem["code"] != "invalid_code" {
		t.Fatalf("sign-in wrong code: %d %v", status, problem)
	}
	status, full := l.post("/v1/account/mfa/verify", again["accessToken"].(string), map[string]string{"code": l.code(secret)})
	if status != http.StatusOK || mfaOf(full) != nil {
		t.Fatalf("sign-in code: %d %v", status, full)
	}
	if status, problem := l.post("/v1/account/password", full["accessToken"].(string), map[string]string{"password": "weak"}); status != http.StatusBadRequest || problem["code"] != "weak_password" {
		t.Fatalf("aal2 session should reach validation: %d %v", status, problem)
	}
	if status, info := l.call(http.MethodGet, "/v1/account/security", full["accessToken"].(string), nil); status != http.StatusOK || len(info["factors"].([]any)) != 1 || info["assurance"] != "aal2" {
		t.Fatalf("security: %d %v", status, info)
	}

	// A sign-in stops counting as recent; confirming the password and code gives a fresh session and ends the old one.
	time.Sleep(5 * time.Second)
	if status, problem := l.post("/v1/account/mfa/remove", full["accessToken"].(string), map[string]string{"factorId": factor}); status != http.StatusForbidden || problem["code"] != "reauthentication_required" {
		t.Fatalf("stale session removed a factor: %d %v", status, problem)
	}
	if status, problem := l.post("/v1/account/reauthenticate", full["accessToken"].(string), map[string]string{"password": "not the password at all"}); status != http.StatusUnauthorized || problem["code"] != "wrong_password" {
		t.Fatalf("wrong password: %d %v", status, problem)
	}
	if status, problem := l.post("/v1/account/reauthenticate", full["accessToken"].(string), map[string]string{"password": password}); status != http.StatusBadRequest || problem["code"] != "code_required" {
		t.Fatalf("reauthentication without code: %d %v", status, problem)
	}
	status, fresh := l.post("/v1/account/reauthenticate", full["accessToken"].(string), map[string]string{"password": password, "code": l.code(secret)})
	if status != http.StatusOK || mfaOf(fresh) != nil {
		t.Fatalf("reauthenticate: %d %v", status, fresh)
	}
	if status, _ := l.post("/v1/session", "", map[string]string{"refreshToken": full["refreshToken"].(string)}); status != http.StatusUnauthorized {
		t.Fatalf("the confirmed-over session survived: %d", status)
	}
	if status, result := l.post("/v1/account/mfa/remove", fresh["accessToken"].(string), map[string]string{"factorId": factor}); status != http.StatusOK || result["removed"] != true {
		t.Fatalf("remove: %d %v", status, result)
	}
	if mfaOf(l.signIn(email, password)) != nil {
		t.Fatal("a removed factor is still required")
	}

	// Session controls: other devices, then every device.
	one, two := l.signIn(email, password), l.signIn(email, password)
	if status, _ := l.post("/v1/account/sessions/revoke", two["accessToken"].(string), map[string]string{"scope": "others"}); status != http.StatusOK {
		t.Fatalf("revoke others: %d", status)
	}
	if status, _ := l.post("/v1/session", "", map[string]string{"refreshToken": one["refreshToken"].(string)}); status != http.StatusUnauthorized {
		t.Fatalf("another device survived: %d", status)
	}
	if status, _ := l.call(http.MethodGet, "/v1/me", two["accessToken"].(string), nil); status != http.StatusOK {
		t.Fatalf("this device was signed out: %d", status)
	}
	if status, _ := l.post("/v1/account/sessions/revoke", two["accessToken"].(string), map[string]string{"scope": "global"}); status != http.StatusOK {
		t.Fatalf("revoke everywhere: %d", status)
	}
	if status, _ := l.call(http.MethodGet, "/v1/me", two["accessToken"].(string), nil); status != http.StatusUnauthorized {
		t.Fatalf("this device survived signing out everywhere: %d", status)
	}

	// Recovery: a reset link proves the email, not the authenticator, so the code is still required.
	signedIn := l.signIn(email, password)
	_, enrolled = l.post("/v1/account/mfa/enroll", signedIn["accessToken"].(string), map[string]string{})
	secret = enrolled["secret"].(string)
	if status, _ := l.post("/v1/account/mfa/verify", signedIn["accessToken"].(string), map[string]string{"factorId": enrolled["factorId"].(string), "code": l.code(secret)}); status != http.StatusOK {
		t.Fatalf("re-enroll: %d", status)
	}
	_, seen := l.link(email, "signup", 0)
	l.post("/v1/account/recover", "", map[string]string{"email": email})
	recovery, _ := l.link(email, "recovery", seen)
	_, reset := l.post("/v1/account/verify", "", map[string]string{"tokenHash": recovery, "type": "recovery"})
	resetToken := reset["accessToken"].(string)
	next := "harbour compass meadow 2027"
	if status, problem := l.post("/v1/account/password", resetToken, map[string]string{"password": next}); status != http.StatusForbidden || problem["code"] != "mfa_required" {
		t.Fatalf("reset bypassed the authenticator: %d %v", status, problem)
	}
	status, resetFull := l.post("/v1/account/mfa/verify", resetToken, map[string]string{"code": l.code(secret)})
	if status != http.StatusOK {
		t.Fatalf("reset code: %d %v", status, resetFull)
	}
	if status, result := l.post("/v1/account/password", resetFull["accessToken"].(string), map[string]string{"password": next}); status != http.StatusOK || result["changed"] != true {
		t.Fatalf("reset with code: %d %v", status, result)
	}
	if mfaOf(l.signIn(email, next)) != "required" {
		t.Fatal("the new password skipped the authenticator")
	}
}
