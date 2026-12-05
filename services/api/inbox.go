package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"time"

	"github.com/jackc/pgx/v5"
)

var preferencesID = fingerprintID("preferences")

func readSettings(ctx context.Context, tx pgx.Tx, userID string, version int64, states *[]alertState, prefs *sentinelPreferences) error {
	rows, err := tx.Query(ctx, `select kind, definition::text from barya.settings where `+validAt, userID, version)
	if err != nil {
		return err
	}
	var kind, definition string
	*prefs = sentinelPreferences{Disabled: []string{}}
	_, err = pgx.ForEachRow(rows, []any{&kind, &definition}, func() error {
		if kind == "preferences" {
			return json.Unmarshal([]byte(definition), prefs)
		}
		var state alertState
		if err := json.Unmarshal([]byte(definition), &state); err != nil {
			return err
		}
		*states = append(*states, state)
		return nil
	})
	return err
}

func postSetting(ctx context.Context, tx pgx.Tx, userID string, version int64, kind, id string, value any) error {
	definition, err := jsonText(value)
	if err != nil {
		return err
	}
	// Settings share one ID space; a record may only replace one of its own kind.
	var existing string
	err = tx.QueryRow(ctx, `select kind from barya.settings where user_id = $1 and id = $2 and valid_to is null`, userID, id).Scan(&existing)
	if err == nil && existing != kind {
		return planError("that identifier belongs to another kind of record")
	}
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return err
	}
	return replaceCurrent(ctx, tx, userID, version, "settings", id, `
		insert into barya.settings (user_id, id, valid_from, kind, definition) values ($1, $2, $3, $4, $5::text::jsonb)`,
		userID, id, version, kind, definition)
}

type inboxBill struct {
	ID          string `json:"id"`
	Date        string `json:"date"`
	Description string `json:"description"`
	Amount      string `json:"amount"`
}

type inboxResult struct {
	WalletVersion      int64               `json:"walletVersion"`
	CalculationVersion string              `json:"calculationVersion"`
	AnchorDate         string              `json:"anchorDate"`
	Findings           []finding           `json:"findings"`
	Paycheques         []paychequeReview   `json:"paycheques"`
	Bills              []inboxBill         `json:"bills"`
	Preferences        sentinelPreferences `json:"preferences"`
	Automations        []autopilotRecord   `json:"automations"`
}

func (s walletStore) inbox(ctx context.Context, userID, anchorDate string) (inboxResult, error) {
	findings, version, err := s.sentinel(ctx, userID, anchorDate)
	if err != nil {
		return inboxResult{}, err
	}
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return inboxResult{}, err
	}
	defer tx.Rollback(ctx)
	// Read at the version Sentinel evaluated, so the inbox is one consistent picture.
	result := inboxResult{WalletVersion: version, CalculationVersion: sentinelVersion, AnchorDate: anchorDate,
		Findings: findings, Paycheques: []paychequeReview{}, Bills: []inboxBill{}, Automations: []autopilotRecord{}}
	if result.Findings == nil {
		result.Findings = []finding{}
	}
	var states []alertState
	if err := readSettings(ctx, tx, userID, version, &states, &result.Preferences); err != nil {
		return inboxResult{}, err
	}
	automations, err := readAutopilot(ctx, tx, userID, version)
	if err != nil {
		return inboxResult{}, err
	}
	for _, run := range summarizeAutopilot(automations, version, false, nil).History[:min(20, len(automations.runs))] {
		for _, record := range run.Records {
			if record.Kind == "inbox" {
				result.Automations = append(result.Automations, record)
			}
		}
	}
	review, err := s.reviewWithin(ctx, tx, userID, anchorDate, version)
	if err != nil {
		return inboxResult{}, err
	}
	for _, p := range review.Paycheques {
		if p.Status == "candidates" {
			result.Paycheques = append(result.Paycheques, p)
		}
	}
	forecast, err := forecastAt(ctx, tx, userID, forecastRequest{Currency: "CAD", AnchorDate: anchorDate, Days: 7}, version)
	if err != nil {
		return inboxResult{}, err
	}
	for _, e := range forecast.Events {
		if e.Kind == "obligation" {
			result.Bills = append(result.Bills, inboxBill{ID: e.SourceID, Date: e.Date, Description: e.Description, Amount: e.Amount})
		}
	}
	return result, tx.Commit(ctx)
}

func (s server) inbox(w http.ResponseWriter, r *http.Request, identity user) {
	var input reviewRequest
	if !readJSON(w, r, &input, 1<<10) {
		return
	}
	if anchor, err := civilDate(input.AnchorDate); err != nil || input.AnchorDate > latestCivilDate() || anchor.Before(time.Date(2000, 1, 1, 0, 0, 0, 0, time.UTC)) {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "anchor the inbox on today")
		return
	}
	result, err := s.store.inbox(r.Context(), identity.ID, input.AnchorDate)
	if errors.Is(err, errScenarioOverflow) {
		writeProblem(w, http.StatusUnprocessableEntity, "forecast_overflow", err.Error())
		return
	}
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}
