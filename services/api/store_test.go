package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func testID(seed int) string {
	return fmt.Sprintf("136b1460-2dcb-4ff0-9593-%012d", seed)
}

func perform(h http.Handler, method, path, token, body string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	if body != "" {
		r.Header.Set("Content-Type", "application/json")
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}

func TestWalletWithPostgres(t *testing.T) {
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
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Header.Get("Authorization") {
		case "Bearer first-person":
			fmt.Fprintf(w, `{"id":%q}`, testID(1))
		case "Bearer second-person":
			fmt.Fprintf(w, `{"id":%q}`, testID(2))
		case "Bearer missing-revisions":
			fmt.Fprintf(w, `{"id":%q}`, testID(3))
		default:
			w.WriteHeader(http.StatusUnauthorized)
		}
	}))
	t.Cleanup(remote.Close)
	auth, err := newAuthenticator(remote.URL, "test-key", "")
	if err != nil {
		t.Fatal(err)
	}
	h := server{auth: auth, store: walletStore{pool: pool}}.handler()
	if health := perform(h, http.MethodGet, "/healthz", "", ""); health.Code != http.StatusOK {
		t.Fatalf("database health %d: %s", health.Code, health.Body.String())
	}

	submit := func(token string, id int, version int64, operation string) *httptest.ResponseRecorder {
		body := fmt.Sprintf(`{"id":%q,"expectedVersion":%d,%s}`, testID(id), version, operation)
		return perform(h, http.MethodPost, "/v1/wallet/mutations", token, body)
	}
	check := func(response *httptest.ResponseRecorder, wantVersion int64, wantBalances ...string) wallet {
		t.Helper()
		if response.Code != http.StatusOK {
			t.Fatalf("wallet %d: %s", response.Code, response.Body.String())
		}
		var got wallet
		if err := json.Unmarshal(response.Body.Bytes(), &got); err != nil {
			t.Fatal(err)
		}
		if got.Version != wantVersion || len(got.Accounts) != len(wantBalances) || got.Accounts == nil || got.Entries == nil {
			t.Fatalf("wallet version and accounts %+v", got)
		}
		for i, balance := range wantBalances {
			if got.Accounts[i].Balance != balance {
				t.Errorf("account %s balance %s, want %s", got.Accounts[i].Name, got.Accounts[i].Balance, balance)
			}
		}
		return got
	}
	problem := func(t *testing.T, response *httptest.ResponseRecorder, wantStatus int, wantCode string) {
		t.Helper()
		var body struct{ Code string }
		if err := json.Unmarshal(response.Body.Bytes(), &body); err != nil {
			t.Fatal(err)
		}
		if body.Code != wantCode || response.Code != wantStatus {
			t.Fatalf("problem %d %s, want %d %s", response.Code, body.Code, wantStatus, wantCode)
		}
	}

	const tenant = "first-person"
	snapshot := func() *httptest.ResponseRecorder { return perform(h, http.MethodGet, "/v1/wallet", tenant, "") }
	check(snapshot(), 0)
	firstAccount := `"kind":"account","accountKind":"chequing","name":"Chequing","amount":"100.10","date":"2026-03-08"`
	check(submit(tenant, 31, 0, firstAccount), 1, "100.10")
	check(submit(tenant, 32, 1, `"kind":"account","accountKind":"credit","name":"Credit","amount":"-30","date":"2026-03-08"`), 2, "100.10", "-30.00")
	check(submit(tenant, 33, 2, `"kind":"account","accountKind":"savings","currency":"USD","name":"USD"`), 3, "100.10", "-30.00", "0.00")
	transfer := fmt.Sprintf(`"kind":"transfer","accountId":%q,"counterpartyId":%q,"description":"Card payment","amount":"20.20","date":"2026-03-08"`,
		testID(31), testID(32))
	invalidTransfer := strings.Replace(transfer, testID(32), testID(33), 1)
	problem(t, submit(tenant, 41, 3, invalidTransfer), http.StatusBadRequest, "invalid_request")
	check(snapshot(), 3, "100.10", "-30.00", "0.00")
	check(submit(tenant, 41, 3, transfer), 4, "79.90", "-9.80", "0.00")

	expense := fmt.Sprintf(`"kind":"expense","accountId":%q,"description":"Groceries","amount":"0.10","date":"2026-11-01"`, testID(32))
	check(submit(tenant, 42, 4, expense), 5, "79.90", "-9.90", "0.00")
	check(submit(tenant, 42, 4, expense), 5, "79.90", "-9.90", "0.00")
	problem(t, submit(tenant, 42, 4, strings.Replace(expense, "Groceries", "Altered", 1)),
		http.StatusConflict, "idempotency_conflict")
	problem(t, submit(tenant, 43, 4, expense), http.StatusConflict, "version_conflict")

	reversal := fmt.Sprintf(`"kind":"reverse","entryId":%q,"date":"2026-11-01"`, testID(42))
	problem(t, submit(tenant, 43, 5, strings.Replace(reversal, "2026-11-01", "2026-10-31", 1)),
		http.StatusBadRequest, "invalid_request")
	reversed := check(submit(tenant, 43, 5, reversal), 6, "79.90", "-9.80", "0.00")
	if len(reversed.Entries) != 5 || reversed.Entries[0].ReversalOf != testID(42) {
		t.Fatal("missing reversal provenance", reversed.Entries)
	}
	problem(t, submit(tenant, 44, 6, reversal), http.StatusConflict, "already_reversed")
	check(perform(h, http.MethodGet, "/v1/wallet", "second-person", ""), 0)
	problem(t, submit("second-person", 42, 0, expense), http.StatusNotFound, "not_found")
	check(submit("second-person", 31, 0, firstAccount), 1, "100.10")
	check(snapshot(), 6, "79.90", "-9.80", "0.00")

	const raceRequests = 8
	runRace := func(first int, duplicate bool, expectedVersion int64) int {
		t.Helper()
		results := make(chan *httptest.ResponseRecorder, raceRequests)
		for i := range raceRequests {
			id := first + i
			if duplicate {
				id = first
			}
			go func() { results <- submit(tenant, id, expectedVersion, expense) }()
		}
		successes := 0
		for range raceRequests {
			response := <-results
			if response.Code == http.StatusOK {
				successes++
			} else {
				problem(t, response, http.StatusConflict, "version_conflict")
			}
		}
		return successes
	}
	if got := runRace(50, false, 6); got != 1 {
		t.Fatalf("different concurrent mutation successes = %d", got)
	}
	if got := runRace(60, true, 7); got != raceRequests {
		t.Fatalf("duplicate concurrent mutation successes = %d", got)
	}
	result := check(snapshot(), 8, "79.90", "-10.00", "0.00")
	if len(result.Entries) != 7 {
		t.Fatalf("wrong number of entries after duplicate retries: %d", len(result.Entries))
	}

	cursor := perform(h, http.MethodGet, "/v1/wallet/changes?after=2", tenant, "")
	if cursor.Code != http.StatusOK || cursor.Body.String() != "{\"version\":8,\"changed\":true}\n" {
		t.Fatalf("unexpected change cursor %d %s", cursor.Code, cursor.Body.String())
	}
	cursor = perform(h, http.MethodGet, "/v1/wallet/changes?after=8", tenant, "")
	if cursor.Code != http.StatusOK || cursor.Body.String() != "{\"version\":8,\"changed\":false}\n" {
		t.Fatalf("unexpected current cursor %d %s", cursor.Code, cursor.Body.String())
	}
	income := fmt.Sprintf(`"kind":"income","accountId":%q,"description":"Pay","amount":"1.10","date":"2026-11-01"`, testID(31))
	check(submit(tenant, 70, 8, income), 9, "81.00", "-10.00", "0.00")
	reverseTransfer := fmt.Sprintf(`"kind":"reverse","entryId":%q,"date":"2026-11-01"`, testID(41))
	result = check(submit(tenant, 71, 9, reverseTransfer), 10, "101.20", "-30.20", "0.00")
	if item := result.Entries[0]; item.ReversalOf != testID(41) || item.AccountID != testID(31) ||
		item.CounterpartyID != testID(32) || item.Amount != "20.20" {
		t.Fatal("transfer reversal lost its original account direction", item)
	}
	reverseOpening := fmt.Sprintf(`"kind":"reverse","entryId":%q,"date":"2026-11-01"`, testID(32))
	result = check(submit(tenant, 72, 10, reverseOpening), 11, "101.20", "-0.20", "0.00")
	if item := result.Entries[0]; item.ReversalOf != testID(32) || item.Amount != "-30.00" {
		t.Fatal("negative opening reversal lost its sign", item)
	}

	const scenarioPath = "/v1/scenarios/preview"
	preview := `{"currency":"CAD","anchorDate":"2026-03-08","days":7,"branches":[
		{"id":"base","name":"Base","events":[]},
		{"id":"purchase","name":"Major purchase","events":[
			{"date":"2026-03-09","direction":"expense","description":"Purchase","amount":"80.00"}
		]}
	]}`
	requestPreview := func(token, body string) scenarioPreview {
		t.Helper()
		response := perform(h, http.MethodPost, scenarioPath, token, body)
		if response.Code != http.StatusOK {
			t.Fatalf("forecast %d: %s", response.Code, response.Body.String())
		}
		var result scenarioPreview
		if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	problem(t, perform(h, http.MethodPost, scenarioPath, "", preview), http.StatusUnauthorized, "unauthorized")
	problem(t, perform(h, http.MethodPost, scenarioPath, tenant, strings.Replace(preview, `"days":7`, `"days":6`, 1)),
		http.StatusBadRequest, "invalid_request")

	expected := requestPreview(tenant, preview)
	if expected.WalletVersion != 11 || expected.OpeningBalance != "79.90" ||
		expected.Branches[0].EndingBalance != "79.90" || expected.Branches[1].EndingBalance != "-0.10" {
		t.Fatal("forecast did not use exact cash as of historical anchor, excluding credit", expected)
	}
	if competing := requestPreview("second-person", preview); competing.OpeningBalance != "100.10" ||
		competing.WalletVersion != 1 {
		t.Fatal("forecast base was not isolated by tenant", competing)
	}
	check(snapshot(), 11, "101.20", "-0.20", "0.00")
	futureDate := time.Now().UTC().AddDate(1, 0, 0).Format(time.DateOnly)
	check(submit(tenant, 73, 11, strings.Replace(income, "2026-11-01", futureDate, 1)), 12, "102.30", "-0.20", "0.00")
	futurePreview := fmt.Sprintf(`{"currency":"CAD","anchorDate":%q,"days":7,"branches":[
		{"id":"base","name":"Base","events":[]}
	]}`, futureDate)
	if forecast := requestPreview(tenant, futurePreview); forecast.OpeningBalance != "101.20" || forecast.WalletVersion != 12 {
		t.Fatal("future-dated real ledger effects were included in the forecast", forecast)
	}
	check(snapshot(), 12, "102.30", "-0.20", "0.00")

	const reconciliationPath = "/v1/wallet/reconciliation/preview"
	reconcileBody := func(account int, date, balance string) string {
		return fmt.Sprintf(`{"accountId":%q,"date":%q,"statementBalance":%q}`, testID(account), date, balance)
	}
	for _, fixture := range []struct {
		token, date, statement, ledger, difference, currency string
		account                                              int
		version                                              int64
	}{
		{tenant, "2026-03-08", "80.00", "79.90", "0.10", "CAD", 31, 12},
		{tenant, "2026-03-08", "-10.00", "-9.80", "-0.20", "CAD", 32, 12},
		{tenant, "2026-11-01", "-0.20", "-0.20", "0.00", "CAD", 32, 12},
		{tenant, "2026-11-01", "101.20", "101.20", "0.00", "CAD", 31, 12},
		{tenant, "2026-11-01", "0.00", "0.00", "0.00", "USD", 33, 12},
		{"second-person", "2026-03-08", "80.00", "100.10", "-20.10", "CAD", 31, 1},
	} {
		response := perform(h, http.MethodPost, reconciliationPath, fixture.token,
			reconcileBody(fixture.account, fixture.date, fixture.statement))
		if response.Code != http.StatusOK {
			t.Fatalf("statement comparison %d: %s", response.Code, response.Body.String())
		}
		var preview reconciliationPreview
		if err := json.Unmarshal(response.Body.Bytes(), &preview); err != nil {
			t.Fatal(err)
		}
		if preview.AccountID != testID(fixture.account) || preview.Date != fixture.date ||
			preview.Currency != fixture.currency || preview.StatementBalance != fixture.statement ||
			preview.LedgerBalance != fixture.ledger || preview.Difference != fixture.difference ||
			preview.WalletVersion != fixture.version || preview.CalculationVersion != "account-reconciliation-v1" {
			t.Fatalf("incorrect statement comparison: %+v for %+v", preview, fixture)
		}
	}
	problem(t, perform(h, http.MethodPost, reconciliationPath, "", reconcileBody(31, "2026-03-08", "80.00")),
		http.StatusUnauthorized, "unauthorized")
	problem(t, perform(h, http.MethodPost, reconciliationPath, "second-person", reconcileBody(32, "2026-03-08", "0.00")),
		http.StatusNotFound, "not_found")
	for _, body := range []string{
		reconcileBody(31, "2026-02-29", "0.00"),
		reconcileBody(31, futureDate, "0.00"),
		reconcileBody(31, "2026-03-08", "0.001"),
	} {
		problem(t, perform(h, http.MethodPost, reconciliationPath, tenant, body), http.StatusBadRequest, "invalid_request")
	}
	expectedWallet := check(snapshot(), 12, "102.30", "-0.20", "0.00")
	t.Run("incremental feed", func(t *testing.T) {
		const feedPath = "/v1/wallet/feed"
		feed := func(token, suffix string) walletFeed {
			t.Helper()
			response := perform(h, http.MethodGet, feedPath+suffix, token, "")
			if response.Code != http.StatusOK {
				t.Fatalf("feed %d: %s", response.Code, response.Body.String())
			}
			var page walletFeed
			if err := json.Unmarshal(response.Body.Bytes(), &page); err != nil {
				t.Fatal(err)
			}
			if page.Accounts == nil || page.Entries == nil {
				t.Fatal("feed returned null arrays", page)
			}
			return page
		}

		problem(t, perform(h, http.MethodGet, feedPath+"?after=0", "", ""), http.StatusUnauthorized, "unauthorized")
		for _, query := range []string{"", "?after=-1", "?after=9007199254740992", "?after=1&after=2",
			"?after=0&limit=0", "?after=0&limit=101", "?after=0&limit=", "?after=0&limit=1&limit=2"} {
			problem(t, perform(h, http.MethodGet, feedPath+query, tenant, ""), http.StatusBadRequest, "invalid_request")
		}
		problem(t, perform(h, http.MethodGet, feedPath+"?after=13", tenant, ""), http.StatusConflict, "cursor_ahead")
		problem(t, perform(h, http.MethodGet, feedPath+"?after=2", "second-person", ""), http.StatusConflict, "cursor_ahead")
		if other := feed("second-person", "?after=0"); other.Version != 1 || other.FromVersion != 0 ||
			other.HasMore || len(other.Accounts) != 1 || other.Accounts[0].Balance != "100.10" ||
			len(other.Entries) != 1 || other.Entries[0].ID != testID(31) {
			t.Fatal("feed mixed tenant histories with matching account IDs", other)
		}

		if first := feed(tenant, "?after=0&limit=1"); !first.HasMore || first.FromVersion != 0 || first.Version != 1 ||
			len(first.Accounts) != 1 || first.Accounts[0].Balance != "100.10" || len(first.Entries) != 1 {
			t.Fatal("first page included changes committed later", first)
		}
		if emptyAccount := feed(tenant, "?after=2&limit=1"); emptyAccount.Version != 3 ||
			len(emptyAccount.Accounts) != 1 || emptyAccount.Accounts[0].Balance != "0.00" || len(emptyAccount.Entries) != 0 {
			t.Fatal("feed omitted the account without a journal entry", emptyAccount)
		}
		if transfer := feed(tenant, "?after=3&limit=1"); transfer.Version != 4 ||
			len(transfer.Accounts) != 2 || transfer.Accounts[0].Balance != "79.90" ||
			transfer.Accounts[1].Balance != "-9.80" || len(transfer.Entries) != 1 {
			t.Fatal("feed failed to update both transfer balances", transfer)
		}

		for _, limit := range []int{1, 2, 5, maxFeedPage} {
			var merged wallet
			positions := map[string]int{}
			seenEntries := map[string]bool{}
			for merged.Version < expectedWallet.Version {
				page := feed(tenant, fmt.Sprintf("?after=%d&limit=%d", merged.Version, limit))
				end := min(expectedWallet.Version, merged.Version+int64(limit))
				if page.FromVersion != merged.Version || page.Version != end || page.HasMore != (end < expectedWallet.Version) {
					t.Fatal("feed cursor skipped or repeated a revision", page)
				}
				seenAccounts := map[string]bool{}
				for _, account := range page.Accounts {
					if seenAccounts[account.ID] {
						t.Fatal("feed repeated an account within the page", account)
					}
					seenAccounts[account.ID] = true
					if i, ok := positions[account.ID]; ok {
						merged.Accounts[i] = account
					} else {
						positions[account.ID] = len(merged.Accounts)
						merged.Accounts = append(merged.Accounts, account)
					}
				}
				for _, entry := range page.Entries {
					if seenEntries[entry.ID] {
						t.Fatal("feed repeated an entry across revisions", entry)
					}
					seenEntries[entry.ID] = true
				}
				merged.Entries = append(page.Entries, merged.Entries...)
				slices.SortStableFunc(merged.Entries, func(a, b entry) int { return strings.Compare(b.Date, a.Date) })
				merged.Version = page.Version
			}
			if !slices.Equal(merged.Accounts, expectedWallet.Accounts) || !slices.Equal(merged.Entries, expectedWallet.Entries) {
				t.Fatalf("merging pages of %d did not reproduce the snapshot: merged=%+v snapshot=%+v", limit, merged, expectedWallet)
			}
		}
		if empty := feed(tenant, "?after=12"); empty.Version != 12 || empty.FromVersion != 12 ||
			empty.HasMore || len(empty.Accounts) != 0 || len(empty.Entries) != 0 {
			t.Fatal("up-to-date feed returned data", empty)
		}

		tx, err := (walletStore{pool: pool}).begin(ctx, testID(3), pgx.TxOptions{})
		if err != nil {
			t.Fatal(err)
		}
		defer tx.Rollback(ctx)
		if _, err = tx.Exec(ctx, "insert into barya.wallet_state (user_id) values ($1)", testID(3)); err != nil {
			t.Fatal(err)
		}
		if _, err = tx.Exec(ctx, "update barya.wallet_state set version = 1 where user_id = $1", testID(3)); err != nil {
			t.Fatal(err)
		}
		if err = tx.Commit(ctx); err != nil {
			t.Fatal(err)
		}
		problem(t, perform(h, http.MethodGet, feedPath+"?after=0", "missing-revisions", ""), http.StatusServiceUnavailable, "unavailable")
	})
}
