package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"time"

	"github.com/jackc/pgx/v5"
)

// Data export and account deletion. An export returns every stored row of the account at one wallet version; a
// deletion ends every session, erases the wallet through barya.erase_wallet() and then deletes the Supabase Auth user.

// exportTables lists every table in the barya schema with its row order; a database test fails when a table is missing.
var exportTables = []struct{ name, order string }{
	{"wallet_state", "user_id"},
	{"accounts", "created_at, id"},
	{"mutations", "version"},
	{"journal", "effective_on, id"},
	{"employments", "valid_from, id"},
	{"shifts", "valid_from, id"},
	{"obligations", "valid_from, id"},
	{"earnings", "valid_from, id"},
	{"paycheque_links", "valid_from, id"},
	{"pay_statements", "valid_from, id"},
	{"scenarios", "valid_from, id"},
	{"settings", "valid_from, id"},
	{"savings_goals", "valid_from, id"},
}

type accountExport struct {
	Format     string `json:"format"`
	ExportedAt string `json:"exportedAt"`
	User       struct {
		ID    string `json:"id"`
		Email string `json:"email,omitempty"`
	} `json:"user"`
	Version int64                      `json:"version"`
	Tables  map[string]json.RawMessage `json:"tables"`
}

func (s walletStore) export(ctx context.Context, userID string) (int64, map[string]json.RawMessage, error) {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return 0, nil, err
	}
	defer tx.Rollback(ctx)
	version, err := readVersion(ctx, tx)
	if err != nil {
		return 0, nil, err
	}
	tables := make(map[string]json.RawMessage, len(exportTables))
	for _, table := range exportTables {
		var rows string
		// Table names and orders are the constants above, never request input.
		query := fmt.Sprintf(`select coalesce(jsonb_agg(to_jsonb(t) - 'user_id' - 'request_digest' order by %s), '[]')::text
			from barya.%s t where t.user_id = $1`, table.order, table.name)
		if err := tx.QueryRow(ctx, query, userID).Scan(&rows); err != nil {
			return 0, nil, err
		}
		tables[table.name] = json.RawMessage(rows)
	}
	return version, tables, tx.Commit(ctx)
}

func (s walletStore) erase(ctx context.Context, userID string) error {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{})
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if _, err = tx.Exec(ctx, "select barya.erase_wallet()"); err != nil {
		return err
	}
	if err = tx.Commit(ctx); err != nil {
		return err
	}
	sentinelResults.mu.Lock()
	delete(sentinelResults.entries, userID)
	sentinelResults.mu.Unlock()
	return nil
}

func (s server) exportAccount(w http.ResponseWriter, r *http.Request, identity user) {
	version, tables, err := s.store.export(r.Context(), identity.ID)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	result := accountExport{Format: "barya-export-1", ExportedAt: time.Now().UTC().Format(time.RFC3339), Version: version, Tables: tables}
	result.User.ID, result.User.Email = identity.ID, identity.Email
	writeJSON(w, http.StatusOK, result)
}

// deleteAccount needs a recent sign-in, and the authenticator code through `authorized`. Sessions end before the
// erase so no other device can write during it. When Supabase cannot delete the user afterwards, the empty account
// remains and the person can sign in and repeat the request.
func (s server) deleteAccount(w http.ResponseWriter, r *http.Request, identity user) {
	var input struct {
		Confirm string `json:"confirm"`
	}
	if !readJSON(w, r, &input, 1<<10) {
		return
	}
	if input.Confirm != "delete" {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "Confirm that you want to delete your account.")
		return
	}
	if identity.Demo || s.auth.secretKey == "" {
		writeProblem(w, http.StatusServiceUnavailable, "deletion_unavailable", "Account deletion is unavailable on this server.")
		return
	}
	if !s.auth.recent(identity) {
		writeAccountError(w, errStale)
		return
	}
	token, _ := bearerToken(r.Header.Get("Authorization"))
	if err := s.auth.call(r.Context(), http.MethodPost, "/logout?scope=global", token, "", nil, nil); err != nil {
		writeAuthError(w, err)
		return
	}
	if err := s.store.erase(r.Context(), identity.ID); err != nil {
		writeStoreError(w, err)
		return
	}
	if err := s.auth.deleteUser(r.Context(), identity.ID); err != nil {
		slog.Error("account wallet erased; deleting the sign-in failed")
		writeProblem(w, http.StatusServiceUnavailable, "deletion_incomplete",
			"Your wallet was erased, but Barya could not finish deleting your sign-in. Sign in again and repeat the deletion.")
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"deleted": true})
}

// deleteUser removes the Supabase Auth user, its sessions and authenticators with the secret key. A user that is
// already gone counts as deleted, so a repeated request completes.
func (a authenticator) deleteUser(ctx context.Context, userID string) error {
	if a.secretKey == "" || !uuidPattern.MatchString(userID) {
		return errAuthUnavailable
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodDelete, a.baseURL+"/auth/v1/admin/users/"+userID, nil)
	if err != nil {
		return errAuthUnavailable
	}
	request.Header.Set("apikey", a.secretKey)
	request.Header.Set("Accept", "application/json")
	response, err := a.client.Do(request)
	if err != nil {
		return errAuthUnavailable
	}
	defer response.Body.Close()
	switch response.StatusCode {
	case http.StatusOK, http.StatusNoContent:
		return nil
	case http.StatusNotFound:
		var problem struct {
			Code string `json:"error_code"`
		}
		if json.NewDecoder(io.LimitReader(response.Body, 4096)).Decode(&problem) == nil && problem.Code == "user_not_found" {
			return nil
		}
	}
	return errAuthUnavailable
}
