package main

import (
	"context"
	"fmt"
	"net/http"
	"testing"
	"time"
)

// TestAccountDeletionAgainstSupabase deletes a real account with two-step verification on: the wallet rows, the
// sign-in and every session go. It needs hosted mode, where the API reaches a Supabase database.
func TestAccountDeletionAgainstSupabase(t *testing.T) {
	l := newLocalAuth(t, defaultRecentWindow)
	if l.pool == nil {
		t.Skip("set BARYA_HOSTED_DATABASE_URL to the runtime login on a Supabase database with Barya's migrations")
	}
	email, password := fmt.Sprintf("erase-%d@barya.test", time.Now().UnixNano()), "orbit lantern river 2026"
	l.confirmedAccount(email, password)
	first := l.signIn(email, password)
	token, owner := first["accessToken"].(string), first["user"].(map[string]any)["id"].(string)
	_, enrolled := l.post("/v1/account/mfa/enroll", token, map[string]string{})
	status, stepped := l.post("/v1/account/mfa/verify", token, map[string]any{"factorId": enrolled["factorId"], "code": l.code(enrolled["secret"].(string))})
	if status != http.StatusOK {
		t.Fatalf("verify: %d %v", status, stepped)
	}
	other := l.signIn(email, password)["accessToken"].(string)
	token = stepped["accessToken"].(string)
	if status, wallet := l.post("/v1/wallet/mutations", token, map[string]any{"id": testID(9500), "expectedVersion": 0,
		"kind": "account", "accountKind": "cash", "name": "Wallet", "amount": "25.00", "date": "2026-12-01"}); status != http.StatusOK {
		t.Fatalf("mutation: %d %v", status, wallet)
	}
	if status, exported := l.call(http.MethodGet, "/v1/account/export", token, nil); status != http.StatusOK || exported["version"] != float64(1) {
		t.Fatalf("export: %d %v", status, exported)
	}

	// A session that has not used the authenticator cannot delete the account.
	if status, problem := l.post("/v1/account/delete", other, map[string]string{"confirm": "delete"}); status != http.StatusForbidden || problem["code"] != "mfa_required" {
		t.Fatalf("delete without the code: %d %v", status, problem)
	}
	if status, result := l.post("/v1/account/delete", token, map[string]string{"confirm": "delete"}); status != http.StatusOK || result["deleted"] != true {
		t.Fatalf("delete: %d %v", status, result)
	}
	for _, session := range []string{token, other} {
		if status, _ := l.call(http.MethodGet, "/v1/me", session, nil); status != http.StatusUnauthorized {
			t.Errorf("a session of the deleted account answered %d", status)
		}
	}
	if status, _ := l.post("/v1/session", "", map[string]string{"email": email, "password": password}); status != http.StatusUnauthorized {
		t.Errorf("the deleted account still signs in: %d", status)
	}
	version, tables, err := walletStore{pool: l.pool}.export(context.Background(), owner)
	if err != nil {
		t.Fatal(err)
	}
	for name, rows := range tables {
		if string(rows) != "[]" {
			t.Errorf("%s keeps rows of the deleted account: %s", name, rows)
		}
	}
	if version != 0 {
		t.Errorf("the deleted wallet reports version %d", version)
	}
}
