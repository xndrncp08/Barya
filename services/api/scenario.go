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

var errScenarioOverflow = errors.New("scenario balance is outside the supported range")

type scenarioRequest struct {
	Currency   string           `json:"currency"`
	AnchorDate string           `json:"anchorDate"`
	Days       int              `json:"days"`
	Branches   []scenarioBranch `json:"branches"`
}

type scenarioBranch struct {
	ID     string          `json:"id"`
	Name   string          `json:"name"`
	Events []scenarioEvent `json:"events"`
}

type scenarioEvent struct {
	Date        string `json:"date"`
	Description string `json:"description"`
	Direction   string `json:"direction"`
	Amount      string `json:"amount"`
}

type scenarioPreview struct {
	WalletVersion      int64            `json:"walletVersion"`
	CalculationVersion string           `json:"calculationVersion"`
	Currency           string           `json:"currency"`
	AnchorDate         string           `json:"anchorDate"`
	OpeningBalance     string           `json:"openingBalance"`
	Branches           []scenarioResult `json:"branches"`
}

type scenarioResult struct {
	ID             string          `json:"id"`
	Name           string          `json:"name"`
	EndingBalance  string          `json:"endingBalance"`
	LowestBalance  string          `json:"lowestBalance"`
	FirstShortfall string          `json:"firstShortfall,omitempty"`
	Points         []scenarioPoint `json:"points"`
}

type scenarioPoint struct {
	minor   int64
	Date    string `json:"date"`
	Balance string `json:"balance"`
	Change  string `json:"change"`
}

func (input scenarioRequest) deltas() (time.Time, [][]int64, error) {
	if !isCurrency(input.Currency) {
		return time.Time{}, nil, errors.New("choose a supported currency")
	}
	if input.Days < 7 || input.Days > 90 || len(input.Branches) < 1 || len(input.Branches) > 4 {
		return time.Time{}, nil, errors.New("use a horizon of 7 to 90 days and one to four branches")
	}
	anchor, err := civilDate(input.AnchorDate)
	if err != nil {
		return time.Time{}, nil, err
	}
	end := anchor.AddDate(0, 0, input.Days)
	if end.Year() > 9999 {
		return time.Time{}, nil, errors.New("the forecast horizon must end on or before 9999-12-31")
	}

	seen := make(map[string]bool, len(input.Branches))
	deltas := make([][]int64, 0, len(input.Branches))
	for _, branch := range input.Branches {
		if !safeLabel(branch.ID, 80) || strings.TrimSpace(branch.ID) != branch.ID || !safeLabel(strings.TrimSpace(branch.Name), 80) || seen[branch.ID] {
			return time.Time{}, nil, errors.New("give each branch a distinct ID and a name")
		}
		seen[branch.ID] = true
		if len(branch.Events) > 50 {
			return time.Time{}, nil, errors.New("a branch can contain up to 50 hypothetical events")
		}
		changes := make([]int64, input.Days)
		for _, item := range branch.Events {
			date, err := civilDate(item.Date)
			if err != nil || date.Compare(anchor) <= 0 || date.After(end) {
				return time.Time{}, nil, errors.New("hypothetical events must fall after the anchor and within the horizon")
			}
			if !safeLabel(strings.TrimSpace(item.Description), 160) {
				return time.Time{}, nil, errors.New("enter a description for each hypothetical event")
			}
			amount, err := moneyMinor(item.Amount)
			if err != nil || amount <= 0 {
				return time.Time{}, nil, errors.New("enter a positive amount with up to two decimal places for each event")
			}
			switch item.Direction {
			case "expense":
				amount = -amount
			case "income":
			default:
				return time.Time{}, nil, errors.New("choose income or expense for each event")
			}
			day := int(date.Sub(anchor)/(24*time.Hour)) - 1
			// At most 50 events of at most 14 minor-unit digits fit safely in an int64.
			changes[day] += amount
		}
		deltas = append(deltas, changes)
	}
	return anchor, deltas, nil
}

func (input scenarioRequest) preview(anchor time.Time, deltas [][]int64, opening, version int64) (scenarioPreview, error) {
	result := scenarioPreview{
		WalletVersion: version, CalculationVersion: "cash-scenario-v1", Currency: input.Currency,
		AnchorDate: input.AnchorDate, OpeningBalance: wireMoney(opening),
		Branches: make([]scenarioResult, 0, len(input.Branches)),
	}
	for i, branch := range input.Branches {
		forecast := scenarioResult{ID: branch.ID, Name: strings.TrimSpace(branch.Name), Points: make([]scenarioPoint, 0, input.Days)}
		balance, lowest := opening, int64(math.MaxInt64)
		for day, change := range deltas[i] {
			if (change > 0 && balance > math.MaxInt64-change) || (change < 0 && balance < math.MinInt64-change) {
				return scenarioPreview{}, errScenarioOverflow
			}
			balance += change
			date := anchor.AddDate(0, 0, day+1).Format(time.DateOnly)
			lowest = min(balance, lowest)
			if balance < 0 && forecast.FirstShortfall == "" {
				forecast.FirstShortfall = date
			}
			forecast.Points = append(forecast.Points, scenarioPoint{Date: date, Balance: wireMoney(balance), Change: wireMoney(change), minor: balance})
		}
		forecast.EndingBalance = wireMoney(balance)
		forecast.LowestBalance = wireMoney(lowest)
		result.Branches = append(result.Branches, forecast)
	}
	return result, nil
}

func (s walletStore) cashOpening(ctx context.Context, userID, currency, cutoff string) (int64, int64, error) {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return 0, 0, err
	}
	defer tx.Rollback(ctx)
	version, err := readVersion(ctx, tx)
	if err != nil {
		return 0, 0, err
	}
	var total string
	err = tx.QueryRow(ctx, `
		with cash_ids as (
			select id, user_id from barya.accounts
			where currency = $1 and kind in ('cash', 'chequing', 'savings')
		), postings as (
			select abs(j.amount_minor) as delta
			from barya.journal j join cash_ids a on a.user_id = j.user_id and a.id = j.debit_id
			where j.currency = $1 and j.effective_on <= $2::text::date
			union all
			select -abs(j.amount_minor)
			from barya.journal j join cash_ids a on a.user_id = j.user_id and a.id = j.credit_id
			where j.currency = $1 and j.effective_on <= $2::text::date
		)
		select coalesce(sum(delta), 0)::text from postings
	`, currency, cutoff).Scan(&total)
	if err != nil {
		return 0, 0, err
	}
	opening, err := strconv.ParseInt(total, 10, 64)
	if err != nil {
		return 0, 0, errScenarioOverflow
	}
	return opening, version, tx.Commit(ctx)
}

func (s server) scenarios(w http.ResponseWriter, r *http.Request, identity user) {
	var input scenarioRequest
	if !readJSON(w, r, &input, 512<<10) {
		return
	}
	anchor, deltas, err := input.deltas()
	if err != nil {
		writeProblem(w, http.StatusBadRequest, "invalid_request", err.Error())
		return
	}
	cutoff := min(input.AnchorDate, latestCivilDate())
	opening, version, err := s.store.cashOpening(r.Context(), identity.ID, input.Currency, cutoff)
	if err != nil {
		if errors.Is(err, errScenarioOverflow) {
			writeProblem(w, http.StatusUnprocessableEntity, "scenario_overflow", err.Error())
		} else {
			writeStoreError(w, err)
		}
		return
	}
	result, err := input.preview(anchor, deltas, opening, version)
	if err != nil {
		writeProblem(w, http.StatusUnprocessableEntity, "scenario_overflow", err.Error())
		return
	}
	writeJSON(w, http.StatusOK, result)
}
