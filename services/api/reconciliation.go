package main

import (
	"context"
	"errors"
	"math"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

var errReconciliationOverflow = errors.New("reconciliation balance is outside the supported range")

type reconciliationRequest struct {
	AccountID        string `json:"accountId"`
	Date             string `json:"date"`
	StatementBalance string `json:"statementBalance"`
}

type reconciliationPreview struct {
	AccountID          string `json:"accountId"`
	Date               string `json:"date"`
	Currency           string `json:"currency"`
	StatementBalance   string `json:"statementBalance"`
	LedgerBalance      string `json:"ledgerBalance"`
	Difference         string `json:"difference"`
	WalletVersion      int64  `json:"walletVersion"`
	CalculationVersion string `json:"calculationVersion"`
}

func (s walletStore) accountBalanceAsOf(ctx context.Context, userID, accountID, cutoff string) (string, int64, int64, error) {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return "", 0, 0, err
	}
	defer tx.Rollback(ctx)
	currency, err := walletCurrency(ctx, tx, userID, accountID)
	if err != nil {
		return "", 0, 0, err
	}
	version, err := readVersion(ctx, tx)
	if err != nil {
		return "", 0, 0, err
	}

	var total string
	err = tx.QueryRow(ctx, `
		with postings as (
			select abs(amount_minor) as delta from barya.journal
			where user_id = $1 and debit_id = $2 and currency = $3 and effective_on <= $4::text::date
			union all
			select -abs(amount_minor) from barya.journal
			where user_id = $1 and credit_id = $2 and currency = $3 and effective_on <= $4::text::date
		)
		select coalesce(sum(delta), 0)::text from postings
	`, userID, accountID, currency, cutoff).Scan(&total)
	if err != nil {
		return "", 0, 0, err
	}
	balance, err := strconv.ParseInt(total, 10, 64)
	if err != nil {
		return "", 0, 0, errReconciliationOverflow
	}
	return currency, balance, version, tx.Commit(ctx)
}

func reconciliationDifference(statement, ledger int64) (int64, error) {
	if (ledger > 0 && statement < math.MinInt64+ledger) || (ledger < 0 && statement > math.MaxInt64+ledger) {
		return 0, errReconciliationOverflow
	}
	return statement - ledger, nil
}

func (s server) reconcile(w http.ResponseWriter, r *http.Request, identity user) {
	var input reconciliationRequest
	if !readJSON(w, r, &input, 16<<10) {
		return
	}
	if !uuidPattern.MatchString(input.AccountID) {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "choose an account")
		return
	}
	input.AccountID = strings.ToLower(input.AccountID)
	if _, err := civilDate(input.Date); err != nil {
		writeProblem(w, http.StatusBadRequest, "invalid_request", err.Error())
		return
	}
	if input.Date > time.Now().UTC().Format(time.DateOnly) {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "the statement date cannot be in the future")
		return
	}
	statement, err := moneyMinor(strings.TrimSpace(input.StatementBalance))
	if err != nil {
		writeProblem(w, http.StatusBadRequest, "invalid_request", err.Error())
		return
	}

	currency, balance, version, err := s.store.accountBalanceAsOf(r.Context(), identity.ID, input.AccountID, input.Date)
	if err != nil {
		if errors.Is(err, errReconciliationOverflow) {
			writeProblem(w, http.StatusUnprocessableEntity, "reconciliation_overflow", err.Error())
		} else {
			writeStoreError(w, err)
		}
		return
	}
	difference, err := reconciliationDifference(statement, balance)
	if err != nil {
		writeProblem(w, http.StatusUnprocessableEntity, "reconciliation_overflow", err.Error())
		return
	}
	writeJSON(w, http.StatusOK, reconciliationPreview{
		AccountID: input.AccountID, Date: input.Date, Currency: currency, StatementBalance: wireMoney(statement),
		LedgerBalance: wireMoney(balance), Difference: wireMoney(difference), WalletVersion: version,
		CalculationVersion: "account-reconciliation-v1",
	})
}
