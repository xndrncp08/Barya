package main

import (
	"context"
	"errors"
	"net/http"
	"net/url"
	"strconv"

	"github.com/jackc/pgx/v5"
)

const maxFeedPage = 100

var errCursorAhead = errors.New("wallet feed cursor is ahead of the server")

type walletFeed struct {
	FromVersion int64     `json:"fromVersion"`
	Version     int64     `json:"version"`
	HasMore     bool      `json:"hasMore"`
	Accounts    []account `json:"accounts"`
	Entries     []entry   `json:"entries"`
	// PlanChanges counts plan mutations in the page; Plans is then the complete plan state at Version.
	PlanChanges int64  `json:"planChanges"`
	Plans       *plans `json:"plans,omitempty"`
}

func (s server) walletFeed(w http.ResponseWriter, r *http.Request, identity user) {
	query, err := url.ParseQuery(r.URL.RawQuery)
	after, cursorErr := strconv.ParseInt(query.Get("after"), 10, 64)
	if err != nil || cursorErr != nil || after < 0 || after > maxVersion || len(query["after"]) != 1 {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "supply one valid after cursor")
		return
	}
	limit := int64(maxFeedPage)
	if values := query["limit"]; len(values) != 0 {
		limit, err = strconv.ParseInt(values[0], 10, 64)
		if err != nil || limit < 1 || limit > maxFeedPage || len(values) != 1 {
			writeProblem(w, http.StatusBadRequest, "invalid_request", "limit must be an integer from 1 to 100")
			return
		}
	}
	result, err := s.store.feed(r.Context(), identity.ID, after, limit)
	if errors.Is(err, errCursorAhead) {
		writeProblem(w, http.StatusConflict, "cursor_ahead", "the saved wallet revision is ahead of the server")
		return
	}
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func (s walletStore) feed(ctx context.Context, userID string, after, limit int64) (walletFeed, error) {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return walletFeed{}, err
	}
	defer tx.Rollback(ctx)
	current, err := readVersion(ctx, tx)
	if err != nil {
		return walletFeed{}, err
	}
	if after > current {
		return walletFeed{}, errCursorAhead
	}

	end := min(current, after+limit)
	result := walletFeed{
		FromVersion: after, Version: end, HasMore: end < current,
		Accounts: []account{}, Entries: []entry{},
	}
	if after == end {
		return result, tx.Commit(ctx)
	}

	var count int64
	err = tx.QueryRow(ctx, `
		select count(*) from barya.mutations where user_id = $1 and version > $2 and version <= $3
	`, userID, after, end).Scan(&count)
	if err != nil {
		return walletFeed{}, err
	}
	if count != end-after {
		return walletFeed{}, errors.New("wallet feed has missing revisions")
	}
	result.Accounts, err = readAffectedAccounts(ctx, tx, userID, after, end)
	if err != nil {
		return walletFeed{}, err
	}
	result.Entries, err = readEntries(ctx, tx, userID, after, end)
	if err != nil {
		return walletFeed{}, err
	}
	if err = tx.QueryRow(ctx, `select count(*) from barya.mutations where user_id = $1 and version > $2
		and version <= $3 and kind in ('employment', 'shift', 'obligation', 'earning', 'reconciliation', 'statement', 'scenario', 'goal', 'alert', 'preferences', 'automation', 'autopilot', 'retire')`, userID, after, end).Scan(&result.PlanChanges); err != nil {
		return walletFeed{}, err
	}
	if result.PlanChanges > 0 {
		current, err := readPlans(ctx, tx, userID, end)
		if err != nil {
			return walletFeed{}, err
		}
		result.Plans = &current
	}
	return result, tx.Commit(ctx)
}

func readAffectedAccounts(ctx context.Context, tx pgx.Tx, userID string, after, end int64) ([]account, error) {
	// shortcut: sum historical postings for affected accounts, materialize versioned balances if lookup time dominates.
	rows, err := tx.Query(ctx, `
		with page as (
			select m.id, m.kind, j.debit_id, j.credit_id
			from barya.mutations m left join barya.journal j using (user_id, id)
			where m.user_id = $1 and m.version > $2 and m.version <= $3
		), affected as (
			select id from page where kind = 'account'
			union select debit_id from page
			union select credit_id from page
		)
		select a.id::text, a.name, a.kind, a.currency, (coalesce(b.balance, 0) * 0.01)::text
		from affected
		join barya.accounts a on a.user_id = $1 and a.id = affected.id
		left join barya.mutations created on created.user_id = a.user_id and created.id = a.id
		cross join lateral (
			select sum(delta) as balance from (
				select abs(j.amount_minor) as delta
				from barya.journal j join barya.mutations m using (user_id, id)
				where j.user_id = a.user_id and j.debit_id = a.id and m.version <= $3
				union all
				select -abs(j.amount_minor)
				from barya.journal j join barya.mutations m using (user_id, id)
				where j.user_id = a.user_id and j.credit_id = a.id and m.version <= $3
			) postings
		) b
		where a.kind in ('cash', 'chequing', 'savings', 'credit')
		order by created.version nulls first, a.created_at, a.id
	`, userID, after, end)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanAccount)
}
