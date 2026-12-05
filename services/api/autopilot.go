package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strings"

	"github.com/jackc/pgx/v5"
)

const autopilotVersion = "autopilot-v1"

// automation is a user-authored rule. Actions only produce virtual records (envelope allocations,
// categories, inbox items); Autopilot never creates ledger entries or moves money.
type automation struct {
	ID         string             `json:"id"`
	Name       string             `json:"name"`
	Enabled    bool               `json:"enabled"`
	Trigger    automationTrigger  `json:"trigger"`
	Conditions []automationCheck  `json:"conditions"`
	Actions    []automationAction `json:"actions"`
	Since      int64              `json:"since"`
}

type automationTrigger struct {
	Kind      string `json:"kind"`
	Days      int    `json:"days,omitempty"`
	Threshold string `json:"threshold,omitempty"`
}

type automationCheck struct {
	Field string `json:"field"`
	Op    string `json:"op"`
	Value string `json:"value"`
}

type automationAction struct {
	Kind     string `json:"kind"`
	Envelope string `json:"envelope,omitempty"`
	Mode     string `json:"mode,omitempty"`
	Amount   string `json:"amount,omitempty"`
	Category string `json:"category,omitempty"`
	Title    string `json:"title,omitempty"`
	Days     int    `json:"days,omitempty"`
}

var (
	triggerKinds = map[string]bool{"paycheque_reconciled": true, "shift_changed": true, "transaction_recorded": true,
		"bill_upcoming": true, "balance_below": true, "savings_milestone": true}
	actionKinds = map[string]bool{"allocate": true, "reserve_bills": true, "categorize": true, "summary": true, "inbox_item": true, "notify": true}
)

func (a *automation) validate() error {
	a.ID, a.Name = strings.ToLower(a.ID), strings.TrimSpace(a.Name)
	if !uuidPattern.MatchString(a.ID) || !safeLabel(a.Name, 80) || !triggerKinds[a.Trigger.Kind] {
		return errors.New("name the automation and choose a supported trigger")
	}
	if len(a.Actions) < 1 || len(a.Actions) > 8 || len(a.Conditions) > 8 {
		return errors.New("use one to eight actions and up to eight conditions")
	}
	if a.Since < 0 || a.Since > maxVersion {
		return errors.New("the automation start revision is invalid")
	}
	if a.Conditions == nil {
		a.Conditions = []automationCheck{}
	}
	switch a.Trigger.Kind {
	case "bill_upcoming":
		if a.Trigger.Days < 1 || a.Trigger.Days > 30 {
			return errors.New("look ahead 1 to 30 days for upcoming bills")
		}
	case "balance_below", "savings_milestone":
		amount, ok := amountWithin(a.Trigger.Threshold, 0, 100_000_000_00)
		if !ok {
			return errors.New("enter the balance threshold")
		}
		a.Trigger.Threshold = wireMoney(amount)
		a.Trigger.Days = min(max(a.Trigger.Days, 7), 60)
	}
	for _, c := range a.Conditions {
		if (c.Field != "amount" && c.Field != "description") || (c.Op != "gt" && c.Op != "lt" && c.Op != "contains" && c.Op != "equals") ||
			!safeLabel(c.Value, 80) || (c.Field == "amount" && (c.Op == "contains" || c.Op == "equals")) {
			return errors.New("conditions compare an amount (greater or less than) or a description (contains or equals)")
		}
		if c.Field == "amount" {
			if _, err := moneyMinor(c.Value); err != nil {
				return errors.New("compare amounts with a value like 25.00")
			}
		}
	}
	for i := range a.Actions {
		act := &a.Actions[i]
		if !actionKinds[act.Kind] {
			return errors.New("choose a supported action")
		}
		switch act.Kind {
		case "allocate":
			high := int64(100_000_000_00)
			if act.Mode == "percent" {
				high = 10000
			} else if act.Mode != "fixed" {
				return errors.New("allocate a fixed amount or a percentage")
			}
			amount, ok := amountWithin(act.Amount, 1, high)
			if !ok || !safeLabel(act.Envelope, 60) {
				return errors.New("name the envelope and the amount to set aside")
			}
			act.Amount = wireMoney(amount)
		case "reserve_bills":
			if act.Days < 1 || act.Days > 31 {
				return errors.New("reserve bills due within 1 to 31 days")
			}
		case "categorize":
			if !safeLabel(act.Category, 40) || a.Trigger.Kind != "transaction_recorded" {
				return errors.New("categorize recorded transactions, and name the category")
			}
		case "inbox_item", "notify":
			if !safeLabel(act.Title, 120) {
				return errors.New("give the message a title")
			}
		}
	}
	return nil
}

// triggerEvent is one occurrence that can start a rule. Its key makes execution idempotent.
type triggerEvent struct {
	Key         string
	Description string
	Amount      int64
	Date        string
	EntryID     string
}

// autopilotRecord is a virtual output: an allocation, a category, or an inbox item.
type autopilotRecord struct {
	Kind     string `json:"kind"`
	Envelope string `json:"envelope,omitempty"`
	Amount   string `json:"amount,omitempty"`
	EntryID  string `json:"entryId,omitempty"`
	Category string `json:"category,omitempty"`
	Title    string `json:"title,omitempty"`
	Detail   string `json:"detail,omitempty"`
	Notify   bool   `json:"notify,omitempty"`
}

type autopilotRun struct {
	ID           string            `json:"id"`
	AutomationID string            `json:"automationId"`
	Automation   string            `json:"automation"`
	TriggerKey   string            `json:"triggerKey"`
	Trigger      string            `json:"trigger"`
	Status       string            `json:"status"`
	Error        string            `json:"error,omitempty"`
	Records      []autopilotRecord `json:"records"`
	Revision     int64             `json:"revision"`
}

func runID(automationID, key string) string {
	sum := sha256.Sum256([]byte("barya autopilot run\n" + automationID + "\n" + key))
	h := hex.EncodeToString(sum[:16])
	return h[:8] + "-" + h[8:12] + "-5" + h[13:16] + "-8" + h[17:20] + "-" + h[20:32]
}

type autopilotState struct {
	rules []automation
	runs  map[string]autopilotRun
}

func readAutopilot(ctx context.Context, tx pgx.Tx, userID string, version int64) (autopilotState, error) {
	state := autopilotState{runs: map[string]autopilotRun{}}
	rows, err := tx.Query(ctx, `select kind, definition::text from barya.settings where `+validAt+` and kind in ('automation', 'run')
		order by valid_from, id`, userID, version)
	if err != nil {
		return state, err
	}
	var kind, definition string
	_, err = pgx.ForEachRow(rows, []any{&kind, &definition}, func() error {
		if kind == "automation" {
			var a automation
			err := json.Unmarshal([]byte(definition), &a)
			state.rules = append(state.rules, a)
			return err
		}
		var run autopilotRun
		err := json.Unmarshal([]byte(definition), &run)
		state.runs[run.ID] = run
		return err
	})
	return state, err
}

// triggers lists the events for a rule from its start revision through version. Autopilot's own
// records are never trigger inputs, so a rule cannot trigger itself or another rule in a loop.
func triggers(ctx context.Context, tx pgx.Tx, userID string, rule automation, version int64, anchor string, project forecaster) ([]triggerEvent, error) {
	var events []triggerEvent
	switch rule.Trigger.Kind {
	case "transaction_recorded", "paycheque_reconciled":
		query := `select j.id::text, j.description, j.amount_minor, to_char(j.effective_on, 'YYYY-MM-DD')
			from barya.journal j join barya.mutations m using (user_id, id)
			where j.user_id = $1 and m.version > $2 and m.version <= $3 and j.kind in ('expense', 'income')
			order by m.version limit 500`
		if rule.Trigger.Kind == "paycheque_reconciled" {
			query = `select l.id::text || ':' || l.valid_from, 'Paycheque for period ending ' || to_char(l.period_end, 'YYYY-MM-DD'),
				(select coalesce(sum(j.amount_minor), 0) from barya.journal j where j.user_id = l.user_id and j.id = any(l.entry_ids)),
				to_char(l.period_end, 'YYYY-MM-DD')
				from barya.paycheque_links l where l.user_id = $1 and l.valid_from > $2 and l.valid_from <= $3 and l.decision = 'matched'
				order by l.valid_from limit 500`
		}
		rows, err := tx.Query(ctx, query, userID, rule.Since, version)
		if err != nil {
			return nil, err
		}
		var id, description, date string
		var amount int64
		_, err = pgx.ForEachRow(rows, []any{&id, &description, &amount, &date}, func() error {
			event := triggerEvent{Key: rule.Trigger.Kind + ":" + id, Description: description, Amount: amount, Date: date}
			if rule.Trigger.Kind == "transaction_recorded" {
				event.EntryID = id
			}
			events = append(events, event)
			return nil
		})
		return events, err
	case "shift_changed":
		rows, err := tx.Query(ctx, `select distinct m.version from barya.mutations m where m.user_id = $1 and m.version > $2 and m.version <= $3
			and m.kind in ('shift', 'retire') and exists (select 1 from barya.shifts s where s.user_id = m.user_id and m.version in (s.valid_from, s.valid_to))
			order by m.version limit 500`,
			userID, rule.Since, version)
		if err != nil {
			return nil, err
		}
		revisions, err := pgx.CollectRows(rows, pgx.RowTo[int64])
		for _, r := range revisions {
			events = append(events, triggerEvent{Key: fmt.Sprintf("shift_changed:%d", r), Description: "Shifts changed"})
		}
		return events, err
	}
	forecast, err := project(max(rule.Trigger.Days, 7))
	if err != nil {
		return nil, err
	}
	switch rule.Trigger.Kind {
	case "bill_upcoming":
		for _, e := range forecast.Events {
			if e.Kind == "obligation" && dayCount(civil(anchor), civil(e.Date)) <= rule.Trigger.Days {
				events = append(events, triggerEvent{Key: "bill_upcoming:" + e.key, Description: e.Description, Amount: -e.minor, Date: e.Date})
			}
		}
	case "balance_below":
		if lowest := must(moneyMinor(forecast.LowestBalance)); lowest < must(moneyMinor(rule.Trigger.Threshold)) {
			date := forecast.FirstShortfall
			for _, p := range forecast.Points {
				if date == "" && p.Balance == forecast.LowestBalance {
					date = p.Date
				}
			}
			// One episode per threshold and month, so a shortfall that moves by a day does not fire again.
			events = append(events, triggerEvent{Key: "balance_below:" + rule.Trigger.Threshold + ":" + date[:7],
				Description: "Projected cash falls to " + forecast.LowestBalance, Amount: lowest, Date: date})
		}
	case "savings_milestone":
		var savings int64
		if err := tx.QueryRow(ctx, `select coalesce(sum(case when j.debit_id = a.id then abs(j.amount_minor) else -abs(j.amount_minor) end), 0)
			from barya.accounts a join barya.journal j on j.user_id = a.user_id and a.id in (j.debit_id, j.credit_id)
			join barya.mutations m on m.user_id = j.user_id and m.id = j.id
			where a.user_id = $1 and a.kind = 'savings' and a.currency = 'CAD' and m.version <= $2`, userID, version).Scan(&savings); err != nil {
			return nil, err
		}
		if savings >= must(moneyMinor(rule.Trigger.Threshold)) {
			events = append(events, triggerEvent{Key: "savings_milestone:" + rule.Trigger.Threshold, Description: "Savings reached " + rule.Trigger.Threshold, Amount: savings})
		}
	}
	return events, nil
}

func (c automationCheck) matches(e triggerEvent) bool {
	switch c.Field {
	case "amount":
		value := must(moneyMinor(c.Value))
		if c.Op == "gt" {
			return abs64(e.Amount) > value
		}
		return abs64(e.Amount) < value
	default:
		if c.Op == "equals" {
			return strings.EqualFold(strings.TrimSpace(e.Description), c.Value)
		}
		return strings.Contains(merchant(e.Description), merchant(c.Value))
	}
}

// execute performs a rule's actions for one event. A failure is recorded on the run so it can be
// retried; nothing partial is kept.
func execute(rule automation, event triggerEvent, version int64, anchor string, project forecaster) autopilotRun {
	run := autopilotRun{ID: runID(rule.ID, event.Key), AutomationID: rule.ID, Automation: rule.Name, TriggerKey: event.Key,
		Trigger: event.Description, Status: "succeeded", Records: []autopilotRecord{}, Revision: version}
	for _, act := range rule.Actions {
		switch act.Kind {
		case "allocate":
			amount := must(moneyMinor(act.Amount))
			if act.Mode == "percent" {
				amount = roundCents(mul(cents(abs64(event.Amount)), cents(amount), big1over100))
			}
			run.Records = append(run.Records, autopilotRecord{Kind: "allocation", Envelope: act.Envelope, Amount: wireMoney(amount),
				Detail: "Set aside from " + event.Description})
		case "reserve_bills":
			forecast, err := project(max(act.Days, 7))
			if err != nil {
				run.Status, run.Error, run.Records = "failed", "the forecast was unavailable", []autopilotRecord{}
				return run
			}
			for _, e := range forecast.Events {
				if e.Kind == "obligation" && dayCount(civil(anchor), civil(e.Date)) <= act.Days {
					run.Records = append(run.Records, autopilotRecord{Kind: "allocation", Envelope: e.Description, Amount: wireMoney(-e.minor),
						Detail: "Reserved for the bill due " + e.Date})
				}
			}
		case "categorize":
			if event.EntryID == "" {
				run.Status, run.Error, run.Records = "failed", "only recorded transactions can be categorized", []autopilotRecord{}
				return run
			}
			run.Records = append(run.Records, autopilotRecord{Kind: "category", EntryID: event.EntryID, Category: act.Category})
		case "summary":
			total := int64(0)
			for _, r := range run.Records {
				if r.Kind == "allocation" {
					total += must(moneyMinor(r.Amount))
				}
			}
			run.Records = append(run.Records, autopilotRecord{Kind: "inbox", Title: rule.Name + ": " + event.Description,
				Detail: fmt.Sprintf("%s set aside across %d envelopes.", wireMoney(total), len(run.Records))})
		case "inbox_item", "notify":
			run.Records = append(run.Records, autopilotRecord{Kind: "inbox", Title: act.Title, Detail: event.Description, Notify: act.Kind == "notify"})
		}
	}
	return run
}

var big1over100 = rat("0.01")

type autopilotResult struct {
	WalletVersion      int64          `json:"walletVersion"`
	CalculationVersion string         `json:"calculationVersion"`
	DryRun             bool           `json:"dryRun"`
	Runs               []autopilotRun `json:"runs"`
	History            []autopilotRun `json:"history"`
	Envelopes          []envelope     `json:"envelopes"`
	Rules              []automation   `json:"rules"`
}

type envelope struct {
	Name   string `json:"name"`
	Amount string `json:"amount"`
}

const (
	autopilotLimit = 100
	autopilotRules = 25
)

// forecaster returns a CAD projection of the given length; one run computes each length once.
type forecaster func(days int) (forecastResult, error)

// plan works out pending runs inside one read snapshot. Already-recorded runs are skipped, so each
// (rule, event) pair executes once no matter how often or from how many devices Autopilot runs.
func (s walletStore) planAutopilot(ctx context.Context, tx pgx.Tx, userID, anchor string, version int64, only string, dryRun bool) ([]autopilotRun, autopilotState, error) {
	state, err := readAutopilot(ctx, tx, userID, version)
	if err != nil {
		return nil, state, err
	}
	projections := map[int]forecastResult{}
	project := func(days int) (forecastResult, error) {
		if cached, ok := projections[days]; ok {
			return cached, nil
		}
		result, err := forecastAt(ctx, tx, userID, forecastRequest{Currency: "CAD", AnchorDate: anchor, Days: days}, version)
		projections[days] = result
		return result, err
	}
	var pending []autopilotRun
	evaluated := 0
	for _, rule := range state.rules {
		// A named rule can be previewed before it is enabled; only enabled rules ever write.
		preview := dryRun && only != "" && rule.ID == only
		if (!rule.Enabled && !preview) || (only != "" && rule.ID != only) {
			continue
		}
		if evaluated++; evaluated > autopilotRules {
			break
		}
		events, err := triggers(ctx, tx, userID, rule, version, anchor, project)
		if err != nil {
			return nil, state, err
		}
		for _, event := range events {
			if prior, done := state.runs[runID(rule.ID, event.Key)]; done && prior.Status == "succeeded" {
				continue
			}
			if !slices.ContainsFunc(rule.Conditions, func(c automationCheck) bool { return !c.matches(event) }) {
				pending = append(pending, execute(rule, event, version, anchor, project))
			}
			if len(pending) >= autopilotLimit {
				return pending, state, nil
			}
		}
	}
	return pending, state, nil
}

func summarizeAutopilot(state autopilotState, version int64, dryRun bool, runs []autopilotRun) autopilotResult {
	result := autopilotResult{WalletVersion: version, CalculationVersion: autopilotVersion, DryRun: dryRun, Runs: runs,
		History: []autopilotRun{}, Envelopes: []envelope{}, Rules: state.rules}
	if result.Runs == nil {
		result.Runs = []autopilotRun{}
	}
	if result.Rules == nil {
		result.Rules = []automation{}
	}
	totals := map[string]int64{}
	for _, run := range state.runs {
		result.History = append(result.History, run)
		for _, r := range run.Records {
			if r.Kind == "allocation" && run.Status == "succeeded" {
				totals[r.Envelope] += must(moneyMinor(r.Amount))
			}
		}
	}
	slices.SortFunc(result.History, func(a, b autopilotRun) int { return int(b.Revision - a.Revision) })
	result.History = result.History[:min(len(result.History), 50)]
	for _, name := range slices.Sorted(mapKeys(totals)) {
		result.Envelopes = append(result.Envelopes, envelope{Name: name, Amount: wireMoney(totals[name])})
	}
	return result
}

func mapKeys(m map[string]int64) func(func(string) bool) {
	return func(yield func(string) bool) {
		for k := range m {
			if !yield(k) {
				return
			}
		}
	}
}

func (s walletStore) autopilot(ctx context.Context, userID, anchor string, dryRun bool, only string) (autopilotResult, error) {
	for attempt := 0; ; attempt++ {
		tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
		if err != nil {
			return autopilotResult{}, err
		}
		version, err := readVersion(ctx, tx)
		if err != nil {
			tx.Rollback(ctx)
			return autopilotResult{}, err
		}
		runs, state, err := s.planAutopilot(ctx, tx, userID, anchor, version, only, dryRun)
		tx.Rollback(ctx)
		if err != nil {
			return autopilotResult{}, err
		}
		if dryRun || len(runs) == 0 {
			return summarizeAutopilot(state, version, dryRun, runs), nil
		}
		// The run is written as one wallet mutation, so it syncs, retries idempotently and keeps history.
		keys := make([]string, 0, len(runs))
		for _, run := range runs {
			keys = append(keys, run.ID)
		}
		expected := version
		// The batch identity includes the revision: a retried failure at a later revision is a new request.
		request := mutation{ID: runID("batch", fmt.Sprintf("%d:%s", version, strings.Join(keys, ","))), ExpectedVersion: &expected, Kind: "autopilot", Runs: runs}
		if _, err := s.apply(ctx, userID, request, 0); err != nil {
			if errors.Is(err, errVersionConflict) && attempt < 2 {
				continue // another device wrote first; replan against the new revision
			}
			return autopilotResult{}, err
		}
		tx, err = s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
		if err != nil {
			return autopilotResult{}, err
		}
		defer tx.Rollback(ctx)
		version, _ = readVersion(ctx, tx)
		state, err = readAutopilot(ctx, tx, userID, version)
		if err != nil {
			return autopilotResult{}, err
		}
		return summarizeAutopilot(state, version, false, runs), tx.Commit(ctx)
	}
}

func (s server) runAutopilot(w http.ResponseWriter, r *http.Request, identity user) {
	var input struct {
		AnchorDate   string `json:"anchorDate"`
		DryRun       bool   `json:"dryRun"`
		AutomationID string `json:"automationId"`
	}
	if !readJSON(w, r, &input, 1<<10) {
		return
	}
	if _, err := civilDate(input.AnchorDate); err != nil || input.AnchorDate > latestCivilDate() ||
		(input.AutomationID != "" && !uuidPattern.MatchString(input.AutomationID)) {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "anchor Autopilot on today")
		return
	}
	result, err := s.store.autopilot(r.Context(), identity.ID, input.AnchorDate, input.DryRun, strings.ToLower(input.AutomationID))
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func postAutopilot(ctx context.Context, tx pgx.Tx, userID string, version int64, runs []autopilotRun) error {
	for _, run := range runs {
		run.Revision = version
		var done bool
		if err := tx.QueryRow(ctx, `select exists (select 1 from barya.settings where user_id = $1 and id = $2 and valid_to is null
			and definition ->> 'status' = 'succeeded')`, userID, run.ID).Scan(&done); err != nil {
			return err
		}
		if done {
			continue
		}
		if err := postSetting(ctx, tx, userID, version, "run", run.ID, run); err != nil {
			return err
		}
	}
	return nil
}
