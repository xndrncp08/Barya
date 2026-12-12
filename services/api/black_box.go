package main

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

type recorderRequest struct {
	AnchorDate  string `json:"anchorDate"`
	FromVersion *int64 `json:"fromVersion"`
	ToVersion   int64  `json:"toVersion"`
}

type recording struct {
	WalletVersion      int64           `json:"walletVersion"`
	AnchorDate         string          `json:"anchorDate"`
	CalculationVersion string          `json:"calculationVersion"`
	Sources            []string        `json:"sources"`
	Events             []recordedEvent `json:"events"`
}

type recordedEvent struct {
	ID          string    `json:"id"`
	Version     int64     `json:"version"`
	SubmittedAt time.Time `json:"submittedAt"`
	Kind        string    `json:"kind"`
	Title       string    `json:"title"`
	Basis       string    `json:"basis"`
	Explanation string    `json:"explanation"`
	Forecast    impact    `json:"forecast"`
	Impacts     []impact  `json:"impacts"`
	Records     []string  `json:"records"`
	Path        []string  `json:"path"`
}

type impact struct {
	Label    string `json:"label"`
	Basis    string `json:"basis"`
	Currency string `json:"currency"`
	Before   string `json:"before"`
	After    string `json:"after"`
	Change   string `json:"change"`
	Detail   string `json:"detail"`
	SourceID string `json:"sourceId,omitempty"`
}

func (s server) blackBox(w http.ResponseWriter, r *http.Request, identity user) {
	var req recorderRequest
	if !readJSON(w, r, &req, 1024) {
		return
	}
	anchor, err := civilDate(req.AnchorDate)
	if err != nil || anchor.Year() < 2000 || req.AnchorDate > latestCivilDate() || req.FromVersion == nil || *req.FromVersion < 0 || req.ToVersion <= *req.FromVersion || req.ToVersion > maxVersion || req.ToVersion-*req.FromVersion > 8 {
		writeProblem(w, 400, "invalid_request", "Choose a valid anchor date and one to eight consecutive wallet revisions.")
		return
	}
	result, err := s.store.blackBox(r.Context(), identity.ID, req)
	switch {
	case errors.Is(err, errCursorAhead):
		writeProblem(w, 409, "cursor_ahead", "Sync this wallet before comparing revisions.")
	case errors.Is(err, errScenarioOverflow), errors.Is(err, errReconciliationOverflow):
		writeProblem(w, 422, "forecast_overflow", "This comparison exceeds the supported range.")
	case err != nil:
		writeStoreError(w, err)
	default:
		writeJSON(w, 200, result)
	}
}

func (s walletStore) blackBox(ctx context.Context, userID string, req recorderRequest) (recording, error) {
	var result recording
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return result, err
	}
	defer tx.Rollback(ctx)
	version, err := readVersion(ctx, tx)
	if err != nil {
		return result, err
	}
	if req.ToVersion > version {
		return result, errCursorAhead
	}
	from := *req.FromVersion
	causes, err := readCauses(ctx, tx, userID, from, req.ToVersion)
	if err != nil {
		return result, err
	}
	if int64(len(causes)) != req.ToVersion-from {
		return result, errors.New("incomplete revision history")
	}
	postings, err := postingImpacts(ctx, tx, userID, from, req.ToVersion)
	if err != nil {
		return result, err
	}
	result = recording{AnchorDate: req.AnchorDate, WalletVersion: version, CalculationVersion: "black-box-v1", Sources: []string{forecastVersion, goalsVersion}}
	// Replay every intervening revision. An endpoint diff alone cannot attribute offsetting events.
	var previous replayFrame
	slices.Reverse(causes)
	for v := from; v <= req.ToVersion; v++ {
		base, err := readProjection(ctx, tx, userID, req.AnchorDate, v)
		if err != nil {
			return result, err
		}
		now := frame(base)
		for _, source := range base.forecast.Assumptions {
			if strings.HasPrefix(source, "Payroll rules ") && !slices.Contains(result.Sources, source) {
				result.Sources = append(result.Sources, source)
			}
		}
		if v > from {
			cause := causes[v-from-1]
			event, err := explainRevision(previous, now, cause, postings[v])
			if err != nil {
				return result, err
			}
			result.Events = append(result.Events, event)
		}
		previous = now
	}
	return result, tx.Commit(ctx)
}

// Ledger balances include future-effective postings. Forecast opening cash uses the anchor cutoff.
func postingImpacts(ctx context.Context, tx pgx.Tx, userID string, from, to int64) (map[int64][]impact, error) {
	rows, err := tx.Query(ctx, `
 with postings as (
   select m.version, j.id, j.effective_on, j.reversal_of, p.account_id, p.delta,
     sum(p.delta) over (partition by p.account_id order by m.version) as balance
   from barya.mutations m join barya.journal j using (user_id,id)
   cross join lateral (values (j.debit_id,abs(j.amount_minor)),(j.credit_id,-abs(j.amount_minor))) p(account_id,delta)
   where m.user_id=$1 and m.version <= $3
 )
 select p.version,a.name,a.currency,p.id::text,((p.balance-p.delta)*0.01)::text,
    (p.balance*0.01)::text,(p.delta*0.01)::text,
    'Effective '||to_char(p.effective_on,'YYYY-MM-DD')||coalesce(' · reverses '||p.reversal_of::text,'')
 from postings p join barya.accounts a on a.user_id=$1 and a.id=p.account_id
 where p.version>$2 and a.kind in ('cash','chequing','savings','credit')
 order by p.version,a.id`, userID, from, to)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := map[int64][]impact{}
	for rows.Next() {
		var v int64
		item := impact{Basis: "confirmed"}
		if err := rows.Scan(&v, &item.Label, &item.Currency, &item.SourceID, &item.Before, &item.After, &item.Change, &item.Detail); err != nil {
			return nil, err
		}
		result[v] = append(result[v], item)
	}
	return result, rows.Err()
}

type replayFrame struct {
	forecastResult
	metrics branchMetrics
	nodes   []gravityNode
	goals   map[string]goalProjection
	records map[string]string
}

func frame(base projectionBase) replayFrame {
	in, f := base.inputs, base.forecast
	goals := projectGoals(f, in.plans.Goals, base.pools)
	metrics := summarize(in, f, nil)
	r := replayFrame{forecastResult: f, metrics: metrics, nodes: gravity(in, f, metrics, goals, base.pools != nil), goals: map[string]goalProjection{}, records: map[string]string{}}
	for _, g := range goals {
		r.goals[g.ID] = g
	}
	for _, s := range in.plans.Shifts {
		r.records["shift "+s.ID] = fmt.Sprintf("Shift · %s · %s–%s · %d min break · employer %s", s.Date, s.Start, s.End, s.BreakMinutes, s.EmploymentID)
	}
	for _, g := range in.plans.Goals {
		r.records["goal "+g.ID] = fmt.Sprintf("Goal · %s · CAD %s by %s · priority %d · %s %s", g.Name, g.Target, g.Deadline, g.Priority, g.Strategy, strings.TrimSpace(g.Amount+percentText(g.Percent)+" "+g.Envelope))
	}
	for _, o := range in.plans.Obligations {
		r.records["bill "+o.ID] = strings.TrimSuffix(strings.Join([]string{"Bill", o.Name, in.cashCurrency[o.AccountID] + " " + o.Amount, o.Cadence, o.FirstDue, o.EndsOn}, " · "), " · ")
	}
	for _, e := range in.plans.Employments {
		terms := []string{"Employer", e.Name, e.PayType, e.Frequency}
		for _, rate := range e.Rates {
			terms = append(terms, rate.From+" CAD "+rate.Amount)
		}
		r.records["job "+e.ID] = strings.Join(terms, " · ")
	}
	for _, e := range in.plans.Earnings {
		r.records["earning "+e.ID] = e.Kind + " · " + e.PayDate + " · CAD " + e.Amount
	}
	for _, p := range in.plans.Statements {
		r.records["statement "+p.ID] = "Statement · " + p.PayDate + " · net CAD " + p.Net
	}
	for _, l := range in.plans.Links {
		r.records["match "+l.ID] = l.Decision + " · " + l.PeriodEnd + " · " + strings.Join(l.EntryIDs, ", ")
	}
	for _, s := range in.plans.Scenarios {
		r.records["scenario "+s.ID] = fmt.Sprintf("Scenario · %s · base v%d · %d changes · archived %t", s.Name, s.BaseVersion, len(s.Changes), s.Archived)
	}
	return r
}

func percentText(n int) string {
	if n == 0 {
		return ""
	}
	return fmt.Sprintf("%d%%", n)
}

func movement(label, basis string, before, after int64) (impact, error) {
	delta, err := reconciliationDifference(after, before)
	return impact{Label: label, Basis: basis, Currency: "CAD", Before: wireMoney(before), After: wireMoney(after), Change: wireMoney(delta)}, err
}

func explainRevision(a, b replayFrame, c forecastCause, postings []impact) (recordedEvent, error) {
	e := recordedEvent{ID: c.id, Version: c.Version, Kind: c.Kind, Title: c.Summary, Basis: "planned", SubmittedAt: c.submitted.UTC(), Impacts: append([]impact{}, postings...), Records: []string{}}
	if e.Title == "" {
		e.Title = "Wallet update · " + c.Kind
	}
	switch c.Kind {
	case "expense", "income", "account", "transfer", "reverse":
		e.Basis = "confirmed"
	case "scenario":
		e.Basis = "hypothetical"
	}
	shiftChanged := false
	sources := maps.Clone(a.records)
	maps.Copy(sources, b.records)
	for _, id := range slices.Sorted(maps.Keys(sources)) {
		old, next := a.records[id], b.records[id]
		if old == next {
			continue
		}
		if old != "" {
			e.Records = append(e.Records, "Before · "+old+" · "+id)
		}
		if next != "" {
			e.Records = append(e.Records, "After · "+next+" · "+id)
		}
		if strings.HasPrefix(id, "shift ") {
			shiftChanged = true
		}
		if strings.HasPrefix(id, "scenario ") {
			e.Basis = "hypothetical"
		}
	}
	var err error
	e.Forecast, err = movement("90-day ending cash", "estimated", a.ending, b.ending)
	if err != nil {
		return e, err
	}
	opening, err := movement("Opening cash", "confirmed", a.opening, b.opening)
	if err != nil {
		return e, err
	}
	opening.Detail = "Posted CAD cash through " + b.AnchorDate + ". Transfers between cash accounts cancel out."
	e.Impacts = append(e.Impacts, opening)
	node := "Forecast"
	if a.opening != b.opening {
		node = "Accounts"
	}
	if len(postings) > 0 && a.opening == b.opening && nodeValue(a, "Credit") != nodeValue(b, "Credit") {
		node = "Credit"
	}
	changedEntries := 0
	events := map[string][2]forecastEvent{}
	for i, f := range []replayFrame{a, b} {
		for _, x := range f.Events {
			pair := events[x.key]
			pair[i] = x
			events[x.key] = pair
		}
	}
	for _, key := range slices.Sorted(maps.Keys(events)) {
		left, right := events[key][0], events[key][1]
		if left.minor == right.minor && left.Date == right.Date && payEvidence(left) == payEvidence(right) {
			continue
		}
		x := right
		if x.key == "" {
			x = left
		}
		item, err := movement(x.Description, x.Basis, left.minor, right.minor)
		if err != nil {
			return e, err
		}
		changedEntries++
		item.SourceID = x.SourceID
		item.Detail = payEvidence(left) + " → " + payEvidence(right)
		e.Impacts = append(e.Impacts, item)
		if x.minor > 0 {
			node = "Income"
		} else {
			node = "Expenses"
		}
		if shiftChanged && x.Paycheck != nil && nodeValue(a, "Shifts") != nodeValue(b, "Shifts") {
			node = "Shifts"
		}
	}
	oldLow, oldDay := lowestCash(a)
	newLow, newDay := lowestCash(b)
	risk, err := movement("Lowest cash", "estimated", oldLow, newLow)
	if err != nil {
		return e, err
	}
	risk.Detail = fmt.Sprintf("First low %s → %s. Days below zero in the next 90 days %d → %d.", oldDay, newDay, a.metrics.ShortfallDays, b.metrics.ShortfallDays)
	e.Impacts = append(e.Impacts, risk)
	goals := maps.Clone(a.goals)
	maps.Copy(goals, b.goals)
	for _, id := range slices.Sorted(maps.Keys(goals)) {
		l, r := a.goals[id], b.goals[id]
		if l.Projected == r.Projected && goalEvidence(l) == goalEvidence(r) {
			continue
		}
		item, err := movement(goals[id].Name+" · virtual savings", "estimated", projectedMinor(l), projectedMinor(r))
		if err != nil {
			return e, err
		}
		item.SourceID = id
		item.Detail = strings.TrimSpace(goalEvidence(l) + " → " + goalEvidence(r) + ". " + r.Explanation)
		e.Impacts = append(e.Impacts, item)
		if c.Kind == "autopilot" && nodeValue(a, "Autopilot") != nodeValue(b, "Autopilot") {
			node = "Autopilot"
		} else if node == "Forecast" {
			node = "Goals"
		}
	}
	e.Path = tracePath(a, b, node)
	switch {
	case e.Basis == "hypothetical":
		e.Explanation = "A saved what-if changed. Its assumptions stay outside the wallet forecast."
	case changedEntries == 0 && opening.Change != "0.00":
		e.Explanation = fmt.Sprintf("This posting changed opening cash by CAD %s. With future entries unchanged, the same amount carries through to day 90.", opening.Change)
	case changedEntries > 0:
		reason := "forecast entries"
		switch node {
		case "Shifts":
			reason = "estimated paycheques based on recorded shifts"
		case "Income":
			reason = "projected deposits"
		case "Expenses":
			reason = "projected outflows"
		}
		e.Explanation = fmt.Sprintf("This revision changed %s (%d). The net effect on day 90 cash is CAD %s.", reason, changedEntries, e.Forecast.Change)
	case len(postings) > 0 && postings[0].Currency != "CAD":
		e.Explanation = "This posting affects a " + postings[0].Currency + " balance. The CAD projection excludes other currencies."
	case node == "Credit":
		e.Explanation = "The card balance affects net worth. Cash changes when a payment posts or a cash payment is planned."
	case risk.Change != "0.00" || a.metrics.ShortfallDays != b.metrics.ShortfallDays:
		e.Explanation = "Cash risk changed even though the ending balance stayed the same."
	case len(postings) > 1 && opening.Change == "0.00" && node == "Forecast":
		e.Explanation = "Both sides are recorded. Combined opening and ending CAD cash stayed the same."
	case node == "Goals" || node == "Autopilot":
		e.Explanation = "The virtual savings projection changed. Goal allocations leave cash in place."
	default:
		e.Explanation = "This revision left estimated ending CAD cash unchanged."
	}
	if a.metrics.ShortfallDays != b.metrics.ShortfallDays {
		e.Explanation += fmt.Sprintf(" Days below zero changed from %d to %d.", a.metrics.ShortfallDays, b.metrics.ShortfallDays)
	}
	return e, nil
}

func lowestCash(f replayFrame) (int64, string) {
	low, date := f.opening, f.AnchorDate
	for _, p := range f.Points {
		if p.minor < low {
			low, date = p.minor, p.Date
		}
	}
	return low, date
}

func payEvidence(x forecastEvent) string {
	if x.Date == "" {
		return "Outside forecast"
	}
	if p := x.Paycheck; p != nil {
		return fmt.Sprintf("%s · period ending %s · %d shifts · gross CAD %s · CPP %s · CPP2 %s · EI %s · federal tax %s · provincial tax %s · %s",
			x.Date, p.PeriodEnd, p.ShiftCount, p.Gross, p.CPP, p.CPP2, p.EI, p.FederalTax, p.ProvincialTax, p.Rules)
	}
	return x.Date
}

func projectedMinor(g goalProjection) int64 {
	if g.ID == "" {
		return 0
	}
	return must(moneyMinor(g.Projected))
}

func goalEvidence(g goalProjection) string {
	if g.ID == "" {
		return "No goal"
	}
	text := "Target CAD " + g.Target + " by " + g.Deadline
	if g.Completion != "" {
		text += " · projected " + g.Completion
	}
	if g.Shortfall != nil {
		text += " · gap CAD " + *g.Shortfall
	}
	return text
}

func nodeValue(f replayFrame, id string) string {
	for _, n := range f.nodes {
		if n.ID == id {
			return n.Value
		}
	}
	return ""
}

// Follow only dependencies present together in one evaluated graph, including a removed edge.
func tracePath(before, after replayFrame, start string) []string {
	best := []string{start}
	for _, f := range []replayFrame{after, before} {
		path := []string{start}
		for _, id := range []string{"Income", "Forecast", "Goals", "Net worth"} {
			changed := nodeValue(before, id) != nodeValue(after, id)
			if id == "Forecast" && before.metrics.ShortfallDays != after.metrics.ShortfallDays {
				changed = true
			}
			if !changed {
				continue
			}
			for _, n := range f.nodes {
				if n.ID == id && slices.Contains(n.Inputs, path[len(path)-1]) {
					path = append(path, id)
				}
			}
		}
		if len(path) > len(best) {
			best = path
		}
	}
	return best
}
