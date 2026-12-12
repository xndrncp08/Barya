package main

import (
	"cmp"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/jackc/pgx/v5"
	"golang.org/x/text/unicode/norm"
)

const (
	sentinelVersion    = "sentinel-v2"
	maxFindingsPerRule = 20
	maxCachedUsers     = 10_000
)

type findingRecord struct {
	Kind        string `json:"kind"`
	ID          string `json:"id,omitempty"`
	Date        string `json:"date,omitempty"`
	Description string `json:"description"`
	Amount      string `json:"amount,omitempty"`
}

type findingAction struct {
	Kind  string `json:"kind"`
	Label string `json:"label"`
}

// finding is one explained observation. Wording stays factual: a possible duplicate is never called
// fraud, and a projection is never called certain.
type finding struct {
	Fingerprint string          `json:"fingerprint"`
	Rule        string          `json:"rule"`
	Severity    string          `json:"severity"`
	Title       string          `json:"title"`
	Why         string          `json:"why"`
	Impact      string          `json:"impact,omitempty"`
	Confidence  string          `json:"confidence"`
	Limitations string          `json:"limitations"`
	Records     []findingRecord `json:"records"`
	Actions     []findingAction `json:"actions"`
	Status      string          `json:"status"`
	SnoozedTill string          `json:"snoozedUntil,omitempty"`
}

// alertState is the user's decision about a finding; preferences tune which rules run.
type alertState struct {
	ID          string `json:"id"`
	Fingerprint string `json:"fingerprint"`
	Status      string `json:"status"`
	Until       string `json:"until,omitempty"`
}

type sentinelPreferences struct {
	Disabled   []string `json:"disabled"`
	LowBalance string   `json:"lowBalance,omitempty"`
}

// fingerprintID makes the state record for a fingerprint deterministic, so two devices dismissing the
// same finding converge on one record.
func fingerprintID(fingerprint string) string {
	sum := sha256.Sum256([]byte("barya alert state\n" + fingerprint))
	h := hex.EncodeToString(sum[:16])
	return h[:8] + "-" + h[8:12] + "-5" + h[13:16] + "-8" + h[17:20] + "-" + h[20:32]
}

func (a *alertState) validate() error {
	a.Fingerprint = strings.TrimSpace(a.Fingerprint)
	if !safeLabel(a.Fingerprint, 200) || (a.Status != "open" && a.Status != "dismissed" && a.Status != "snoozed" && a.Status != "resolved") {
		return fmt.Errorf("choose open, dismissed, snoozed or resolved for a finding")
	}
	if a.Status == "snoozed" {
		if _, err := civilDate(a.Until); err != nil {
			return fmt.Errorf("choose the date the finding returns")
		}
	} else {
		a.Until = ""
	}
	a.ID = fingerprintID(a.Fingerprint)
	return nil
}

func (p *sentinelPreferences) validate() error {
	if p.Disabled == nil {
		p.Disabled = []string{}
	}
	for _, rule := range p.Disabled {
		if sentinelRules[rule].run == nil {
			return fmt.Errorf("unknown Sentinel rule %q", rule)
		}
	}
	slices.Sort(p.Disabled)
	p.Disabled = slices.Compact(p.Disabled)
	if p.LowBalance != "" {
		amount, ok := amountWithin(p.LowBalance, 0, 100_000_000_00)
		if !ok {
			return fmt.Errorf("the low balance threshold must be zero or positive")
		}
		p.LowBalance = wireMoney(amount)
	}
	return nil
}

// sentinelInput is everything the rules read, loaded once per evaluation.
type sentinelInput struct {
	anchor   time.Time
	version  int64
	entries  []entry
	accounts map[string]account
	plans    plans
	forecast forecastResult
	weekAgo  *forecastResult
	review   reviewResult
	prefs    sentinelPreferences
}

type sentinelRule struct {
	// dependsOn lists the mutation kinds that can change this rule's result.
	dependsOn []string
	run       func(sentinelInput) []finding
}

var (
	ledgerKinds   = []string{"account", "expense", "income", "transfer", "reverse"}
	planKinds     = []string{"employment", "shift", "obligation", "earning", "reconciliation", "statement", "retire"}
	sentinelRules = map[string]sentinelRule{
		"missing_paycheque":     {append(slices.Clone(planKinds), "income", "reverse"), missingPaycheques},
		"payroll_discrepancy":   {append(slices.Clone(planKinds), "income", "reverse"), payrollDiscrepancies},
		"cash_shortfall":        {append(append(slices.Clone(ledgerKinds), planKinds...), "preferences"), cashShortfalls},
		"duplicate_charge":      {ledgerKinds, duplicateCharges},
		"subscription_increase": {ledgerKinds, subscriptionIncreases},
		"large_recurring":       {append(slices.Clone(ledgerKinds), planKinds...), largeRecurring},
		"unusual_spending":      {ledgerKinds, unusualSpending},
		"income_change":         {append(slices.Clone(ledgerKinds), planKinds...), incomeChanges},
	}
)

func money2(minor int64) string { return wireMoney(minor) }

func missingPaycheques(in sentinelInput) []finding {
	var result []finding
	for _, p := range in.review.Paycheques {
		if p.Status != "missing" {
			continue
		}
		result = append(result, finding{
			Fingerprint: "missing_paycheque:" + p.EmploymentID + ":" + p.PeriodEnd, Rule: "missing_paycheque", Severity: "critical",
			Title:  fmt.Sprintf("No deposit found for the %s paycheque due %s", p.Employer, p.PayDate),
			Why:    "Your forecast no longer counts this pay, and later bills may rely on it.",
			Impact: "-" + p.ExpectedNet, Confidence: "likely",
			Limitations: "Barya looked for income within five days of the pay date. A deposit in another account, a different amount, or a delayed import would not be found.",
			Records:     []findingRecord{{Kind: "paycheque", ID: p.EmploymentID, Date: p.PayDate, Description: "Estimated net pay", Amount: p.ExpectedNet}},
			Actions:     []findingAction{{"review_paycheques", "Find the deposit"}, {"import_statement", "Import the pay statement"}, {"dismiss", "It was not paid"}},
		})
	}
	return result
}

func payrollDiscrepancies(in sentinelInput) []finding {
	var result []finding
	for _, p := range in.review.Paycheques {
		if p.Link != nil {
			difference, expected := must(moneyMinor(p.Link.Difference)), must(moneyMinor(p.ExpectedNet))
			if abs64(difference) > max(500, expected/50) {
				result = append(result, finding{
					Fingerprint: "payroll_discrepancy:deposit:" + p.Link.ID, Rule: "payroll_discrepancy", Severity: "warning",
					Title:  fmt.Sprintf("%s deposited %s %s than estimated", p.Employer, wireMoney(abs64(difference)), map[bool]string{true: "more", false: "less"}[difference > 0]),
					Why:    "A difference can mean missing hours, a rate change, or deductions Barya does not know about.",
					Impact: p.Link.Difference, Confidence: "certain",
					Limitations: "Estimates use the terms entered in Work. Unentered deductions, benefits or TD1 claims explain many differences.",
					Records: []findingRecord{{Kind: "paycheque", ID: p.EmploymentID, Date: p.PayDate, Description: "Estimated net pay", Amount: p.ExpectedNet},
						{Kind: "deposit", ID: p.Link.EntryIDs[0], Date: p.PayDate, Description: "Deposited", Amount: p.Link.Actual}},
					Actions: []findingAction{{"import_statement", "Compare with the pay statement"}, {"edit_employment", "Review employment terms"}, {"resolve", "Mark as explained"}},
				})
			}
		}
		if p.Statement != nil {
			for _, line := range p.Statement.Lines {
				if !line.Flagged {
					continue
				}
				result = append(result, finding{
					Fingerprint: "payroll_discrepancy:statement:" + p.Statement.StatementID + ":" + line.Name, Rule: "payroll_discrepancy", Severity: "warning",
					Title:  fmt.Sprintf("%s on the %s statement differs from the estimate", line.Name, p.PayDate),
					Why:    "The statement is authoritative. A persistent difference means the estimate is missing an employment term.",
					Impact: wireMoney(must(moneyMinor(line.Statement)) - must(moneyMinor(line.Expected))), Confidence: "certain",
					Limitations: "The comparison uses the figures you confirmed when importing the statement.",
					Records:     []findingRecord{{Kind: "statement", ID: p.Statement.StatementID, Date: p.PayDate, Description: line.Name + " on statement", Amount: line.Statement}, {Kind: "paycheque", Date: p.PayDate, Description: line.Name + " estimated", Amount: line.Expected}},
					Actions:     []findingAction{{"edit_employment", "Review employment terms"}, {"resolve", "Mark as explained"}},
				})
			}
		}
	}
	return result
}

func cashShortfalls(in sentinelInput) []finding {
	f := in.forecast
	threshold := int64(0)
	if in.prefs.LowBalance != "" {
		threshold = must(moneyMinor(in.prefs.LowBalance))
	}
	lowest := must(moneyMinor(f.LowestBalance))
	if lowest >= threshold {
		return nil
	}
	date := f.FirstShortfall
	if date == "" && f.opening < threshold {
		date = f.AnchorDate
	}
	for _, p := range f.Points {
		if date == "" && must(moneyMinor(p.Balance)) < threshold {
			date = p.Date
		}
	}
	records := []findingRecord{}
	for _, e := range f.Events {
		if e.Date <= date && e.minor < 0 {
			records = append(records, findingRecord{Kind: e.Kind, ID: e.SourceID, Date: e.Date, Description: e.Description, Amount: e.Amount})
		}
	}
	slices.SortStableFunc(records, func(a, b findingRecord) int { return strings.Compare(a.Amount, b.Amount) })
	title := fmt.Sprintf("Cash is projected to fall below zero on %s", date)
	severity := "critical"
	if lowest >= 0 {
		title, severity = fmt.Sprintf("Cash is projected to fall below %s on %s", wireMoney(threshold), date), "warning"
	}
	return []finding{{
		// The month, not the day, identifies the episode, so a shifted date does not reopen a dismissed finding.
		Fingerprint: "cash_shortfall:" + f.Currency + ":" + wireMoney(threshold) + ":" + date[:7], Rule: "cash_shortfall", Severity: severity, Title: title,
		Why:    fmt.Sprintf("The lowest projected balance in the next %d days is %s.", len(f.Points), f.LowestBalance),
		Impact: f.LowestBalance, Confidence: "likely",
		Limitations: "Projections combine posted entries, estimated pay and planned bills; unplanned spending or changed shifts will move the date.",
		Records:     records[:min(len(records), 6)],
		Actions:     []findingAction{{"open_forecast", "See what leads there"}, {"decision", "Try a change in Decision Lab"}, {"snooze", "Remind me in a week"}},
	}}
}

var merchantNoise = regexp.MustCompile(`[^a-z]+`)

// merchant folds case, accents and punctuation so "Corner Café" and "CORNER CAFE #12" group together.
func merchant(description string) string {
	var folded strings.Builder
	for _, r := range norm.NFD.String(strings.ToLower(description)) {
		if !unicode.Is(unicode.Mn, r) {
			folded.WriteRune(r)
		}
	}
	return strings.TrimSpace(merchantNoise.ReplaceAllString(folded.String(), " "))
}

func liveExpenses(in sentinelInput) []entry {
	reversed := map[string]bool{}
	for _, e := range in.entries {
		if e.ReversalOf != "" {
			reversed[e.ReversalOf] = true
		}
	}
	var result []entry
	for _, e := range in.entries {
		if e.Kind == "expense" && e.Currency == "CAD" && !reversed[e.ID] && e.Date <= in.anchor.Format(time.DateOnly) {
			result = append(result, e)
		}
	}
	slices.SortStableFunc(result, func(a, b entry) int { return strings.Compare(a.Date, b.Date) })
	return result
}

// duplicateCharges groups identical charges (same account, amount and merchant) posted within three
// days of each other in the last 45 days. Each group is one finding, however many charges it holds.
func duplicateCharges(in sentinelInput) []finding {
	recent := in.anchor.AddDate(0, 0, -45).Format(time.DateOnly)
	var expenses []entry
	for _, e := range liveExpenses(in) {
		if e.Date >= recent {
			expenses = append(expenses, e)
		}
	}
	var result []finding
	grouped := map[string]bool{}
	for i, a := range expenses {
		if grouped[a.ID] {
			continue
		}
		group := []entry{a}
		for _, b := range expenses[i+1:] {
			if dayCount(civil(group[len(group)-1].Date), civil(b.Date)) > 3 {
				break
			}
			if b.AccountID == a.AccountID && b.Amount == a.Amount && merchant(b.Description) == merchant(a.Description) {
				group = append(group, b)
				grouped[b.ID] = true
			}
		}
		if len(group) < 2 {
			continue
		}
		records := make([]findingRecord, 0, min(len(group), 6))
		for _, e := range group[:min(len(group), 6)] {
			records = append(records, findingRecord{Kind: "entry", ID: e.ID, Date: e.Date, Description: e.Description, Amount: e.Amount})
		}
		extra := must(moneyMinor(a.Amount)) * int64(len(group)-1)
		result = append(result, finding{
			Fingerprint: "duplicate_charge:" + a.ID + ":" + group[len(group)-1].ID, Rule: "duplicate_charge", Severity: "warning",
			Title:  fmt.Sprintf("Possible duplicate: %d %s charges of %s", len(group), a.Description, a.Amount),
			Why:    "Identical charges from the same merchant within a few days are sometimes billed more than once in error.",
			Impact: "-" + wireMoney(extra), Confidence: "possible",
			Limitations: "Repeat purchases are common. Check the statement before contacting the merchant; this is not an indication of fraud.",
			Records:     records,
			Actions:     []findingAction{{"review_entry", "Review the charges"}, {"dismiss", "These are correct"}},
		})
	}
	return result
}

type merchantSeries struct {
	name    string
	charges []entry
}

func recurringMerchants(in sentinelInput) []merchantSeries {
	groups := map[string][]entry{}
	for _, e := range liveExpenses(in) {
		groups[merchant(e.Description)] = append(groups[merchant(e.Description)], e)
	}
	var result []merchantSeries
	for name, charges := range groups {
		if len(charges) < 3 || name == "" {
			continue
		}
		monthly := true
		for i := 1; i < len(charges); i++ {
			gap := dayCount(civil(charges[i-1].Date), civil(charges[i].Date))
			monthly = monthly && gap >= 25 && gap <= 35
		}
		if monthly {
			result = append(result, merchantSeries{name, charges})
		}
	}
	slices.SortFunc(result, func(a, b merchantSeries) int { return strings.Compare(a.name, b.name) })
	return result
}

func subscriptionIncreases(in sentinelInput) []finding {
	var result []finding
	for _, series := range recurringMerchants(in) {
		last, previous := series.charges[len(series.charges)-1], series.charges[len(series.charges)-2]
		now, before := must(moneyMinor(last.Amount)), must(moneyMinor(previous.Amount))
		if now-before < 50 || (now-before)*100 < before*2 {
			continue
		}
		result = append(result, finding{
			Fingerprint: "subscription_increase:" + series.name + ":" + last.Amount, Rule: "subscription_increase", Severity: "info",
			Title:  fmt.Sprintf("%s rose from %s to %s", last.Description, previous.Amount, last.Amount),
			Why:    fmt.Sprintf("At the new price this costs %s more a year.", wireMoney((now-before)*12)),
			Impact: "-" + wireMoney((now-before)*12), Confidence: "likely",
			Limitations: fmt.Sprintf("Based on %d monthly charges with the same description. A one-off charge at a new price would look the same.", len(series.charges)),
			Records:     []findingRecord{{Kind: "entry", ID: previous.ID, Date: previous.Date, Description: previous.Description, Amount: previous.Amount}, {Kind: "entry", ID: last.ID, Date: last.Date, Description: last.Description, Amount: last.Amount}},
			Actions:     []findingAction{{"decision", "See the effect of cancelling"}, {"dismiss", "Expected"}},
		})
	}
	return result
}

func averageMonthlyNet(in sentinelInput) int64 {
	var net int64
	for _, e := range in.forecast.Events {
		if e.Kind == "paycheck" {
			net += e.minor
		}
	}
	days := int64(max(1, len(in.forecast.Points)))
	return net * 30 / days
}

func largeRecurring(in sentinelInput) []finding {
	income := averageMonthlyNet(in)
	if income <= 0 {
		return nil
	}
	var result []finding
	for _, o := range in.plans.Obligations {
		if in.accounts[o.AccountID].Currency != "CAD" {
			continue
		}
		monthly := must(moneyMinor(o.Amount))
		switch o.Cadence {
		case "weekly":
			monthly = monthly * 52 / 12
		case "biweekly":
			monthly = monthly * 26 / 12
		}
		if monthly*100 < income*30 {
			continue
		}
		result = append(result, finding{
			Fingerprint: "large_recurring:" + o.ID + ":" + o.Amount, Rule: "large_recurring", Severity: "info",
			Title:  fmt.Sprintf("%s takes %d%% of your estimated monthly pay", o.Name, monthly*100/income),
			Why:    "Large fixed costs leave less room when hours or prices change.",
			Impact: "-" + wireMoney(monthly), Confidence: "likely",
			Limitations: "Monthly pay is estimated from the forecast's paycheques; months with fewer shifts make this share larger.",
			Records:     []findingRecord{{Kind: "obligation", ID: o.ID, Date: o.FirstDue, Description: o.Name, Amount: o.Amount}},
			Actions:     []findingAction{{"decision", "Explore a change"}, {"dismiss", "Understood"}},
		})
	}
	return result
}

func unusualSpending(in sentinelInput) []finding {
	expenses := liveExpenses(in)
	cut := in.anchor.AddDate(0, 0, -30).Format(time.DateOnly)
	start := in.anchor.AddDate(0, 0, -120).Format(time.DateOnly)
	var recent, earlier int64
	var amounts []int64
	var largest entry
	for _, e := range expenses {
		amount := must(moneyMinor(e.Amount))
		switch {
		case e.Date > cut:
			recent += amount
			if largest.ID == "" || amount > must(moneyMinor(largest.Amount)) {
				largest = e
			}
		case e.Date > start:
			earlier += amount
			amounts = append(amounts, amount)
		}
	}
	var result []finding
	typical := earlier / 3
	if len(amounts) >= 10 && recent*2 > typical*3 && recent-typical >= 10000 {
		result = append(result, finding{
			Fingerprint: "unusual_spending:month:" + in.anchor.Format("2006-01"), Rule: "unusual_spending", Severity: "info",
			Title:  fmt.Sprintf("Spending in the last 30 days is %s, above your usual %s", wireMoney(recent), wireMoney(typical)),
			Why:    "Higher spending lowers the cash your forecast expects to have later.",
			Impact: "-" + wireMoney(recent-typical), Confidence: "likely",
			Limitations: "Compared with the average of the 90 days before. Annual bills and one-off purchases make months uneven.",
			Records:     []findingRecord{{Kind: "entry", ID: largest.ID, Date: largest.Date, Description: "Largest recent: " + largest.Description, Amount: largest.Amount}},
			Actions:     []findingAction{{"review_entry", "Review recent spending"}, {"dismiss", "Expected"}},
		})
	}
	if len(amounts) >= 10 && largest.ID != "" {
		slices.Sort(amounts)
		median := amounts[len(amounts)/2]
		if amount := must(moneyMinor(largest.Amount)); amount >= 20000 && amount > median*3 {
			result = append(result, finding{
				Fingerprint: "unusual_spending:entry:" + largest.ID, Rule: "unusual_spending", Severity: "info",
				Title:      fmt.Sprintf("%s for %s is larger than your usual purchases", largest.Description, largest.Amount),
				Why:        fmt.Sprintf("Your typical purchase over the prior 90 days was %s.", wireMoney(median)),
				Confidence: "certain", Limitations: "Large purchases are often planned; this is shown so you can confirm it was intended.",
				Records: []findingRecord{{Kind: "entry", ID: largest.ID, Date: largest.Date, Description: largest.Description, Amount: largest.Amount}},
				Actions: []findingAction{{"review_entry", "Open the entry"}, {"dismiss", "Intended"}},
			})
		}
	}
	return result
}

func incomeChanges(in sentinelInput) []finding {
	if in.weekAgo == nil {
		return nil
	}
	comparison := compareForecasts(*in.weekAgo, in.forecast, nil)
	var result []finding
	for _, change := range comparison.Changes {
		delta := must(moneyMinor(change.Change))
		if change.Kind != "paycheck" || abs64(delta) < 2500 {
			continue
		}
		result = append(result, finding{
			Fingerprint: "income_change:" + change.Description + ":" + change.Date + ":" + change.After, Rule: "income_change", Severity: "info",
			Title:  fmt.Sprintf("Your %s on %s changed by %s this week", change.Description, change.Date, change.Change),
			Why:    "Expected income moves your forecast and what you can spend before payday.",
			Impact: change.Change, Confidence: "likely",
			Limitations: "Comparison with the plan as recorded seven days ago. Estimates follow your shifts and employment terms.",
			Records:     []findingRecord{{Kind: "paycheck", Date: change.Date, Description: "Before", Amount: change.Before}, {Kind: "paycheck", Date: change.Date, Description: "Now", Amount: change.After}},
			Actions:     []findingAction{{"open_forecast", "See what changed"}, {"dismiss", "Understood"}},
		})
	}
	return result
}

// sentinelCache keeps each user's last rule results so a new revision only reruns rules whose inputs changed.
type sentinelCache struct {
	mu      sync.Mutex
	entries map[string]cachedRun
	runs    int // rule executions, for tests
}

type cachedRun struct {
	version int64
	anchor  string
	results map[string][]finding
}

var sentinelResults = &sentinelCache{entries: map[string]cachedRun{}}

func (s walletStore) sentinel(ctx context.Context, userID, anchorDate string) ([]finding, int64, error) {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return nil, 0, err
	}
	defer tx.Rollback(ctx)
	version, err := readVersion(ctx, tx)
	if err != nil {
		return nil, 0, err
	}
	sentinelResults.mu.Lock()
	previous, cached := sentinelResults.entries[userID]
	sentinelResults.mu.Unlock()
	changed := map[string]bool{}
	if cached && previous.anchor == anchorDate && previous.version <= version {
		rows, err := tx.Query(ctx, `select distinct kind from barya.mutations where user_id = $1 and version > $2 and version <= $3`,
			userID, previous.version, version)
		if err != nil {
			return nil, 0, err
		}
		kinds, err := pgx.CollectRows(rows, pgx.RowTo[string])
		if err != nil {
			return nil, 0, err
		}
		for _, k := range kinds {
			changed[k] = true
		}
	} else {
		cached = false
	}

	in := sentinelInput{anchor: civil(anchorDate), version: version, accounts: map[string]account{}}
	snapshot, err := readWallet(ctx, tx, userID)
	if err != nil {
		return nil, 0, err
	}
	in.entries, in.plans = snapshot.Entries, snapshot.Plans
	for _, a := range snapshot.Accounts {
		in.accounts[a.ID] = a
	}
	var states []alertState
	if err := readSettings(ctx, tx, userID, version, &states, &in.prefs); err != nil {
		return nil, 0, err
	}
	request := forecastRequest{Currency: "CAD", AnchorDate: anchorDate, Days: 60}
	if in.forecast, err = forecastAt(ctx, tx, userID, request, version); err != nil {
		return nil, 0, err
	}
	var weekAgo int64
	if err := tx.QueryRow(ctx, `select coalesce(max(version), 0) from barya.mutations where user_id = $1
		and submitted_at < $2::text::date - 6`, userID, anchorDate).Scan(&weekAgo); err != nil {
		return nil, 0, err
	}
	if weekAgo > 0 && weekAgo < version {
		earlier, err := forecastAt(ctx, tx, userID, request, weekAgo)
		if err != nil {
			return nil, 0, err
		}
		in.weekAgo = &earlier
	}
	review, err := s.reviewWithin(ctx, tx, userID, anchorDate, version)
	if err != nil {
		return nil, 0, err
	}
	in.review = review

	results := map[string][]finding{}
	names := slices.Sorted(func(yield func(string) bool) {
		for name := range sentinelRules {
			if !yield(name) {
				return
			}
		}
	})
	runs := 0
	for _, name := range names {
		rule := sentinelRules[name]
		stale := !cached || slices.ContainsFunc(rule.dependsOn, func(kind string) bool { return changed[kind] })
		if !stale {
			results[name] = previous.results[name]
			continue
		}
		runs++
		found := rule.run(in)
		results[name] = found[:min(len(found), maxFindingsPerRule)]
	}
	sentinelResults.mu.Lock()
	if len(sentinelResults.entries) >= maxCachedUsers {
		// The cache is an optimisation; dropping it only means the next evaluation runs every rule.
		clear(sentinelResults.entries)
	}
	sentinelResults.entries[userID] = cachedRun{version: version, anchor: anchorDate, results: results}
	sentinelResults.runs += runs
	sentinelResults.mu.Unlock()

	decided := map[string]alertState{}
	for _, state := range states {
		decided[state.Fingerprint] = state
	}
	var findings []finding
	for _, name := range names {
		if slices.Contains(in.prefs.Disabled, name) {
			continue
		}
		for _, f := range results[name] {
			f.Status = "open"
			if state, ok := decided[f.Fingerprint]; ok && state.Status != "open" {
				f.Status = state.Status
				if state.Status == "snoozed" {
					f.SnoozedTill = state.Until
					if state.Until <= anchorDate {
						f.Status = "open"
					}
				}
			}
			findings = append(findings, f)
		}
	}
	severity := map[string]int{"critical": 0, "warning": 1, "info": 2}
	slices.SortStableFunc(findings, func(a, b finding) int {
		return cmp.Or(cmp.Compare(severity[a.Severity], severity[b.Severity]), strings.Compare(a.Fingerprint, b.Fingerprint))
	})
	return findings, version, tx.Commit(ctx)
}
