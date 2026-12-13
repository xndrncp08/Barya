package main

import (
	"context"
	"errors"
	"net/http"
	"slices"
	"time"

	"github.com/jackc/pgx/v5"
)

type replayRequest struct {
	ToVersion   *int64 `json:"toVersion"`
	ThroughDate string `json:"throughDate"`
}

type replayPage struct {
	WalletVersion int64                `json:"walletVersion"`
	GeneratedAt   time.Time            `json:"generatedAt"`
	Frames        []historicalPosition `json:"frames"`
}

type historicalPosition struct {
	Date       string            `json:"date"`
	Event      recordedEvent     `json:"event"`
	Values     map[string]string `json:"values"`
	Indicators []indicator       `json:"indicators"`
	Nodes      []gravityNode     `json:"nodes"`
	Milestones []milestone       `json:"milestones"`
	Sources    []string          `json:"sources"`
	TargetDate string            `json:"targetDate"`
	Expected   string            `json:"expected,omitempty"`
	Actual     string            `json:"actual,omitempty"`
}

func (s server) replay(w http.ResponseWriter, r *http.Request, identity user) {
	var req replayRequest
	if !readJSON(w, r, &req, 1024) {
		return
	}
	day, err := civilDate(req.ThroughDate)
	if req.ThroughDate != "" && (err != nil || day.Year() < 2000 || req.ThroughDate > time.Now().UTC().Format(time.DateOnly) || req.ToVersion != nil) ||
		req.ToVersion != nil && (*req.ToVersion < 1 || *req.ToVersion > maxVersion) {
		writeProblem(w, 400, "invalid_request", "Choose a date through today or a positive revision.")
		return
	}
	result, err := s.store.replay(r.Context(), identity.ID, req)
	switch {
	case errors.Is(err, errCursorAhead):
		writeProblem(w, 409, "cursor_ahead", "Sync this wallet before replaying revisions.")
	case errors.Is(err, errScenarioOverflow), errors.Is(err, errReconciliationOverflow):
		writeProblem(w, 422, "forecast_overflow", "This replay exceeds the supported range.")
	case err != nil:
		writeStoreError(w, err)
	default:
		writeJSON(w, 200, result)
	}
}

// Use a contiguous prefix even if overlapping transactions started out of order.
func closedVersion(ctx context.Context, tx pgx.Tx, userID, day string, limit int64) (int64, error) {
	var end int64
	err := tx.QueryRow(ctx, `select coalesce(min(version)-1,$3::bigint) from barya.mutations
 where user_id=$1 and version <= $3 and submitted_at >= (($2::text::date+1)::timestamp at time zone 'UTC')`, userID, day, limit).Scan(&end)
	return end, err
}

func (s walletStore) replay(ctx context.Context, userID string, req replayRequest) (replayPage, error) {
	page := replayPage{Frames: []historicalPosition{}}
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return page, err
	}
	defer tx.Rollback(ctx)
	version, err := readVersion(ctx, tx)
	if err != nil {
		return page, err
	}
	page.WalletVersion = version
	page.GeneratedAt = time.Now().UTC()
	end := version
	if req.ToVersion != nil {
		end = *req.ToVersion
		if end > version {
			return page, errCursorAhead
		}
	} else if req.ThroughDate != "" {
		end, err = closedVersion(ctx, tx, userID, req.ThroughDate, version)
		if err != nil {
			return page, err
		}
	}
	from := max(0, end-8)
	causes, err := readCauses(ctx, tx, userID, from, end)
	if err != nil {
		return page, err
	}
	if int64(len(causes)) != end-from {
		return page, errors.New("incomplete replay history")
	}
	postings, err := postingImpacts(ctx, tx, userID, from, end)
	if err != nil {
		return page, err
	}
	slices.Reverse(causes)
	var previous replayFrame
	for _, cause := range causes {
		v := cause.Version
		day := cause.submitted.UTC().Format(time.DateOnly)
		// Black Box isolates the edit by holding the anchor fixed on both sides.
		if previous.AnchorDate != day {
			before, err := readProjection(ctx, tx, userID, day, v-1)
			if err != nil {
				return page, err
			}
			previous = frame(before)
		}
		base, err := readProjection(ctx, tx, userID, day, v)
		if err != nil {
			return page, err
		}
		now := frame(base)
		event, err := explainRevision(previous, now, cause, postings[v])
		if err != nil {
			return page, err
		}
		previous = now
		ledger, err := readPulseLedger(ctx, tx, userID, day, v)
		if err != nil {
			return page, err
		}
		item, err := positionAt(base, now, ledger, event)
		if err != nil {
			return page, err
		}
		if item.Expected != "" && item.TargetDate < page.GeneratedAt.Format(time.DateOnly) {
			item.Actual, err = observedCash(ctx, tx, userID, v, version, item.TargetDate)
			if err != nil {
				return page, err
			}
		}
		page.Frames = append(page.Frames, item)
	}
	return page, tx.Commit(ctx)
}

func positionAt(base projectionBase, now replayFrame, p pulseLedger, e recordedEvent) (historicalPosition, error) {
	item := historicalPosition{Date: now.AnchorDate, Event: e, Nodes: now.nodes, Values: map[string]string{}, TargetDate: now.Points[29].Date}
	metrics, err := indicators(base, p)
	if err != nil {
		return item, err
	}
	item.Indicators = metrics
	// Current Sentinel findings cannot be substituted for historical alerts.
	plan := makeFlightPlan(base.forecast, base.inputs.credit, base.inputs.plans.Goals, base.pools, nil)
	item.Milestones = plan.Milestones
	item.Sources = append([]string{"black-box-v1", "pulse-v1", plan.CalculationVersion, now.CalculationVersion, goalsVersion}, now.Assumptions...)
	if p.cash {
		item.Values["cash"] = now.OpeningBalance
		item.Values["forecast"] = now.EndingBalance
		item.Expected = now.Points[29].Balance
		if len(now.goals) > 0 {
			item.Values["goals"] = nodeValue(now, "Goals")
		}
	}
	if p.cash || p.card {
		item.Values["income"] = wireMoney(p.income[0])
		item.Values["spending"] = wireMoney(p.expenses)
	}
	if p.card {
		item.Values["debt"] = wireMoney(p.owed)
	}
	return item, nil
}

// Only the retrospective comparison sees later revisions. A silent ledger is not proof that cash stayed flat.
func observedCash(ctx context.Context, tx pgx.Tx, userID string, start, version int64, target string) (string, error) {
	end, err := closedVersion(ctx, tx, userID, target, version)
	if err != nil || end <= start {
		return "", err
	}
	var seen bool
	err = tx.QueryRow(ctx, `select exists(select from barya.journal j join barya.mutations m using(user_id,id)
 join barya.accounts a on a.user_id=j.user_id and a.id in (j.debit_id,j.credit_id)
 where j.user_id=$1 and m.version>$2 and m.version<=$3 and j.effective_on<=$4::text::date
 and j.currency='CAD' and a.kind in ('cash','chequing','savings'))`, userID, start, end, target).Scan(&seen)
	if err != nil || !seen {
		return "", err
	}
	value, err := openingCash(ctx, tx, userID, "CAD", target, end)
	if err != nil {
		return "", err
	}
	return wireMoney(value), nil
}
