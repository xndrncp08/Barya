package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

var (
	errVersionConflict = errors.New("wallet version conflict")
	errKeyConflict     = errors.New("idempotency key conflict")
	errAlreadyReversed = errors.New("journal entry already reversed")
	errNotFound        = errors.New("wallet record not found")
	errCurrency        = errors.New("account currencies do not match")
	errReversalDate    = errors.New("reversal date precedes journal entry")
)

type walletStore struct {
	pool *pgxpool.Pool
}

func (s walletStore) begin(ctx context.Context, userID string, opts pgx.TxOptions) (pgx.Tx, error) {
	tx, err := s.pool.BeginTx(ctx, opts)
	if err != nil {
		return nil, err
	}
	if _, err = tx.Exec(ctx, "set local role barya_api"); err == nil {
		_, err = tx.Exec(ctx, "select set_config('barya.user_id', $1, true)", userID)
	}
	if err != nil {
		_ = tx.Rollback(ctx)
		return nil, err
	}
	return tx, nil
}

func (s walletStore) version(ctx context.Context, userID string) (int64, error) {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly})
	if err != nil {
		return 0, err
	}
	defer tx.Rollback(ctx)
	version, err := readVersion(ctx, tx)
	if err != nil {
		return 0, err
	}
	return version, tx.Commit(ctx)
}

func readVersion(ctx context.Context, tx pgx.Tx) (int64, error) {
	var version int64
	err := tx.QueryRow(ctx, "select coalesce((select version from barya.wallet_state), 0)").Scan(&version)
	return version, err
}

func (s walletStore) snapshot(ctx context.Context, userID string) (wallet, error) {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return wallet{}, err
	}
	defer tx.Rollback(ctx)
	result, err := readWallet(ctx, tx, userID)
	if err != nil {
		return wallet{}, err
	}
	return result, tx.Commit(ctx)
}

func readWallet(ctx context.Context, tx pgx.Tx, userID string) (wallet, error) {
	var result wallet
	var err error
	if result.Version, err = readVersion(ctx, tx); err != nil {
		return wallet{}, err
	}
	// shortcut: full snapshots include all entries, offer paginated initial history as ledgers grow.
	accounts, err := tx.Query(ctx, `
		with postings as (
			select debit_id as account_id, abs(amount_minor) as delta from barya.journal where user_id = $1
			union all
			select credit_id, -abs(amount_minor) from barya.journal where user_id = $1
		), balances as (
			select account_id, sum(delta) as balance from postings group by account_id
		)
		select a.id::text, a.name, a.kind, a.currency, (coalesce(b.balance, 0) * 0.01)::text
		from barya.accounts a left join balances b on b.account_id = a.id
		left join barya.mutations created on created.user_id = a.user_id and created.id = a.id
		where a.user_id = $1 and a.kind in ('cash', 'chequing', 'savings', 'credit')
		order by created.version nulls first, a.created_at, a.id`, userID)
	if err != nil {
		return wallet{}, err
	}
	result.Accounts, err = pgx.CollectRows(accounts, scanAccount)
	if err != nil {
		return wallet{}, err
	}
	if result.Entries, err = readEntries(ctx, tx, userID, 0, result.Version); err != nil {
		return wallet{}, err
	}
	result.Plans, err = readPlans(ctx, tx, userID, result.Version)
	return result, err
}

func scanAccount(row pgx.CollectableRow) (account, error) {
	var item account
	err := row.Scan(&item.ID, &item.Name, &item.Kind, &item.Currency, &item.Balance)
	return item, err
}

func readEntries(ctx context.Context, tx pgx.Tx, userID string, after, end int64) ([]entry, error) {
	entries, err := tx.Query(ctx, `
		select j.id::text, j.kind, j.description, to_char(j.effective_on, 'YYYY-MM-DD'), j.currency,
			(j.amount_minor * 0.01)::text, j.display_account_id::text,
			case when a.kind in ('cash', 'chequing', 'savings', 'credit') then a.id::text else '' end,
			coalesce(j.reversal_of::text, '')
		from barya.journal j
		join barya.mutations m on m.user_id = j.user_id and m.id = j.id
		join barya.accounts a on a.user_id = j.user_id and a.id =
			case when j.display_account_id = j.debit_id then j.credit_id else j.debit_id end
		where m.user_id = $1 and m.version > $2 and m.version <= $3
		order by j.effective_on desc, m.version desc`, userID, after, end)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(entries, func(row pgx.CollectableRow) (entry, error) {
		var item entry
		err := row.Scan(&item.ID, &item.Kind, &item.Description, &item.Date, &item.Currency,
			&item.Amount, &item.AccountID, &item.CounterpartyID, &item.ReversalOf)
		return item, err
	})
}

func (s walletStore) apply(ctx context.Context, userID string, request mutation, amount int64) (wallet, error) {
	payload, err := json.Marshal(request)
	if err != nil {
		return wallet{}, err
	}
	digest := sha256.Sum256(payload)
	tx, err := s.begin(ctx, userID, pgx.TxOptions{})
	if err != nil {
		return wallet{}, err
	}
	defer tx.Rollback(ctx)

	// A per-wallet row lock orders commits and makes the version a durable cursor.
	if _, err = tx.Exec(ctx, "insert into barya.wallet_state (user_id) values ($1) on conflict do nothing", userID); err != nil {
		return wallet{}, err
	}
	var version int64
	err = tx.QueryRow(ctx, "select version from barya.wallet_state where user_id = $1 for update", userID).Scan(&version)
	if err != nil {
		return wallet{}, err
	}

	var existing []byte
	err = tx.QueryRow(ctx, "select request_digest from barya.mutations where user_id = $1 and id = $2", userID, request.ID).Scan(&existing)
	switch {
	case err == nil:
		if !bytes.Equal(existing, digest[:]) {
			return wallet{}, errKeyConflict
		}
	case !errors.Is(err, pgx.ErrNoRows):
		return wallet{}, err
	default:
		if version != *request.ExpectedVersion || version == maxVersion {
			return wallet{}, errVersionConflict
		}
		version++
		if _, err := tx.Exec(ctx, `
			insert into barya.mutations (user_id, id, version, request_digest, kind) values ($1, $2, $3, $4, $5)
		`, userID, request.ID, version, digest[:], request.Kind); err != nil {
			return wallet{}, err
		}
		if err := postMutation(ctx, tx, userID, version, request, amount); err != nil {
			return wallet{}, err
		}
		if _, err := tx.Exec(ctx, "update barya.wallet_state set version = $2 where user_id = $1", userID, version); err != nil {
			return wallet{}, err
		}
	}

	result, err := readWallet(ctx, tx, userID)
	if err != nil {
		return wallet{}, err
	}
	return result, tx.Commit(ctx)
}

func postMutation(ctx context.Context, tx pgx.Tx, userID string, version int64, request mutation, amount int64) error {
	switch request.Kind {
	case "autopilot":
		return postAutopilot(ctx, tx, userID, version, request.Runs)
	case "employment", "shift", "obligation", "earning", "reconciliation", "statement", "scenario", "goal", "alert", "preferences", "automation", "retire":
		return postPlan(ctx, tx, userID, version, request)
	case "account":
		if _, err := tx.Exec(ctx, `
			insert into barya.accounts (user_id, id, name, kind, currency) values ($1, $2, $3, $4, $5)
		`, userID, request.ID, request.Name, request.AccountKind, request.Currency); err != nil {
			return err
		}
		if amount == 0 {
			return nil
		}
		offset, err := offsetAccount(ctx, tx, userID, "equity", request.Currency)
		if err != nil {
			return err
		}
		debit, credit := request.ID, offset
		if amount < 0 {
			debit, credit = offset, request.ID
		}
		return postJournal(ctx, tx, userID, request.ID, "opening", "Opening balance", request.Date,
			request.Currency, amount, debit, credit, request.ID, nil)
	case "reverse":
		return reverseJournal(ctx, tx, userID, request)
	}

	currency, err := walletCurrency(ctx, tx, userID, request.AccountID)
	if err != nil {
		return err
	}
	if request.Currency != "" && currency != request.Currency {
		return errCurrency
	}
	var counterparty string
	if request.Kind == "transfer" {
		toCurrency, err := walletCurrency(ctx, tx, userID, request.CounterpartyID)
		if err != nil {
			return err
		}
		if toCurrency != currency {
			return errCurrency
		}
		counterparty = request.CounterpartyID
	} else {
		counterparty, err = offsetAccount(ctx, tx, userID, request.Kind, currency)
		if err != nil {
			return err
		}
	}
	debit, credit := counterparty, request.AccountID
	if request.Kind == "income" {
		debit, credit = request.AccountID, counterparty
	}
	return postJournal(ctx, tx, userID, request.ID, request.Kind, request.Description, request.Date,
		currency, amount, debit, credit, request.AccountID, nil)
}

func walletCurrency(ctx context.Context, tx pgx.Tx, userID, id string) (string, error) {
	var currency string
	err := tx.QueryRow(ctx, `
		select currency from barya.accounts where user_id = $1 and id = $2
		and kind in ('cash', 'chequing', 'savings', 'credit')
	`, userID, id).Scan(&currency)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", errNotFound
	}
	return currency, err
}

func offsetAccount(ctx context.Context, tx pgx.Tx, userID, kind, currency string) (string, error) {
	if _, err := tx.Exec(ctx, `
		insert into barya.accounts (user_id, name, kind, currency) values ($1, $2, $2, $3)
		on conflict do nothing
	`, userID, kind, currency); err != nil {
		return "", err
	}
	var id string
	err := tx.QueryRow(ctx, `
		select id::text from barya.accounts where user_id = $1 and kind = $2 and currency = $3
	`, userID, kind, currency).Scan(&id)
	return id, err
}

func postJournal(ctx context.Context, tx pgx.Tx, userID, id, kind, description, date, currency string,
	amount int64, debit, credit, displayAccount string, reversalOf *string) error {
	_, err := tx.Exec(ctx, `
		insert into barya.journal (user_id, id, kind, description, effective_on, currency,
			amount_minor, debit_id, credit_id, display_account_id, reversal_of)
		values ($1, $2, $3, $4, $5::text::date, $6, $7, $8, $9, $10, $11)
	`, userID, id, kind, description, date, currency, amount, debit, credit, displayAccount, reversalOf)
	return err
}

func reverseJournal(ctx context.Context, tx pgx.Tx, userID string, request mutation) error {
	var originalDate, currency, debit, credit, displayAccount string
	var amount int64
	var reversed bool
	err := tx.QueryRow(ctx, `
		select to_char(effective_on, 'YYYY-MM-DD'), currency, debit_id::text, credit_id::text,
			display_account_id::text, amount_minor,
			exists (select 1 from barya.journal rev where rev.user_id = j.user_id and rev.reversal_of = j.id)
		from barya.journal j where user_id = $1 and id = $2 and kind <> 'reversal'
	`, userID, request.EntryID).Scan(&originalDate, &currency, &debit, &credit, &displayAccount, &amount, &reversed)
	if errors.Is(err, pgx.ErrNoRows) {
		return errNotFound
	}
	if err != nil {
		return err
	}
	if reversed {
		return errAlreadyReversed
	}
	if request.Date == "" {
		request.Date = time.Now().UTC().Format(time.DateOnly)
	}
	if request.Date < originalDate {
		return errReversalDate
	}
	if request.Description == "" {
		request.Description = "Reversal"
	}
	return postJournal(ctx, tx, userID, request.ID, "reversal", request.Description, request.Date,
		currency, amount, credit, debit, displayAccount, &request.EntryID)
}

// requiredSchema names the newest migration's objects; readiness fails until they exist.
const requiredSchema = `select to_regclass('barya.savings_goals') is not null and to_regclass('barya.settings') is not null and to_regclass('barya.scenarios') is not null
	and to_regprocedure('barya.take_token(bytea,integer,integer)') is not null
	and to_regprocedure('barya.has_verified_factor(uuid)') is not null
	and to_regprocedure('barya.redeem_recovery_grant(bytea,bytea)') is not null
	and to_regprocedure('barya.erase_wallet()') is not null`

func (s walletStore) ready(ctx context.Context) error {
	var current bool
	err := pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, "set local role barya_api"); err != nil {
			return err
		}
		return tx.QueryRow(ctx, requiredSchema).Scan(&current)
	})
	if err != nil {
		return err
	}
	if !current {
		return errors.New("schema is behind the API")
	}
	return nil
}
