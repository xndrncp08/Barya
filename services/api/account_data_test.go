package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

// TestExportAndEraseWithPostgres fills two wallets, exports one, erases it, and checks the other is untouched.
func TestExportAndEraseWithPostgres(t *testing.T) {
	databaseURL := os.Getenv("BARYA_TEST_DATABASE_URL")
	if databaseURL == "" {
		t.Skip("run supabase/tests/local-postgres.sh for the isolated database tests")
	}
	ctx := context.Background()
	config, err := pgxpool.ParseConfig(databaseURL)
	if err != nil {
		t.Fatal("invalid test database configuration")
	}
	config.ConnConfig.DefaultQueryExecMode = pgx.QueryExecModeExec
	pool, err := pgxpool.NewWithConfig(ctx, config)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	leaving, staying := testID(9001), testID(9002)
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Header.Get("Authorization") {
		case "Bearer leaving":
			fmt.Fprintf(w, `{"id":%q,"email":"leaving@barya.test"}`, leaving)
		case "Bearer staying":
			fmt.Fprintf(w, `{"id":%q}`, staying)
		default:
			w.WriteHeader(http.StatusUnauthorized)
		}
	}))
	t.Cleanup(remote.Close)
	auth, err := newAuthenticator(remote.URL, "test-key", "")
	if err != nil {
		t.Fatal(err)
	}
	store := walletStore{pool: pool}
	h := server{auth: auth, store: store}.handler()

	// Every kind of record the API writes in ordinary use, history included (a retired bill keeps its closed row).
	fill := func(token string, seed int) {
		t.Helper()
		version := int64(0)
		submit := func(operation string) {
			t.Helper()
			body := fmt.Sprintf(`{"id":%q,"expectedVersion":%d,%s}`, testID(seed+int(version)), version, operation)
			if response := perform(h, http.MethodPost, "/v1/wallet/mutations", token, body); response.Code != http.StatusOK {
				t.Fatalf("mutation %d: %d %s", version, response.Code, response.Body.String())
			}
			version++
		}
		// An account takes the ID of the mutation that opens it.
		account, job := testID(seed), testID(seed+52)
		submit(`"kind":"account","accountKind":"chequing","name":"Pay","amount":"500.00","date":"2026-12-01"`)
		submit(`"kind":"account","accountKind":"credit","name":"Card","amount":"-40.00","date":"2026-12-01"`)
		submit(fmt.Sprintf(`"kind":"expense","accountId":%q,"description":"Groceries","amount":"12.34","date":"2026-12-02"`, account))
		submit(fmt.Sprintf(`"kind":"employment","employment":{"id":%q,"name":"Synthetic Grocer","accountId":%q,
			"hourlyRate":"20","frequency":"biweekly","periodEnd":"2026-11-28","payDelayDays":6,"vacationPayPercent":"0"}`, job, account))
		submit(fmt.Sprintf(`"kind":"shift","shifts":[{"id":%q,"employmentId":%q,"date":"2026-12-01","start":"09:00","end":"17:30","breakMinutes":30}]`, testID(seed+53), job))
		submit(fmt.Sprintf(`"kind":"obligation","obligation":{"id":%q,"name":"Phone","accountId":%q,"amount":"65.00","cadence":"monthly","firstDue":"2026-10-15"}`, testID(seed+54), account))
		submit(fmt.Sprintf(`"kind":"retire","retire":{"kind":"obligation","id":%q}`, testID(seed+54)))
		submit(fmt.Sprintf(`"kind":"earning","earning":{"id":%q,"employmentId":%q,"payDate":"2026-12-15","kind":"bonus","amount":"500","description":"Bonus"}`, testID(seed+55), job))
		submit(fmt.Sprintf(`"kind":"scenario","scenario":{"id":%q,"name":"Laptop","refresh":"live","baseVersion":%d,
			"changes":[{"kind":"purchase","date":"2026-12-20","amount":"800","description":"Laptop"}]}`, testID(seed+56), version))
		submit(fmt.Sprintf(`"kind":"goal","goal":{"id":%q,"name":"Buffer","target":"20.00","startDate":"2026-12-04","deadline":"2027-01-30","priority":1,"strategy":"weekly","amount":"10.00"}`, testID(seed+57)))
		submit(`"kind":"alert","alert":{"fingerprint":"synthetic-finding","status":"dismissed"}`)
	}
	fill("leaving", 9100)
	fill("staying", 9200)

	exported := func(token string) accountExport {
		t.Helper()
		response := perform(h, http.MethodGet, "/v1/account/export", token, "")
		if response.Code != http.StatusOK {
			t.Fatalf("export %d: %s", response.Code, response.Body.String())
		}
		if strings.Contains(response.Body.String(), "user_id") || strings.Contains(response.Body.String(), "request_digest") {
			t.Fatal("an export repeats the owner column or request digests")
		}
		var result accountExport
		if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	rows := func(result accountExport, table string) []map[string]any {
		t.Helper()
		var found []map[string]any
		if err := json.Unmarshal(result.Tables[table], &found); err != nil {
			t.Fatalf("table %s: %v", table, err)
		}
		return found
	}

	// The export names every table in the schema, so a new table cannot be left out of exports or erasure.
	catalog, err := pool.Query(ctx, `select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
		where n.nspname = 'barya' and c.relkind = 'r' order by 1`)
	if err != nil {
		t.Fatal(err)
	}
	tables, err := pgx.CollectRows(catalog, pgx.RowTo[string])
	if err != nil {
		t.Fatal(err)
	}
	listed := []string{}
	for _, table := range exportTables {
		listed = append(listed, table.name)
	}
	slices.Sort(listed)
	if !slices.Equal(tables, listed) {
		t.Fatalf("exportTables %v, schema has %v", listed, tables)
	}

	before := exported("leaving")
	if before.Format != "barya-export-1" || before.User.ID != leaving || before.User.Email != "leaving@barya.test" || before.Version != 11 {
		t.Fatalf("export header %+v", before)
	}
	if _, err := time.Parse(time.RFC3339, before.ExportedAt); err != nil {
		t.Fatalf("export time %q", before.ExportedAt)
	}
	// Accounts: chequing and card, plus the equity and expense offsets their entries post against.
	for table, want := range map[string]int{"wallet_state": 1, "accounts": 4, "mutations": 11, "journal": 3, "employments": 1, "shifts": 1,
		"obligations": 1, "earnings": 1, "scenarios": 1, "savings_goals": 1, "settings": 1, "paycheque_links": 0, "pay_statements": 0} {
		if got := len(rows(before, table)); got != want {
			t.Errorf("exported %d %s rows, want %d", got, table, want)
		}
	}
	if bill := rows(before, "obligations")[0]; bill["valid_to"] == nil || bill["name"] != "Phone" {
		t.Errorf("a retired bill keeps its history in the export: %v", bill)
	}
	if versions := rows(before, "mutations"); versions[0]["version"] != float64(1) || versions[10]["version"] != float64(11) {
		t.Errorf("mutations are ordered by revision: %v … %v", versions[0], versions[10])
	}
	otherBefore := exported("staying")

	// Without an owner in scope the function refuses rather than guessing.
	err = pgx.BeginFunc(ctx, pool, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, "set local role barya_api"); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, "select barya.erase_wallet()")
		return err
	})
	var sqlError *pgconn.PgError
	if !errors.As(err, &sqlError) || sqlError.Code != "42501" {
		t.Fatalf("an unscoped erase returned %v", err)
	}

	if err := store.erase(ctx, leaving); err != nil {
		t.Fatal(err)
	}
	after := exported("leaving")
	if after.Version != 0 {
		t.Fatalf("erased wallet version %d", after.Version)
	}
	for _, table := range tables {
		if got := len(rows(after, table)); got != 0 {
			t.Errorf("%d %s rows remain after erasure", got, table)
		}
	}
	// Every row is gone, not merely hidden: the owner's tenant scope sees nothing in any table.
	for _, table := range tables {
		var count int
		err := pgx.BeginFunc(ctx, pool, func(tx pgx.Tx) error {
			if _, err := tx.Exec(ctx, "set local role barya_api"); err != nil {
				return err
			}
			if _, err := tx.Exec(ctx, "select set_config('barya.user_id', $1, true)", leaving); err != nil {
				return err
			}
			return tx.QueryRow(ctx, "select count(*) from barya."+table).Scan(&count)
		})
		if err != nil || count != 0 {
			t.Errorf("%s holds %d rows of the erased owner (%v)", table, count, err)
		}
	}
	otherAfter := exported("staying")
	for _, table := range tables {
		if string(otherAfter.Tables[table]) != string(otherBefore.Tables[table]) || otherAfter.Version != otherBefore.Version {
			t.Errorf("erasing one account changed another's %s", table)
		}
	}
	// A repeated erase finds nothing and succeeds; a fresh wallet can start over at revision 1.
	if err := store.erase(ctx, leaving); err != nil {
		t.Fatal(err)
	}
	body := fmt.Sprintf(`{"id":%q,"expectedVersion":0,"kind":"account","accountKind":"cash","name":"Wallet"}`, testID(9300))
	if response := perform(h, http.MethodPost, "/v1/wallet/mutations", "leaving", body); response.Code != http.StatusOK {
		t.Fatalf("a new wallet after erasure: %d %s", response.Code, response.Body.String())
	}
}

// erasingStore records erasures; every other storage method is unused by the deletion route.
type erasingStore struct {
	storage
	log  *[]string
	fail error
}

func (s erasingStore) erase(_ context.Context, userID string) error {
	*s.log = append(*s.log, "erase "+userID)
	return s.fail
}

// signedInAt shapes an access token as Supabase does; the stub Auth server below accepts any token.
func signedInAt(at time.Time) string {
	encode := func(value string) string { return base64.RawURLEncoding.EncodeToString([]byte(value)) }
	return encode(`{"alg":"ES256"}`) + "." + encode(fmt.Sprintf(`{"aal":"aal1","amr":[{"method":"password","timestamp":%d}]}`, at.Unix())) + ".signature"
}

func TestAccountDeletionOrder(t *testing.T) {
	owner := testID(9400)
	fresh, stale := signedInAt(time.Now().Add(-time.Minute)), signedInAt(time.Now().Add(-time.Hour))
	var log []string
	adminStatus, adminBody := http.StatusOK, `{}`
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/auth/v1/user":
			fmt.Fprintf(w, `{"id":%q,"email":"owner@barya.test"}`, owner)
		case r.Method == http.MethodPost && r.URL.Path == "/auth/v1/logout":
			log = append(log, fmt.Sprintf("logout %s own-token=%t", r.URL.Query().Get("scope"), r.Header.Get("Authorization") == "Bearer "+fresh))
			w.WriteHeader(http.StatusNoContent)
		case r.Method == http.MethodDelete && r.URL.Path == "/auth/v1/admin/users/"+owner:
			log = append(log, "delete apikey="+r.Header.Get("apikey")+" authorization="+r.Header.Get("Authorization"))
			w.WriteHeader(adminStatus)
			fmt.Fprint(w, adminBody)
		default:
			t.Errorf("unexpected Auth request %s %s", r.Method, r.URL)
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	t.Cleanup(remote.Close)
	auth, err := newAuthenticator(remote.URL, "sb_publishable_test", "")
	if err != nil {
		t.Fatal(err)
	}
	run := func(auth authenticator, fail error, token, body string) (int, string) {
		log = nil
		h := server{auth: auth, store: erasingStore{log: &log, fail: fail}}.handler()
		response := perform(h, http.MethodPost, "/v1/account/delete", token, body)
		var problem struct{ Code string }
		_ = json.Unmarshal(response.Body.Bytes(), &problem)
		return response.Code, problem.Code
	}
	confirm := `{"confirm":"delete"}`

	// Without the secret key nothing is touched.
	if status, code := run(auth, nil, fresh, confirm); status != http.StatusServiceUnavailable || code != "deletion_unavailable" || len(log) != 0 {
		t.Fatalf("no secret key: %d %s %v", status, code, log)
	}
	auth.secretKey = "sb_secret_test"
	for name, body := range map[string]string{"missing": `{}`, "wrong": `{"confirm":"yes"}`} {
		if status, _ := run(auth, nil, fresh, body); status != http.StatusBadRequest || len(log) != 0 {
			t.Errorf("%s confirmation: %d %v", name, status, log)
		}
	}
	if status, code := run(auth, nil, stale, confirm); status != http.StatusForbidden || code != "reauthentication_required" || len(log) != 0 {
		t.Fatalf("stale sign-in: %d %s %v", status, code, log)
	}

	// Sessions end, then the wallet, then the sign-in; the secret key travels only as the apikey.
	want := []string{"logout global own-token=true", "erase " + owner, "delete apikey=sb_secret_test authorization="}
	if status, _ := run(auth, nil, fresh, confirm); status != http.StatusOK || !slices.Equal(log, want) {
		t.Fatalf("deletion %d, calls %q", status, log)
	}
	// A repeated request after the sign-in is already gone completes.
	adminStatus, adminBody = http.StatusNotFound, `{"error_code":"user_not_found"}`
	if status, _ := run(auth, nil, fresh, confirm); status != http.StatusOK {
		t.Fatalf("already deleted user: %d", status)
	}
	// Any other answer leaves an erased wallet and says so.
	adminStatus, adminBody = http.StatusNotFound, `{}`
	if status, code := run(auth, nil, fresh, confirm); status != http.StatusServiceUnavailable || code != "deletion_incomplete" {
		t.Fatalf("unrecognised 404: %d %s", status, code)
	}
	adminStatus, adminBody = http.StatusInternalServerError, `{}`
	if status, code := run(auth, nil, fresh, confirm); status != http.StatusServiceUnavailable || code != "deletion_incomplete" || len(log) != 3 {
		t.Fatalf("Auth failure: %d %s %v", status, code, log)
	}
	// A failed erase stops before the sign-in is deleted.
	if status, code := run(auth, errors.New("database down"), fresh, confirm); status != http.StatusServiceUnavailable || code != "unavailable" || len(log) != 2 {
		t.Fatalf("erase failure: %d %s %v", status, code, log)
	}
}
