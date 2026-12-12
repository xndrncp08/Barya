package main

import (
	"cmp"
	"context"
	"errors"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// savedScenario is a named branch. "pinned" scenarios evaluate against the wallet as it was at
// baseVersion, so their results never drift; "live" scenarios follow the current wallet.
type savedScenario struct {
	Goal        *savingsGoal     `json:"goal,omitempty"`
	ID          string           `json:"id"`
	Name        string           `json:"name"`
	ParentID    string           `json:"parentId,omitempty"`
	BaseVersion int64            `json:"baseVersion"`
	Refresh     string           `json:"refresh"`
	Archived    bool             `json:"archived"`
	Changes     []scenarioChange `json:"changes"`
}

func (s *savedScenario) validate() error {
	s.ID, s.ParentID = strings.ToLower(s.ID), strings.ToLower(s.ParentID)
	s.Name = strings.TrimSpace(s.Name)
	s.Refresh = cmp.Or(s.Refresh, "live")
	if !uuidPattern.MatchString(s.ID) || (s.ParentID != "" && !uuidPattern.MatchString(s.ParentID)) || !safeLabel(s.Name, 80) {
		return errors.New("name the scenario")
	}
	if (s.Refresh != "live" && s.Refresh != "pinned") || s.BaseVersion < 0 || s.BaseVersion > maxVersion || len(s.Changes) > 40 {
		return errors.New("choose live or pinned evaluation and up to 40 changes")
	}
	if s.Goal != nil {
		if err := s.Goal.validate(); err != nil {
			return err
		}
	}
	if s.Changes == nil {
		s.Changes = []scenarioChange{}
	}
	for i := range s.Changes {
		if err := s.Changes[i].validate(); err != nil {
			return err
		}
	}
	return nil
}

func postScenario(ctx context.Context, tx pgx.Tx, userID string, version int64, s *savedScenario) error {
	if s.BaseVersion >= version {
		return planError("a scenario can only be based on a wallet version that already exists")
	}
	definition, err := jsonText(s)
	if err != nil {
		return err
	}
	return replaceCurrent(ctx, tx, userID, version, "scenario", s.ID, `
		insert into barya.scenarios (user_id, id, valid_from, definition) values ($1, $2, $3, $4::text::jsonb)`,
		userID, s.ID, version, definition)
}

type branchResult struct {
	Gravity         []gravityNode    `json:"gravity"`
	GoalOverride    *savingsGoal     `json:"goalOverride,omitempty"`
	Goals           []goalProjection `json:"goals,omitempty"`
	GoalCalculation string           `json:"goalCalculation,omitempty"`
	ID              string           `json:"id"`
	Name            string           `json:"name"`
	ParentID        string           `json:"parentId,omitempty"`
	Refresh         string           `json:"refresh"`
	EvaluatedAt     int64            `json:"evaluatedAt"`
	Changes         []scenarioChange `json:"changes"`
	Points          []scenarioPoint  `json:"points"`
	Events          []forecastEvent  `json:"events"`
	Metrics         branchMetrics    `json:"metrics"`
	Assumptions     []string         `json:"assumptions"`
	nextPayday      string
	workRateNet     int64
	workRateMinute  int64
}

type multiverseRequest struct {
	Currency    string         `json:"currency"`
	AnchorDate  string         `json:"anchorDate"`
	Days        int            `json:"days"`
	ScenarioIDs []string       `json:"scenarioIds"`
	Draft       *savedScenario `json:"draft,omitempty"`
}

type multiverseResult struct {
	WalletVersion      int64          `json:"walletVersion"`
	CalculationVersion string         `json:"calculationVersion"`
	Currency           string         `json:"currency"`
	AnchorDate         string         `json:"anchorDate"`
	Baseline           branchResult   `json:"baseline"`
	Branches           []branchResult `json:"branches"`
}

func validProjection(currency, anchorDate string, days int) error {
	if !isCurrency(currency) {
		return errors.New("choose a supported currency")
	}
	if _, err := civilDate(anchorDate); err != nil || anchorDate > latestCivilDate() {
		return errors.New("anchor the projection on today or an earlier date")
	}
	if days < 30 || days > 365 {
		return errors.New("use a horizon of 30 to 365 days")
	}
	return nil
}

// evaluator caches loaded inputs per wallet version within one read-only snapshot.
type evaluator struct {
	ctx     context.Context
	tx      pgx.Tx
	userID  string
	request forecastRequest
	loaded  map[int64]forecastInputs
}

func (e *evaluator) branch(id, name string, version int64, changes []scenarioChange, overrides ...*savingsGoal) (branchResult, error) {
	in, ok := e.loaded[version]
	if !ok {
		var err error
		if in, err = loadForecast(e.ctx, e.tx, e.userID, e.request, version); err != nil {
			return branchResult{}, err
		}
		e.loaded[version] = in
	}
	anchor := civil(e.request.AnchorDate)
	end := anchor.AddDate(0, 0, e.request.Days)
	shaped, extra, debt, err := overlay(in, changes, e.request.Currency, anchor, end)
	if err != nil {
		return branchResult{}, err
	}
	projected, err := projectForecast(shaped, e.request, version, extra)
	if err != nil {
		return branchResult{}, err
	}
	result := branchResult{ID: id, Name: name, EvaluatedAt: version, Changes: changes, Points: projected.Points,
		Events: []forecastEvent{}, Metrics: summarize(shaped, projected, debt), Assumptions: projected.Assumptions}
	linked := false
	if e.request.Currency == "CAD" && (len(in.plans.Goals) > 0 || len(overrides) > 0 && overrides[0] != nil) {
		goals := slices.Clone(in.plans.Goals)
		if len(overrides) > 0 && overrides[0] != nil {
			goal := *overrides[0]
			result.GoalOverride = &goal
			goals = slices.DeleteFunc(goals, func(g savingsGoal) bool { return g.ID == goal.ID })
			goals = append(goals, goal)
		}
		var envelopes map[string]int64
		if slices.ContainsFunc(goals, func(g savingsGoal) bool { return g.Envelope != "" }) {
			linked = true
			state, err := readAutopilot(e.ctx, e.tx, e.userID, version)
			if err != nil {
				return branchResult{}, err
			}
			envelopes = goalEnvelopeBalances(state, goals)
		}
		result.Goals = projectGoals(projected, goals, envelopes)
		result.GoalCalculation = goalsVersion
	}
	result.Gravity = gravity(shaped, projected, result.Metrics, result.Goals, linked)
	for _, event := range projected.Events {
		if event.Kind == "hypothetical" {
			result.Events = append(result.Events, event)
		}
		if event.Kind == "paycheck" && event.Paycheck != nil {
			if result.nextPayday == "" {
				result.nextPayday = event.Date
			}
			result.workRateNet += event.minor
			result.workRateMinute += int64(event.Paycheck.RegularMinutes + event.Paycheck.OvertimeMin)
		}
	}
	if changes != nil {
		result.Assumptions = append(result.Assumptions, "Hypothetical changes are applied only inside this projection and never change the ledger or plans.")
	}
	return result, nil
}

func (s walletStore) multiverse(ctx context.Context, userID string, input multiverseRequest) (multiverseResult, error) {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return multiverseResult{}, err
	}
	defer tx.Rollback(ctx)
	version, err := readVersion(ctx, tx)
	if err != nil {
		return multiverseResult{}, err
	}
	current, err := readPlans(ctx, tx, userID, version)
	if err != nil {
		return multiverseResult{}, err
	}
	e := &evaluator{ctx: ctx, tx: tx, userID: userID, loaded: map[int64]forecastInputs{},
		request: forecastRequest{Currency: input.Currency, AnchorDate: input.AnchorDate, Days: input.Days}}
	result := multiverseResult{WalletVersion: version, CalculationVersion: multiverseVersion, Currency: input.Currency,
		AnchorDate: input.AnchorDate, Branches: []branchResult{}}
	if result.Baseline, err = e.branch("baseline", "Current plan", version, nil); err != nil {
		return multiverseResult{}, err
	}
	var chosen []savedScenario
	for _, id := range input.ScenarioIDs {
		at := slices.IndexFunc(current.Scenarios, func(s savedScenario) bool { return s.ID == strings.ToLower(id) })
		if at < 0 {
			return multiverseResult{}, errNotFound
		}
		chosen = append(chosen, current.Scenarios[at])
	}
	if input.Draft != nil {
		chosen = append(chosen, *input.Draft)
	}
	for _, scenario := range chosen {
		at := version
		if scenario.Refresh == "pinned" {
			at = min(scenario.BaseVersion, version)
		}
		branch, err := e.branch(scenario.ID, scenario.Name, at, scenario.Changes, scenario.Goal)
		if err != nil {
			return multiverseResult{}, err
		}
		branch.ParentID, branch.Refresh = scenario.ParentID, scenario.Refresh
		result.Branches = append(result.Branches, branch)
	}
	return result, tx.Commit(ctx)
}

func (s server) evaluateMultiverse(w http.ResponseWriter, r *http.Request, identity user) {
	var input multiverseRequest
	if !readJSON(w, r, &input, 64<<10) {
		return
	}
	err := validProjection(input.Currency, input.AnchorDate, input.Days)
	if err == nil && (len(input.ScenarioIDs) > 4 || (input.Draft != nil && len(input.ScenarioIDs) > 3)) {
		err = errors.New("compare up to four branches at once")
	}
	if err == nil && input.Draft != nil {
		err = input.Draft.validate()
	}
	if err != nil {
		writeProblem(w, http.StatusBadRequest, "invalid_request", err.Error())
		return
	}
	result, err := s.store.multiverse(r.Context(), identity.ID, input)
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

// Decision Lab ----------------------------------------------------------------------------------

type decisionRequest struct {
	Goal       *savingsGoal   `json:"goal,omitempty"`
	Currency   string         `json:"currency"`
	AnchorDate string         `json:"anchorDate"`
	Decision   scenarioChange `json:"decision"`
	// MonthlyCosts adds running costs to a vehicle or move decision.
	MonthlyCosts string `json:"monthlyCosts,omitempty"`
	Deposit      string `json:"deposit,omitempty"`
}

type decisionImpact struct {
	Immediate        string `json:"immediate"`
	BeforePayday     string `json:"beforePayday"`
	PaydayDate       string `json:"paydayDate,omitempty"`
	Day30            string `json:"day30"`
	Day90            string `json:"day90"`
	Day365           string `json:"day365"`
	WorkMinutes      int64  `json:"workMinutes"`
	ShortfallBefore  string `json:"shortfallBefore,omitempty"`
	ShortfallAfter   string `json:"shortfallAfter,omitempty"`
	ShortfallDays    int    `json:"shortfallDays"`
	RunwayDaysBefore int    `json:"runwayDaysBefore"`
	RunwayDaysAfter  int    `json:"runwayDaysAfter"`
}

type decisionOption struct {
	Name    string           `json:"name"`
	Changes []scenarioChange `json:"changes"`
	Branch  branchResult     `json:"branch"`
	Impact  decisionImpact   `json:"impact"`
}

type decisionResult struct {
	WalletVersion      int64            `json:"walletVersion"`
	CalculationVersion string           `json:"calculationVersion"`
	Baseline           branchResult     `json:"baseline"`
	Options            []decisionOption `json:"options"`
	Notes              []string         `json:"notes"`
}

// decisionOptions turns one decision into the scenario changes for each alternative. These templates
// live on the server so every client evaluates the same alternatives.
func decisionOptions(input decisionRequest) ([]decisionOption, error) {
	d := input.Decision
	running := []scenarioChange{}
	if input.MonthlyCosts != "" {
		running = append(running, scenarioChange{Kind: "recurring", Description: cmp.Or(d.Description, "Running costs") + " running costs",
			Date: d.Date, Amount: input.MonthlyCosts, Direction: "expense", Cadence: "monthly"})
	}
	var options []decisionOption
	switch d.Kind {
	case "loan":
		cash := scenarioChange{Kind: "purchase", Description: d.Description, Date: d.Date, Amount: d.Amount}
		options = []decisionOption{
			{Name: "Finance", Changes: append([]scenarioChange{d}, running...)},
			{Name: "Pay cash", Changes: append([]scenarioChange{cash}, running...)},
		}
	case "recurring":
		changes := []scenarioChange{d}
		if input.Deposit != "" {
			changes = append(changes, scenarioChange{Kind: "purchase", Description: cmp.Or(d.Description, "Move") + " deposit", Date: d.Date, Amount: input.Deposit})
		}
		options = []decisionOption{{Name: cmp.Or(d.Description, "Decision"), Changes: append(changes, running...)}}
	default:
		options = []decisionOption{{Name: cmp.Or(d.Description, changeKinds[d.Kind]), Changes: []scenarioChange{d}}}
	}
	for i := range options {
		for j := range options[i].Changes {
			if err := options[i].Changes[j].validate(); err != nil {
				return nil, err
			}
		}
	}
	return options, nil
}

func balanceOn(points []scenarioPoint, opening, date string) int64 {
	value := must(moneyMinor(opening))
	for _, p := range points {
		if p.Date > date {
			break
		}
		value = must(moneyMinor(p.Balance))
	}
	return value
}

func compareDecision(baseline, option branchResult, opening, anchorDate string, horizonOpening string) decisionImpact {
	anchor := civil(anchorDate)
	at := func(days int) string { return anchor.AddDate(0, 0, days).Format(time.DateOnly) }
	diff := func(date string) string {
		return wireMoney(balanceOn(option.Points, horizonOpening, date) - balanceOn(baseline.Points, horizonOpening, date))
	}
	impact := decisionImpact{Day30: diff(at(30)), Day90: diff(at(90)), Day365: diff(at(365)),
		ShortfallBefore: baseline.Metrics.FirstShortfall, ShortfallAfter: option.Metrics.FirstShortfall,
		ShortfallDays:    option.Metrics.ShortfallDays - baseline.Metrics.ShortfallDays,
		RunwayDaysBefore: baseline.Metrics.RunwayDays, RunwayDaysAfter: option.Metrics.RunwayDays}
	first := ""
	var spent int64
	for _, e := range option.Events {
		if first == "" {
			first = e.Date
		}
		if e.minor < 0 && e.Date <= at(30) {
			spent -= e.minor
		}
	}
	impact.Immediate = diff(cmp.Or(first, at(1)))
	if baseline.nextPayday != "" {
		impact.PaydayDate = baseline.nextPayday
		impact.BeforePayday = diff(civil(baseline.nextPayday).AddDate(0, 0, -1).Format(time.DateOnly))
	}
	// Equivalent working time uses estimated net pay per worked minute in the baseline.
	if baseline.workRateNet > 0 && baseline.workRateMinute > 0 {
		impact.WorkMinutes = (spent*baseline.workRateMinute + baseline.workRateNet - 1) / baseline.workRateNet
	}
	return impact
}

func (s walletStore) decide(ctx context.Context, userID string, input decisionRequest, options []decisionOption) (decisionResult, error) {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return decisionResult{}, err
	}
	defer tx.Rollback(ctx)
	version, err := readVersion(ctx, tx)
	if err != nil {
		return decisionResult{}, err
	}
	e := &evaluator{ctx: ctx, tx: tx, userID: userID, loaded: map[int64]forecastInputs{},
		request: forecastRequest{Currency: input.Currency, AnchorDate: input.AnchorDate, Days: 365}}
	result := decisionResult{WalletVersion: version, CalculationVersion: multiverseVersion, Options: []decisionOption{},
		Notes: []string{"Results compare the same 365-day projection with and without the decision. Nothing is saved until you keep it as a scenario."}}
	if result.Baseline, err = e.branch("baseline", "Current plan", version, nil); err != nil {
		return decisionResult{}, err
	}
	opening := wireMoney(e.loaded[version].opening)
	for i, option := range options {
		branch, err := e.branch("option-"+string(rune('a'+i)), option.Name, version, option.Changes, input.Goal)
		if err != nil {
			return decisionResult{}, err
		}
		option.Branch = branch
		option.Impact = compareDecision(result.Baseline, branch, opening, input.AnchorDate, opening)
		result.Options = append(result.Options, option)
	}
	if result.Baseline.workRateNet == 0 {
		result.Notes = append(result.Notes, "Working time is unavailable until estimated paycheques exist in the projection.")
	}
	return result, tx.Commit(ctx)
}

func (s server) evaluateDecision(w http.ResponseWriter, r *http.Request, identity user) {
	var input decisionRequest
	if !readJSON(w, r, &input, 32<<10) {
		return
	}
	err := validProjection(input.Currency, input.AnchorDate, 365)
	if err == nil && input.Goal != nil {
		err = input.Goal.validate()
	}
	var options []decisionOption
	if err == nil {
		for _, extra := range []string{input.MonthlyCosts, input.Deposit} {
			if extra != "" {
				if _, err = positiveAmount(extra); err != nil {
					break
				}
			}
		}
	}
	if err == nil {
		options, err = decisionOptions(input)
	}
	if err != nil {
		writeProblem(w, http.StatusBadRequest, "invalid_request", err.Error())
		return
	}
	result, err := s.store.decide(r.Context(), identity.ID, input, options)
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
