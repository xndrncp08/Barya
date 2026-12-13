package main

import (
	"cmp"
	"context"
	"errors"
	"maps"
	"math"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

const forecastVersion = "cash-forecast-v1"

type forecastRequest struct {
	Currency       string `json:"currency"`
	AnchorDate     string `json:"anchorDate"`
	Days           int    `json:"days"`
	CompareVersion *int64 `json:"compareVersion,omitempty"`
}

type forecastEvent struct {
	Date        string    `json:"date"`
	Kind        string    `json:"kind"`
	Basis       string    `json:"basis"`
	Description string    `json:"description"`
	Amount      string    `json:"amount"`
	SourceID    string    `json:"sourceId"`
	Paycheck    *paycheck `json:"paycheck,omitempty"`
	key         string
	minor       int64
	recurring   bool
}

type forecastResult struct {
	WalletVersion      int64               `json:"walletVersion"`
	CalculationVersion string              `json:"calculationVersion"`
	Currency           string              `json:"currency"`
	AnchorDate         string              `json:"anchorDate"`
	OpeningBalance     string              `json:"openingBalance"`
	EndingBalance      string              `json:"endingBalance"`
	LowestBalance      string              `json:"lowestBalance"`
	FirstShortfall     string              `json:"firstShortfall,omitempty"`
	Points             []scenarioPoint     `json:"points"`
	Events             []forecastEvent     `json:"events"`
	Assumptions        []string            `json:"assumptions"`
	Comparison         *forecastComparison `json:"comparison,omitempty"`
	opening, ending    int64
}

type forecastComparison struct {
	FromVersion   int64           `json:"fromVersion"`
	EndingBalance string          `json:"endingBalance"`
	EndingChange  string          `json:"endingChange"`
	OpeningChange string          `json:"openingChange"`
	Changes       []forecastDelta `json:"changes"`
	Causes        []forecastCause `json:"causes"`
}

type forecastDelta struct {
	Date        string `json:"date"`
	Kind        string `json:"kind"`
	Description string `json:"description"`
	Before      string `json:"before"`
	After       string `json:"after"`
	Change      string `json:"change"`
}

type forecastCause struct {
	id        string
	submitted time.Time
	Version   int64  `json:"version"`
	Kind      string `json:"kind"`
	Summary   string `json:"summary"`
}

func (s server) forecast(w http.ResponseWriter, r *http.Request, identity user) {
	var input forecastRequest
	if !readJSON(w, r, &input, 4<<10) {
		return
	}
	anchor, err := civilDate(input.AnchorDate)
	switch {
	case !isCurrency(input.Currency):
		err = errors.New("choose a supported currency")
	case err != nil:
	case input.AnchorDate > latestCivilDate():
		err = errors.New("anchor the forecast on today or an earlier date")
	case input.Days < 7 || input.Days > 120:
		err = errors.New("use a horizon of 7 to 120 days")
	case input.CompareVersion != nil && (*input.CompareVersion < 0 || *input.CompareVersion > maxVersion):
		err = errors.New("compare against a valid wallet version")
	}
	if err == nil && anchor.Year() >= 9999 {
		err = errors.New("the forecast horizon must end on or before 9999-12-31")
	}
	if err != nil {
		writeProblem(w, http.StatusBadRequest, "invalid_request", err.Error())
		return
	}
	result, err := s.store.forecast(r.Context(), identity.ID, input)
	if errors.Is(err, errScenarioOverflow) {
		writeProblem(w, http.StatusUnprocessableEntity, "forecast_overflow", err.Error())
		return
	}
	if errors.Is(err, errCursorAhead) {
		writeProblem(w, http.StatusConflict, "cursor_ahead", "the comparison version is ahead of the server")
		return
	}
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func (s walletStore) forecast(ctx context.Context, userID string, input forecastRequest) (forecastResult, error) {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return forecastResult{}, err
	}
	defer tx.Rollback(ctx)
	version, err := readVersion(ctx, tx)
	if err != nil {
		return forecastResult{}, err
	}
	result, err := forecastAt(ctx, tx, userID, input, version)
	if err != nil {
		return forecastResult{}, err
	}
	if input.CompareVersion != nil {
		if *input.CompareVersion > version {
			return forecastResult{}, errCursorAhead
		}
		before, err := forecastAt(ctx, tx, userID, input, *input.CompareVersion)
		if err != nil {
			return forecastResult{}, err
		}
		causes, err := readCauses(ctx, tx, userID, *input.CompareVersion, version)
		if err != nil {
			return forecastResult{}, err
		}
		result.Comparison = compareForecasts(before, result, causes)
	}
	return result, tx.Commit(ctx)
}

// forecastInputs are the records a projection reads, as they existed at one wallet version.
type forecastInputs struct {
	opening      int64
	posted       []forecastEvent
	plans        plans
	cashCurrency map[string]string
	// recentOutflow is posted cash spending (expenses, net of reversals) in the 90 days through the
	// anchor; credit is the credit card balance at the anchor. Both serve runway and net worth.
	recentOutflow int64
	credit        int64
}

// forecastAt projects cash using only records that existed at the given wallet version.
func forecastAt(ctx context.Context, tx pgx.Tx, userID string, input forecastRequest, version int64) (forecastResult, error) {
	in, err := loadForecast(ctx, tx, userID, input, version)
	if err != nil {
		return forecastResult{}, err
	}
	return projectForecast(in, input, version, nil)
}

func openingCash(ctx context.Context, tx pgx.Tx, userID, currency, day string, version int64) (int64, error) {
	var opening string
	err := tx.QueryRow(ctx, `
		with cash as (
			select id from barya.accounts where user_id = $1 and currency = $2 and kind in ('cash', 'chequing', 'savings')
		)
		select coalesce(sum(
			case when j.debit_id in (select id from cash) then abs(j.amount_minor) else 0 end -
			case when j.credit_id in (select id from cash) then abs(j.amount_minor) else 0 end), 0)::text
		from barya.journal j join barya.mutations m using (user_id, id)
		where j.user_id = $1 and j.currency = $2 and m.version <= $4 and j.effective_on <= $3::text::date
	`, userID, currency, day, version).Scan(&opening)
	if err != nil {
		return 0, err
	}
	value, err := strconv.ParseInt(opening, 10, 64)
	if err != nil {
		return 0, errScenarioOverflow
	}
	return value, nil
}

func loadForecast(ctx context.Context, tx pgx.Tx, userID string, input forecastRequest, version int64) (forecastInputs, error) {
	anchor := civil(input.AnchorDate)
	end := anchor.AddDate(0, 0, input.Days)
	var in forecastInputs
	var err error
	in.opening, err = openingCash(ctx, tx, userID, input.Currency, input.AnchorDate, version)
	if err != nil {
		return forecastInputs{}, err
	}

	rows, err := tx.Query(ctx, `
		with cash as (
			select id from barya.accounts where user_id = $1 and currency = $2 and kind in ('cash', 'chequing', 'savings')
		), moves as (
			select j.id, j.description, j.effective_on,
				(case when j.debit_id in (select id from cash) then abs(j.amount_minor) else 0 end -
				 case when j.credit_id in (select id from cash) then abs(j.amount_minor) else 0 end) as delta
			from barya.journal j join barya.mutations m using (user_id, id)
			where j.user_id = $1 and j.currency = $2 and m.version <= $5
				and j.effective_on > $3::text::date and j.effective_on <= $4::text::date
		)
		select id::text, description, to_char(effective_on, 'YYYY-MM-DD'), delta from moves where delta <> 0
	`, userID, input.Currency, input.AnchorDate, end.Format(time.DateOnly), version)
	if err != nil {
		return forecastInputs{}, err
	}
	posted, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (forecastEvent, error) {
		var e forecastEvent
		err := row.Scan(&e.SourceID, &e.Description, &e.Date, &e.minor)
		e.Kind, e.Basis, e.key = "scheduled", "confirmed", "entry:"+e.SourceID
		return e, err
	})
	if err != nil {
		return forecastInputs{}, err
	}
	in.posted = posted
	if in.plans, err = readPlans(ctx, tx, userID, version); err != nil {
		return forecastInputs{}, err
	}
	err = tx.QueryRow(ctx, `
		with credit as (
			select id from barya.accounts where user_id = $1 and currency = $2 and kind = 'credit'
		), cash as (
			select id from barya.accounts where user_id = $1 and currency = $2 and kind in ('cash', 'chequing', 'savings')
		), posted as (
			select j.* from barya.journal j join barya.mutations m using (user_id, id)
			where j.user_id = $1 and j.currency = $2 and m.version <= $4 and j.effective_on <= $3::text::date
		)
		select
			coalesce((select sum(case when p.kind = 'expense' then p.amount_minor else -o.amount_minor end) from posted p
				left join posted o on o.id = p.reversal_of
				where p.effective_on > $3::text::date - 90 and p.display_account_id in (select id from cash)
					and (p.kind = 'expense' or (p.kind = 'reversal' and o.kind = 'expense'))), 0),
			coalesce((select sum(case when debit_id in (select id from credit) then abs(amount_minor) else 0 end -
				case when credit_id in (select id from credit) then abs(amount_minor) else 0 end) from posted), 0)`,
		userID, input.Currency, input.AnchorDate, version).Scan(&in.recentOutflow, &in.credit)
	if err != nil {
		return forecastInputs{}, err
	}
	in.cashCurrency = map[string]string{}
	rows, err = tx.Query(ctx, `select id::text, currency from barya.accounts where user_id = $1
		and kind in ('cash', 'chequing', 'savings')`, userID)
	if err != nil {
		return forecastInputs{}, err
	}
	var id, currency string
	if _, err := pgx.ForEachRow(rows, []any{&id, &currency}, func() error { in.cashCurrency[id] = currency; return nil }); err != nil {
		return forecastInputs{}, err
	}
	return in, nil
}

// projectForecast is the pure projection shared by the forecast, Multiverse and Decision Lab. Extra
// events are hypothetical and never come from the ledger.
func projectForecast(in forecastInputs, input forecastRequest, version int64, extra []forecastEvent) (forecastResult, error) {
	anchor := civil(input.AnchorDate)
	end := anchor.AddDate(0, 0, input.Days)
	current, cashCurrency := in.plans, in.cashCurrency
	result := forecastResult{
		WalletVersion: version, CalculationVersion: forecastVersion, Currency: input.Currency,
		AnchorDate: input.AnchorDate, Points: make([]scenarioPoint, 0, input.Days), Events: []forecastEvent{},
		Assumptions: []string{
			"Posted entries dated after the anchor are treated as confirmed.",
			"Paycheques are estimated with CRA T4127 option 1 from recorded shifts or salary, the employer terms entered in Work, and TD1 basic amounts unless other claim amounts were entered.",
			"Each employer withholds independently. Year-to-date CPP and EI start from the latest entered pay statement figures, then add estimated paycheques for the calendar year.",
			"Alberta general holiday pay is estimated only for employments marked eligible, using the normal work days entered. Tips, benefits and taxable allowances are not estimated, and bonuses use the CRA bonus method.",
			"Recurring obligations are user-entered plans and are included on each due date.",
		},
	}
	result.opening = in.opening
	result.Events = append(append(result.Events, in.posted...), extra...)
	rules := map[string]bool{}
	reconciled := map[string]bool{}
	for _, link := range current.Links {
		if link.Decision == "matched" {
			reconciled[link.EmploymentID+":"+link.PeriodEnd] = true
		}
	}
	for _, e := range current.Employments {
		if cashCurrency[e.AccountID] != input.Currency {
			continue
		}
		for _, check := range estimatePaychecks(e, current.Shifts, current.Earnings, current.Statements, end, anchor) {
			pay := civil(check.PayDate)
			// A reconciled paycheque is already in the ledger; counting it again would double the income.
			if !pay.After(anchor) || check.netMinor == 0 || reconciled[e.ID+":"+check.PeriodEnd] {
				continue
			}
			rules[check.Rules] = true
			check := check
			result.Events = append(result.Events, forecastEvent{
				Date: check.PayDate, Kind: "paycheck", Basis: "estimated", Description: e.Name + " paycheque",
				SourceID: e.ID, Paycheck: &check, key: "paycheck:" + e.ID + ":" + check.PeriodEnd, minor: check.netMinor,
			})
		}
	}
	for _, version := range slices.Sorted(maps.Keys(rules)) {
		for _, r := range albertaRules {
			if r.version == version {
				result.Assumptions = append(result.Assumptions, "Payroll rules "+r.version+": "+r.source+".")
			}
		}
		if strings.HasSuffix(version, "-projected") {
			result.Assumptions = append(result.Assumptions, "Pay dates after the latest published CRA edition use "+strings.TrimSuffix(version, "-projected")+" unchanged; CRA has not published rules for those years.")
		}
		if version == "unsupported" {
			result.Assumptions = append(result.Assumptions, "Some pay dates fall in a year without published rules, so no deductions were estimated for them.")
		}
	}
	for _, o := range current.Obligations {
		if cashCurrency[o.AccountID] != input.Currency {
			continue
		}
		amount, _ := moneyMinor(o.Amount)
		for _, due := range occurrences(o, anchor, end) {
			date := due.Format(time.DateOnly)
			result.Events = append(result.Events, forecastEvent{
				Date: date, Kind: "obligation", Basis: "planned", Description: o.Name, SourceID: o.ID,
				key: "obligation:" + o.ID + ":" + date, minor: -amount,
			})
		}
	}
	slices.SortStableFunc(result.Events, func(a, b forecastEvent) int {
		return cmp.Or(cmp.Compare(a.Date, b.Date), cmp.Compare(a.key, b.key))
	})

	changes := make([]int64, input.Days)
	for i := range result.Events {
		event := &result.Events[i]
		event.Amount = wireMoney(event.minor)
		day := dayCount(anchor, civil(event.Date)) - 1
		if (event.minor > 0 && changes[day] > math.MaxInt64/2) || (event.minor < 0 && changes[day] < math.MinInt64/2) {
			return forecastResult{}, errScenarioOverflow
		}
		changes[day] += event.minor
	}
	balance, lowest := result.opening, result.opening
	for day, change := range changes {
		if (change > 0 && balance > math.MaxInt64-change) || (change < 0 && balance < math.MinInt64-change) {
			return forecastResult{}, errScenarioOverflow
		}
		balance += change
		date := anchor.AddDate(0, 0, day+1).Format(time.DateOnly)
		lowest = min(lowest, balance)
		if balance < 0 && result.FirstShortfall == "" {
			result.FirstShortfall = date
		}
		result.Points = append(result.Points, scenarioPoint{Date: date, Balance: wireMoney(balance), Change: wireMoney(change), minor: balance})
	}
	result.ending = balance
	result.OpeningBalance, result.EndingBalance, result.LowestBalance = wireMoney(result.opening), wireMoney(balance), wireMoney(lowest)
	return result, nil
}

// occurrences lists due dates after the anchor through end. Monthly dates past a short month's end
// fall on its last day, then return to the original day.
func occurrences(o obligation, anchor, end time.Time) []time.Time {
	first := civil(o.FirstDue)
	last := end
	if o.EndsOn != "" && civil(o.EndsOn).Before(last) {
		last = civil(o.EndsOn)
	}
	due := func(k int) time.Time {
		switch o.Cadence {
		case "monthly":
			month := time.Date(first.Year(), first.Month()+time.Month(k), 1, 0, 0, 0, 0, time.UTC)
			return month.AddDate(0, 0, min(first.Day(), month.AddDate(0, 1, -1).Day())-1)
		case "biweekly":
			return first.AddDate(0, 0, 14*k)
		default:
			return first.AddDate(0, 0, 7*k)
		}
	}
	k := 0
	if anchor.After(first) {
		k = max(0, dayCount(first, anchor)/31-1) // skip whole periods already behind the anchor
		if o.Cadence != "monthly" {
			k = dayCount(first, anchor) / map[string]int{"weekly": 7, "biweekly": 14}[o.Cadence]
		}
	}
	var result []time.Time
	for ; !due(k).After(last); k++ {
		if due(k).After(anchor) {
			result = append(result, due(k))
		}
	}
	return result
}

func compareForecasts(before, after forecastResult, causes []forecastCause) *forecastComparison {
	amounts := map[string][2]int64{}
	described := map[string]forecastEvent{}
	for _, e := range before.Events {
		a := amounts[e.key]
		a[0] += e.minor
		amounts[e.key] = a
		described[e.key] = e
	}
	for _, e := range after.Events {
		a := amounts[e.key]
		a[1] += e.minor
		amounts[e.key] = a
		described[e.key] = e
	}
	result := &forecastComparison{
		FromVersion: before.WalletVersion, EndingBalance: wireMoney(before.ending),
		EndingChange: wireMoney(after.ending - before.ending), OpeningChange: wireMoney(after.opening - before.opening),
		Changes: []forecastDelta{}, Causes: causes,
	}
	for key, a := range amounts {
		if a[0] == a[1] {
			continue
		}
		e := described[key]
		result.Changes = append(result.Changes, forecastDelta{Date: e.Date, Kind: e.Kind, Description: e.Description,
			Before: wireMoney(a[0]), After: wireMoney(a[1]), Change: wireMoney(a[1] - a[0])})
	}
	slices.SortFunc(result.Changes, func(a, b forecastDelta) int {
		return cmp.Or(cmp.Compare(a.Date, b.Date), cmp.Compare(a.Description, b.Description))
	})
	return result
}

func readCauses(ctx context.Context, tx pgx.Tx, userID string, from, to int64) ([]forecastCause, error) {
	rows, err := tx.Query(ctx, `
		select m.version, m.kind, m.id::text, m.submitted_at, coalesce(
			(select j.description from barya.journal j where j.user_id = m.user_id and j.id = m.id),
			(select a.name from barya.accounts a where a.user_id = m.user_id and a.id = m.id),
			(select e.name from barya.employments e where e.user_id = m.user_id
				and m.version in (e.valid_from, e.valid_to) order by e.valid_from desc limit 1),
			(select 'Shift on ' || to_char(min(s.work_date), 'YYYY-MM-DD') || case when count(distinct s.id) > 1
				then ' and ' || (count(distinct s.id) - 1) || ' more' else '' end
				from barya.shifts s where s.user_id = m.user_id and m.version in (s.valid_from, s.valid_to)),
			(select o.name from barya.obligations o where o.user_id = m.user_id
				and m.version in (o.valid_from, o.valid_to) order by o.valid_from desc limit 1),
			(select case l.decision when 'matched' then 'Paycheque for period ending ' else 'Rejected match for period ending ' end
				|| to_char(l.period_end, 'YYYY-MM-DD') from barya.paycheque_links l
				where l.user_id = m.user_id and m.version in (l.valid_from, l.valid_to) order by l.valid_from desc limit 1),
			(select 'Pay statement for ' || to_char(p.pay_date, 'YYYY-MM-DD') from barya.pay_statements p
				where p.user_id = m.user_id and m.version in (p.valid_from, p.valid_to) order by p.valid_from desc limit 1),
			(select 'Savings goal ' || (g.definition ->> 'name') from barya.savings_goals g
				where g.user_id = m.user_id and m.version in (g.valid_from, g.valid_to) order by g.valid_from desc limit 1),
			(select 'Scenario ' || (c.definition ->> 'name') from barya.scenarios c
				where c.user_id = m.user_id and m.version in (c.valid_from, c.valid_to) order by c.valid_from desc limit 1),
			(select initcap(x.kind) || ' on ' || to_char(x.pay_date, 'YYYY-MM-DD') from barya.earnings x
				where x.user_id = m.user_id and m.version in (x.valid_from, x.valid_to) order by x.valid_from desc limit 1),
			'')
		from barya.mutations m where m.user_id = $1 and m.version > $2 and m.version <= $3
		order by m.version desc limit 50
	`, userID, from, to)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (forecastCause, error) {
		var c forecastCause
		err := row.Scan(&c.Version, &c.Kind, &c.id, &c.submitted, &c.Summary)
		return c, err
	})
}
