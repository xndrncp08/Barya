package main

import (
	"context"
	"errors"
	"fmt"
	"math/big"
	"net/http"
	"slices"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
)

type pulseResult struct {
	WalletVersion      int64       `json:"walletVersion"`
	AnchorDate         string      `json:"anchorDate"`
	GeneratedAt        time.Time   `json:"generatedAt"`
	CalculationVersion string      `json:"calculationVersion"`
	Sources            []string    `json:"sources"`
	Indicators         []indicator `json:"indicators"`
}

type indicator struct {
	ID             string    `json:"id"`
	Name           string    `json:"name"`
	Unit           string    `json:"unit"`
	Basis          string    `json:"basis"`
	Formula        string    `json:"formula"`
	Threshold      string    `json:"threshold"`
	GravityNode    string    `json:"gravityNode"`
	Alert          string    `json:"alert,omitempty"`
	MilestoneID    string    `json:"milestoneId,omitempty"`
	Recommendation string    `json:"recommendation,omitempty"`
	Points         []reading `json:"points"`
}
type reading struct {
	Version int64  `json:"version"`
	State   string `json:"state"`
	Value   string `json:"value,omitempty"`
	Note    string `json:"note"`
}

func (s server) pulse(w http.ResponseWriter, r *http.Request, identity user) {
	var input reviewRequest
	if !readJSON(w, r, &input, 1024) {
		return
	}
	if d, err := civilDate(input.AnchorDate); err != nil || d.Year() < 2000 || input.AnchorDate > latestCivilDate() {
		writeProblem(w, 400, "invalid_request", "Choose a valid date through today.")
		return
	}
	result, err := s.store.pulse(r.Context(), identity.ID, input.AnchorDate)
	if errors.Is(err, errScenarioOverflow) {
		writeProblem(w, 422, "forecast_overflow", "Pulse exceeds the supported range.")
	} else if err != nil {
		writeStoreError(w, err)
	} else {
		writeJSON(w, 200, result)
	}
}

func (s walletStore) pulse(ctx context.Context, userID, day string) (pulseResult, error) {
	var result pulseResult
	findings, version, err := s.sentinel(ctx, userID, day)
	if err != nil {
		return result, err
	}
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return result, err
	}
	defer tx.Rollback(ctx)
	result = pulseResult{WalletVersion: version, AnchorDate: day, CalculationVersion: "pulse-v1"}
	// Keep the anchor fixed across the same eight revisions available in Black Box.
	for v := max(0, version-7); v <= version; v++ {
		base, err := readProjection(ctx, tx, userID, day, v)
		if err != nil {
			return result, err
		}
		posted, err := readPulseLedger(ctx, tx, userID, day, v)
		if err != nil {
			return result, err
		}
		sample, err := indicators(base, posted)
		if err != nil {
			return result, err
		}
		if result.Indicators == nil {
			result.Indicators = sample
		} else {
			for i, m := range sample {
				result.Indicators[i].Points = append(result.Indicators[i].Points, m.Points[0])
			}
		}
		if v == version {
			plan := makeFlightPlan(base.forecast, base.inputs.credit, base.inputs.plans.Goals, base.pools, findings)
			result.Sources = plan.Sources
			linkPulse(result.Indicators, findings, plan.Milestones)
		}
	}
	result.GeneratedAt = time.Now().UTC()
	return result, tx.Commit(ctx)
}

type pulseLedger struct {
	cash, card     bool
	history        int
	income         [3]int64
	expenses, owed int64
}

// Count an original entry only until its reversal takes effect. Card credits never offset other cards.
func readPulseLedger(ctx context.Context, tx pgx.Tx, userID, day string, v int64) (pulseLedger, error) {
	var p pulseLedger
	err := tx.QueryRow(ctx, `
 with accounts as (
   select a.id,a.kind from barya.accounts a join barya.mutations m using(user_id,id)
   where a.user_id=$1 and a.currency='CAD' and m.version<=$2
 ), posted as (
   select j.*, $3::text::date-j.effective_on as age from barya.journal j join barya.mutations m using(user_id,id)
   where j.user_id=$1 and j.currency='CAD' and m.version<=$2 and j.effective_on<=$3::text::date
 ), active as (
   select * from posted where age<90 and not exists(select 1 from posted r where r.reversal_of=posted.id)
 ), cards as (
   select a.id,sum(case when debit_id=a.id then abs(amount_minor) else -abs(amount_minor) end) balance
   from accounts a join posted on a.id in (debit_id,credit_id) where a.kind='credit' group by a.id
 )
 select exists(select from accounts where kind in ('cash','chequing','savings')),exists(select from accounts where kind='credit'),
   coalesce((select max(age)+1 from posted),0),
   coalesce(sum(amount_minor) filter(where kind='income' and age<30),0),
   coalesce(sum(amount_minor) filter(where kind='income' and age between 30 and 59),0),
   coalesce(sum(amount_minor) filter(where kind='income' and age>=60),0),
   coalesce(sum(amount_minor) filter(where kind='expense' and age<30),0),
   coalesce((select sum(-balance) from cards where balance<0),0)
 from active`, userID, v, day).Scan(&p.cash, &p.card, &p.history, &p.income[0], &p.income[1], &p.income[2], &p.expenses, &p.owed)
	return p, err
}

func indicators(base projectionBase, p pulseLedger) ([]indicator, error) {
	f := base.forecast
	metrics := summarize(base.inputs, f, nil)
	var bills, savings int64
	low := f.opening
	for _, point := range f.Points[:30] {
		low = min(low, point.minor)
	}
	for _, event := range f.Events {
		if event.Kind == "obligation" && event.Date <= f.Points[29].Date {
			next, err := reconciliationDifference(bills, event.minor)
			if err != nil {
				return nil, errScenarioOverflow
			}
			bills = next
		}
	}
	goals := projectGoals(f, base.inputs.plans.Goals, base.pools)
	late, unfinished := false, false
	for _, g := range goals {
		savings += must(moneyMinor(g.Points[30].Amount)) - must(moneyMinor(g.Funded))
		late = late || g.Shortfall != nil && *g.Shortfall != "0.00" || g.Deadline < f.AnchorDate && g.Funded != g.Target
		unfinished = unfinished || g.Completion == ""
	}
	high, weak := slices.Max(p.income[:]), slices.Min(p.income[:])
	status := func(critical, caution bool) string {
		if critical {
			return "critical"
		}
		if caution {
			return "caution"
		}
		return "healthy"
	}
	var result []indicator
	add := func(id, name, node, basis, formula, threshold string, value int64, state, note, missing string, available bool) {
		unit, amount := "CAD", wireMoney(value)
		if id == "runway" {
			unit, amount = "days", strconv.FormatInt(value, 10)
		}
		if !available {
			state, amount, note = "insufficient", "", "Need "+missing+"."
		}
		result = append(result, indicator{ID: id, Name: name, GravityNode: node, Basis: basis, Unit: unit, Formula: formula, Threshold: threshold, Points: []reading{{f.WalletVersion, state, amount, note}}})
	}
	add("liquidity", "Liquidity", "Accounts", "confirmed", "Opening cash, chequing and savings through the anchor date. Includes virtual reserves. Credit is separate.", "Negative is critical. Zero cash or cash below the next 30 days of bills is caution. Otherwise healthy.",
		f.opening, status(f.opening < 0, f.opening == 0 || f.opening < bills), "CAD "+wireMoney(bills)+" in bills due within 30 days.", "a CAD cash account", p.cash)
	add("runway", "Cash runway", "Forecast", "estimated", "Day 90 cash divided by the higher daily cost of the last 90 days of cash expenses or the next 90 days of bills. Daily costs round down to cents. Counts whole days without further income, starting at zero for nonpositive cash. Excludes card spending.", "Below 7 days is critical. Below 30 is caution. Otherwise healthy. An interim shortfall can still occur.",
		int64(metrics.RunwayDays), status(metrics.RunwayDays < 7, metrics.RunwayDays < 30), "CAD "+f.EndingBalance+" on day 90 at CAD "+metrics.DailyOutflow+" per day.", "cash and a positive daily cost", p.cash && metrics.DailyOutflow != "0.00")
	add("stability", "Income stability", "Income", "confirmed", "Highest minus lowest posted income across three consecutive 30-day periods ending on the anchor date. Pay dates and missing imports can widen the range.", "A lowest period at or below half the highest is critical. A range over 20% of the highest is caution. Otherwise healthy.",
		high-weak, status(weak <= high/2, weak < high-high/5), fmt.Sprintf("Oldest to newest · CAD %s / %s / %s.", wireMoney(p.income[2]), wireMoney(p.income[1]), wireMoney(p.income[0])), "90 days of ledger history with income", p.history >= 90 && high > 0)
	pressure := new(big.Rat).SetFrac64(p.expenses, max(1, p.income[0]))
	add("spending", "Spending pressure", "Expenses", "confirmed", "Posted expenses, including credit purchases, compared with posted income over 30 days. Excludes transfers and reversed entries. History starts with the first CAD posting.", "Above income is critical. At least 90% of income is caution. Otherwise healthy.",
		p.expenses, status(p.expenses > p.income[0], pressure.Cmp(big.NewRat(9, 10)) >= 0), "CAD "+wireMoney(p.expenses)+" spent against CAD "+wireMoney(p.income[0])+" income.", "30 days of history and income in that window", p.history >= 30 && p.income[0] > 0)
	add("debt", "Debt burden", "Credit", "confirmed", "Sum of amounts owed on CAD cards. Credit balances on other cards cannot offset debt. Excludes hypothetical loans, interest and unrecorded debt.", "More owed than available cash is critical. Any other debt is caution. No debt is healthy.",
		p.owed, status(p.owed > max(0, f.opening), p.owed > 0), "CAD "+wireMoney(p.owed)+" owed against CAD "+f.OpeningBalance+" cash.", "a CAD credit card and a cash account", p.card && p.cash)
	add("savings", "Savings velocity", "Goals", "estimated", "Additional virtual goal funding over the next 30 days, excluding opening envelope funding. Uses the 90-day projection. No money moves.", "A missed deadline in view is critical. An unfinished goal at day 90 is caution. Otherwise healthy.",
		savings, status(late, unfinished), fmt.Sprintf("CAD %s in new allocations across %d goals.", wireMoney(savings), len(goals)), "an active CAD goal and cash account", len(goals) > 0 && p.cash)
	add("bills", "Upcoming obligations", "Expenses", "planned", "Scheduled CAD cash bills due in the next 30 days. Unentered and card-paid bills are excluded. The cash low includes estimated pay.", "A negative 30-day cash low is critical. A zero low or bills above opening cash is caution. Otherwise healthy.",
		bills, status(low < 0, low == 0 || bills > f.opening), "Lowest projected cash over 30 days · CAD "+wireMoney(low)+".", "a CAD cash account and a recorded CAD bill", p.cash && hasCADBill(base.inputs))
	return result, nil
}

func hasCADBill(in forecastInputs) bool {
	return slices.ContainsFunc(in.plans.Obligations, func(o obligation) bool { return in.cashCurrency[o.AccountID] == "CAD" })
}

func linkPulse(items []indicator, findings []finding, steps []milestone) {
	for i, m := range items {
		rules := []string{"cash_shortfall"}
		kinds := []string{"shortfall", "opportunity"}
		switch m.ID {
		case "stability":
			rules = []string{"income_change", "missing_paycheque", "payroll_discrepancy"}
			kinds = []string{"paycheck"}
		case "spending":
			rules = []string{"unusual_spending", "duplicate_charge", "subscription_increase"}
			kinds = []string{"shortfall", "obligation"}
		case "debt":
			rules = nil
			kinds = []string{"debt"}
		case "savings":
			kinds = []string{"goal"}
		case "bills":
			rules = []string{"large_recurring", "cash_shortfall"}
			kinds = []string{"obligation"}
		}
		for _, alert := range findings {
			if alert.Status == "open" && slices.Contains(rules, alert.Rule) {
				items[i].Alert = alert.Title
				break
			}
		}
		for _, step := range steps {
			if slices.Contains(kinds, step.Kind) {
				items[i].MilestoneID = step.ID
				items[i].Recommendation = step.Title + " · " + step.Action
				break
			}
		}
	}
}
