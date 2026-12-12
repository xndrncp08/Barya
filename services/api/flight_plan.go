package main

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strings"

	"github.com/jackc/pgx/v5"
)

type milestone struct {
	ID               string `json:"id"`
	Date             string `json:"date"`
	Kind             string `json:"kind"`
	GravityNode      string `json:"gravityNode"`
	Basis            string `json:"basis"`
	Title            string `json:"title"`
	Action           string `json:"action"`
	Dependency       string `json:"dependency"`
	Metric           string `json:"metric,omitempty"`
	Amount           string `json:"amount,omitempty"`
	Attention        bool   `json:"attention"`
	GoalID           string `json:"goalId,omitempty"`
	ProposedDeadline string `json:"proposedDeadline,omitempty"`
}

type flightPlan struct {
	WalletVersion      int64           `json:"walletVersion"`
	AnchorDate         string          `json:"anchorDate"`
	CalculationVersion string          `json:"calculationVersion"`
	Sources            []string        `json:"sources"`
	Points             []scenarioPoint `json:"points"`
	Milestones         []milestone     `json:"milestones"`
}

func (s server) flightPlan(w http.ResponseWriter, r *http.Request, identity user) {
	var input reviewRequest
	if !readJSON(w, r, &input, 1<<10) {
		return
	}
	if anchor, err := civilDate(input.AnchorDate); err != nil || input.AnchorDate > latestCivilDate() || anchor.Year() < 2000 {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "Choose a valid date through today.")
		return
	}
	plan, err := s.store.flightPlan(r.Context(), identity.ID, input.AnchorDate)
	if errors.Is(err, errScenarioOverflow) {
		writeProblem(w, http.StatusUnprocessableEntity, "forecast_overflow", err.Error())
	} else if err != nil {
		writeStoreError(w, err)
	} else {
		writeJSON(w, http.StatusOK, plan)
	}
}

func (s walletStore) flightPlan(ctx context.Context, userID, day string) (flightPlan, error) {
	findings, version, err := s.sentinel(ctx, userID, day)
	if err != nil {
		return flightPlan{}, err
	}
	// Like Inbox, pin every subsequent read to the revision Sentinel evaluated.
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return flightPlan{}, err
	}
	defer tx.Rollback(ctx)
	base, err := readProjection(ctx, tx, userID, day, version)
	if err != nil {
		return flightPlan{}, err
	}
	return makeFlightPlan(base.forecast, base.inputs.credit, base.inputs.plans.Goals, base.pools, findings), tx.Commit(ctx)
}

type projectionBase struct {
	inputs   forecastInputs
	forecast forecastResult
	pools    map[string]int64
}

func readProjection(ctx context.Context, tx pgx.Tx, userID, day string, version int64) (projectionBase, error) {
	req := forecastRequest{Currency: "CAD", AnchorDate: day, Days: 90}
	in, err := loadForecast(ctx, tx, userID, req, version)
	if err != nil {
		return projectionBase{}, err
	}
	forecast, err := projectForecast(in, req, version, nil)
	if err != nil {
		return projectionBase{}, err
	}
	var pools map[string]int64
	if slices.ContainsFunc(in.plans.Goals, func(g savingsGoal) bool { return g.Envelope != "" }) {
		state, err := readAutopilot(ctx, tx, userID, version)
		if err != nil {
			return projectionBase{}, err
		}
		pools = goalEnvelopeBalances(state, in.plans.Goals)
	}
	return projectionBase{in, forecast, pools}, nil
}

func makeFlightPlan(f forecastResult, credit int64, goals []savingsGoal, pools map[string]int64, findings []finding) flightPlan {
	day := f.AnchorDate
	plan := flightPlan{WalletVersion: f.WalletVersion, AnchorDate: day, CalculationVersion: "flight-plan-v1",
		Sources: append([]string{f.CalculationVersion, goalsVersion, sentinelVersion}, f.Assumptions...),
		Points:  append([]scenarioPoint{{Date: day, Balance: f.OpeningBalance, Change: "0.00", minor: f.opening}}, f.Points...)}
	end := plan.Points[len(plan.Points)-1].Date
	add := func(m milestone) {
		switch m.Kind {
		case "paycheck":
			m.GravityNode = "Income"
		case "scheduled":
			m.GravityNode = "Income"
			if strings.HasPrefix(m.Amount, "-") {
				m.GravityNode = "Expenses"
			}
		case "obligation":
			m.GravityNode = "Expenses"
		case "goal":
			m.GravityNode = "Goals"
		case "debt":
			m.GravityNode = "Credit"
		default:
			m.GravityNode = "Forecast"
		}
		plan.Milestones = append(plan.Milestones, m)
	}
	low := plan.Points[0]
	short := ""
	for _, p := range plan.Points {
		if p.minor < low.minor {
			low = p
		}
		if short == "" && p.minor < 0 {
			short = p.Date
		}
	}
	if short != "" {
		add(milestone{ID: "shortfall", Kind: "shortfall", Date: short, Basis: "estimated", Attention: true,
			Title: "Close the cash gap", Metric: "Lowest cash", Amount: low.Balance,
			Action:     "Compare an earlier deposit or a smaller expense before the first negative balance.",
			Dependency: "Cash first falls below zero on " + short + " and reaches its low on " + low.Date + ". Virtual savings do not reduce cash."})
	} else if low.minor > 0 {
		add(milestone{ID: "buffer", Kind: "opportunity", Date: low.Date, Basis: "estimated",
			Title: "Review your cash cushion", Metric: "Lowest cash", Amount: low.Balance,
			Action:     "Test a savings strategy against this low point before increasing contributions.",
			Dependency: "This minimum includes forecast pay and bills through " + end + ". It does not cover unplanned spending or reserve virtual goals."})
	}
	if credit < 0 {
		add(milestone{ID: "credit", Kind: "debt", Date: day, Basis: "confirmed", Title: "Check your card statements",
			Metric: "Net card balance", Amount: wireMoney(credit), Action: "Check payment dates and minimums with your card issuers. Model any missing payment before committing cash.",
			Dependency: "Opening credit balances affect net worth. Only recorded cash payments or planned bills enter the forecast."})
	}
	for _, finding := range findings {
		if finding.Status != "open" || (finding.Rule == "cash_shortfall" && short != "" && finding.Severity == "critical") {
			continue
		}
		add(milestone{ID: "sentinel:" + finding.Fingerprint, Kind: "sentinel", Date: day, Basis: "estimated", Title: finding.Title,
			Attention: finding.Severity != "info", Metric: "Sentinel impact", Amount: finding.Impact,
			Action: "Review the evidence in Inbox. " + finding.Why, Dependency: finding.Limitations})
	}
	lastPay := ""
	for _, e := range f.Events {
		m := milestone{ID: e.key, Date: e.Date, Kind: e.Kind, Basis: e.Basis, Title: e.Description, Amount: e.Amount}
		switch e.Kind {
		case "paycheck":
			m.Metric = "Net pay"
			m.Action = "Check hours and deductions against your pay statement. Match the deposit when it posts."
			m.Dependency = "This estimate leaves the forecast once the deposit is matched."
			if e.Paycheck != nil {
				m.Dependency = fmt.Sprintf("Pay period %s to %s · %d shifts · %s. %s", e.Paycheck.PeriodStart, e.Paycheck.PeriodEnd, e.Paycheck.ShiftCount, e.Paycheck.Rules, m.Dependency)
			}
			lastPay = e.Date
		case "obligation":
			m.Metric = "Planned outflow"
			m.Action = "Check that cash is available before this bill is due. Compare a timing change if needed."
			m.Dependency = "No estimated paycheque precedes this bill in the plan."
			if lastPay != "" {
				m.Dependency = "Previous estimated payday: " + lastPay + ". Check that the deposit arrives before the bill."
			}
		default:
			m.Metric = "Recorded change"
			m.Action = "Check this scheduled entry against the account before adding another."
			m.Dependency = "The entry already counts in cash on its effective date."
		}
		add(m)
	}
	definitions := map[string]savingsGoal{}
	for _, g := range goals {
		definitions[g.ID] = g
	}
	firstFunded := ""
	for _, g := range projectGoals(f, goals, pools) {
		saved := definitions[g.ID]
		m := milestone{ID: "goal:" + g.ID, GoalID: g.ID, Kind: "goal", Basis: "estimated", Title: g.Name,
			Date: max(day, min(end, g.Deadline)), Metric: "Projected by " + end, Amount: g.Projected,
			Action: g.Explanation, Dependency: fmt.Sprintf("Priority %d · target CAD %s by %s. ", saved.Priority, g.Target, g.Deadline)}
		if firstFunded != "" {
			m.Dependency += firstFunded + " takes precedence for available cash. "
		}
		if g.Projected != "0.00" && firstFunded == "" {
			firstFunded = g.Name
		}
		if g.Completion != "" && g.Completion <= g.Deadline {
			m.Date = g.Completion
			m.Action = "Check your target on the estimated completion date. " + m.Action
		} else if g.Shortfall != nil && *g.Shortfall != "0.00" {
			m.Attention = true
			m.Metric = "Deadline gap"
			m.Amount = *g.Shortfall
			if g.RequiredWeekly != nil {
				m.Dependency += "The weekly pace needed is CAD " + *g.RequiredWeekly + ". "
			}
			if g.Completion != "" {
				m.ProposedDeadline = g.Completion
				m.Action += " Review moving the deadline to " + g.Completion + "."
				m.Dependency += "This estimate protects bills for 90 days. Goals checks a full year."
			}
		} else if g.Deadline < day {
			m.Attention = true
		}
		m.Dependency = strings.TrimSpace(m.Dependency)
		add(m)
	}
	if len(plan.Milestones) == 0 {
		add(milestone{ID: "start", Date: day, Kind: "opportunity", Basis: "planned", Title: "Build your first cash forecast",
			Action: "Add expected bills or set a savings target to see the next milestones.", Dependency: "There are no upcoming CAD cash events in this period."})
	}
	slices.SortStableFunc(plan.Milestones, func(a, b milestone) int {
		if a.Date != b.Date {
			return cmp.Compare(a.Date, b.Date)
		}
		if a.Attention == b.Attention {
			return 0
		}
		if a.Attention {
			return -1
		}
		return 1
	})
	return plan
}
