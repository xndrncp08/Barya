package main

import (
	"cmp"
	"errors"
	"fmt"
	"math/big"
	"slices"
	"strings"
	"time"
)

const multiverseVersion = "multiverse-v1"

// scenarioChange is one hypothetical difference from the recorded plan. Scenarios never write to the
// ledger; promotion turns changes into ordinary planned records only after the user confirms.
type scenarioChange struct {
	Kind         string      `json:"kind"`
	Description  string      `json:"description,omitempty"`
	Date         string      `json:"date,omitempty"`
	Until        string      `json:"until,omitempty"`
	Amount       string      `json:"amount,omitempty"`
	Direction    string      `json:"direction,omitempty"`
	Cadence      string      `json:"cadence,omitempty"`
	EmploymentID string      `json:"employmentId,omitempty"`
	ObligationID string      `json:"obligationId,omitempty"`
	Employment   *employment `json:"employment,omitempty"`
	Replaces     string      `json:"replaces,omitempty"`
	Weekdays     []int       `json:"weekdays,omitempty"`
	Start        string      `json:"start,omitempty"`
	End          string      `json:"end,omitempty"`
	BreakMinutes int         `json:"breakMinutes,omitempty"`
	Shifts       []shift     `json:"shifts,omitempty"`
	DownPayment  string      `json:"downPayment,omitempty"`
	AnnualRate   string      `json:"annualRate,omitempty"`
	TermMonths   int         `json:"termMonths,omitempty"`
}

var changeKinds = map[string]string{
	"purchase": "a one-time purchase", "income": "a one-time deposit", "recurring": "a recurring expense or income",
	"job": "a new job", "end_job": "an end to a job", "raise": "a pay rate change", "extra_shifts": "extra shifts",
	"fewer_shifts": "fewer shifts", "weekly_shifts": "a weekly shift pattern", "loan": "a financed purchase",
	"bill_change": "a change to a bill",
}

func positiveAmount(value string) (int64, error) {
	amount, ok := amountWithin(value, 1, 99_999_999_999_99)
	if !ok {
		return 0, errors.New("enter a positive amount with up to two decimal places")
	}
	return amount, nil
}

func (c *scenarioChange) validate() error {
	c.Description = strings.TrimSpace(c.Description)
	if changeKinds[c.Kind] == "" {
		return errors.New("choose a supported scenario change")
	}
	if c.Description != "" && !safeLabel(c.Description, 80) {
		return errors.New("keep change descriptions under 80 characters")
	}
	for _, date := range []string{c.Date, c.Until} {
		if _, err := civilDate(date); date != "" && err != nil {
			return err
		}
	}
	needsDate := c.Kind != "extra_shifts" && c.Kind != "job"
	if needsDate && c.Date == "" {
		return fmt.Errorf("enter a date for %s", changeKinds[c.Kind])
	}
	if c.Until != "" && c.Until < c.Date {
		return errors.New("a change must end after it starts")
	}
	switch c.Kind {
	case "purchase", "income":
		_, err := positiveAmount(c.Amount)
		return err
	case "recurring":
		if _, err := positiveAmount(c.Amount); err != nil {
			return err
		}
		if (c.Direction != "expense" && c.Direction != "income") || (c.Cadence != "weekly" && c.Cadence != "biweekly" && c.Cadence != "monthly") {
			return errors.New("choose expense or income and a weekly, biweekly or monthly schedule")
		}
	case "job":
		if c.Employment == nil {
			return errors.New("describe the job")
		}
		if c.Date != "" {
			c.Employment.StartDate = c.Date
		}
		return c.Employment.validate()
	case "end_job", "raise", "extra_shifts", "fewer_shifts", "weekly_shifts":
		c.EmploymentID = strings.ToLower(c.EmploymentID)
		if !uuidPattern.MatchString(c.EmploymentID) {
			return errors.New("choose the employment this change affects")
		}
		switch c.Kind {
		case "raise":
			_, err := positiveAmount(c.Amount)
			return err
		case "extra_shifts":
			if len(c.Shifts) < 1 || len(c.Shifts) > 100 {
				return errors.New("add between 1 and 100 shifts")
			}
			for i := range c.Shifts {
				c.Shifts[i].EmploymentID, c.Shifts[i].Source = c.EmploymentID, "manual"
				if c.Shifts[i].ID == "" {
					c.Shifts[i].ID = fmt.Sprintf("00000000-0000-4000-8000-%012d", i)
				}
				if err := c.Shifts[i].validate(); err != nil {
					return err
				}
			}
		case "fewer_shifts", "weekly_shifts":
			if len(c.Weekdays) < 1 || len(c.Weekdays) > 7 {
				return errors.New("choose the weekdays affected")
			}
			for _, d := range c.Weekdays {
				if d < 0 || d > 6 {
					return errors.New("weekdays run from 0 (Sunday) to 6")
				}
			}
			if c.Kind == "weekly_shifts" && (!clockPattern.MatchString(c.Start) || !clockPattern.MatchString(c.End) || c.Start == c.End ||
				c.BreakMinutes < 0 || c.BreakMinutes > 720) {
				return errors.New("enter the shift's start, end and unpaid break")
			}
		}
	case "loan":
		price, err := positiveAmount(c.Amount)
		if err != nil {
			return err
		}
		down, ok := amountWithin(cmp.Or(c.DownPayment, "0"), 0, price-1)
		rate, okRate := amountWithin(cmp.Or(c.AnnualRate, "0"), 0, 6000)
		if !ok || !okRate || c.TermMonths < 1 || c.TermMonths > 120 {
			return errors.New("enter a down payment below the price, an annual rate up to 60% and a term of 1 to 120 months")
		}
		c.DownPayment, c.AnnualRate = wireMoney(down), wireMoney(rate)
	case "bill_change":
		c.ObligationID = strings.ToLower(c.ObligationID)
		if !uuidPattern.MatchString(c.ObligationID) {
			return errors.New("choose the bill to change")
		}
		if c.Amount != "" {
			if _, err := positiveAmount(c.Amount); err != nil {
				return err
			}
		}
	}
	return nil
}

// loanPayments amortizes principal monthly at annualRate percent with a payment rounded half up to
// cents; the final payment settles the remaining balance exactly.
func loanPayments(principal int64, annualRate string, months int) []int64 {
	monthly := new(big.Rat).Quo(rat(annualRate), big.NewRat(1200, 1))
	payment := big.NewRat(principal, 100*int64(months))
	if monthly.Sign() > 0 {
		growth := big.NewRat(1, 1)
		for range months {
			growth = mul(growth, new(big.Rat).Add(big.NewRat(1, 1), monthly))
		}
		// M = P r (1+r)^n / ((1+r)^n − 1)
		payment = mul(cents(principal), monthly, growth, new(big.Rat).Inv(sub(growth, big.NewRat(1, 1))))
	}
	fixed := roundCents(payment)
	balance := principal
	result := make([]int64, 0, months)
	for i := range months {
		interest := roundCents(mul(cents(balance), monthly))
		pay := fixed
		if i == months-1 || pay > balance+interest {
			pay = balance + interest
		}
		balance -= pay - interest
		result = append(result, pay)
	}
	return result
}

// overlay applies scenario changes to a copy of the loaded inputs. It returns hypothetical cash events
// and the outstanding scenario debt by date for net worth.
func overlay(base forecastInputs, changes []scenarioChange, currency string, anchor, end time.Time) (forecastInputs, []forecastEvent, map[string]int64, error) {
	in := base
	in.plans.Employments = slices.Clone(base.plans.Employments)
	in.plans.Shifts = slices.Clone(base.plans.Shifts)
	in.plans.Obligations = slices.Clone(base.plans.Obligations)
	var events []forecastEvent
	debt := map[string]int64{}
	event := func(date string, amount int64, description, key string, recurring bool) {
		d := civil(date)
		if d.After(anchor) && !d.After(end) {
			events = append(events, forecastEvent{Date: date, Kind: "hypothetical", Basis: "hypothetical", Description: description,
				SourceID: "00000000-0000-4000-8000-000000000000", key: key, minor: amount, recurring: recurring})
		}
	}
	find := func(id string) int {
		return slices.IndexFunc(in.plans.Employments, func(e employment) bool { return e.ID == id })
	}
	for i, c := range changes {
		key := fmt.Sprintf("change:%d", i)
		label := cmp.Or(c.Description, changeKinds[c.Kind])
		switch c.Kind {
		case "purchase":
			event(c.Date, -must(moneyMinor(c.Amount)), label, key, false)
		case "income":
			event(c.Date, must(moneyMinor(c.Amount)), label, key, false)
		case "recurring":
			sign := int64(-1)
			if c.Direction == "income" {
				sign = 1
			}
			o := obligation{Cadence: c.Cadence, FirstDue: c.Date, EndsOn: c.Until}
			for _, due := range occurrences(o, anchor, end) {
				event(due.Format(time.DateOnly), sign*must(moneyMinor(c.Amount)), label, key+":"+due.Format(time.DateOnly), true)
			}
		case "job":
			job := *c.Employment
			if base.cashCurrency[job.AccountID] == "" {
				return in, nil, nil, planError("choose a cash, chequing or savings account for the job's pay")
			}
			if replaced := find(c.Replaces); replaced >= 0 {
				in.plans.Employments[replaced].EndDate = civil(cmp.Or(job.StartDate, anchor.Format(time.DateOnly))).AddDate(0, 0, -1).Format(time.DateOnly)
			}
			in.plans.Employments = append(in.plans.Employments, job)
		case "end_job", "raise", "fewer_shifts", "weekly_shifts", "extra_shifts":
			at := find(c.EmploymentID)
			if at < 0 {
				return in, nil, nil, planError("a scenario change refers to an employment that is not in this plan")
			}
			switch c.Kind {
			case "end_job":
				in.plans.Employments[at].EndDate = civil(c.Date).AddDate(0, 0, -1).Format(time.DateOnly)
			case "raise":
				e := &in.plans.Employments[at]
				e.Rates = append(slices.Clone(e.Rates), rateChange{From: c.Date, Amount: c.Amount})
				slices.SortStableFunc(e.Rates, func(a, b rateChange) int { return strings.Compare(a.From, b.From) })
			case "extra_shifts":
				for j, s := range c.Shifts {
					s.ID = fmt.Sprintf("%s-%d", key, j)
					in.plans.Shifts = append(in.plans.Shifts, s)
				}
			default:
				days := map[time.Weekday]bool{}
				for _, d := range c.Weekdays {
					days[time.Weekday(d)] = true
				}
				last := end
				if c.Until != "" && civil(c.Until).Before(last) {
					last = civil(c.Until)
				}
				if c.Kind == "fewer_shifts" {
					in.plans.Shifts = slices.DeleteFunc(in.plans.Shifts, func(s shift) bool {
						d := civil(s.Date)
						return s.EmploymentID == c.EmploymentID && days[d.Weekday()] && !d.Before(civil(c.Date)) && !d.After(last)
					})
					continue
				}
				// Shifts before the anchor year only matter for year-to-date amounts, so the pattern starts no
				// earlier than five weeks before January 1 of the anchor year.
				first := civil(c.Date)
				if floor := time.Date(anchor.Year(), 1, 1, 0, 0, 0, 0, time.UTC).AddDate(0, 0, -35); first.Before(floor) {
					first = floor
				}
				for d := first; !d.After(last); d = d.AddDate(0, 0, 1) {
					if days[d.Weekday()] {
						in.plans.Shifts = append(in.plans.Shifts, shift{ID: key + d.Format(time.DateOnly), EmploymentID: c.EmploymentID,
							Date: d.Format(time.DateOnly), Start: c.Start, End: c.End, BreakMinutes: c.BreakMinutes, Source: "manual"})
					}
				}
			}
		case "loan":
			price, down := must(moneyMinor(c.Amount)), must(moneyMinor(c.DownPayment))
			event(c.Date, -down, label+" (down payment)", key+":down", false)
			balance := price - down
			monthly := new(big.Rat).Quo(rat(c.AnnualRate), big.NewRat(1200, 1))
			debt[c.Date] += balance
			for m, pay := range loanPayments(balance, c.AnnualRate, c.TermMonths) {
				// Monthly payments keep the purchase day, falling on the last day of shorter months.
				start := civil(c.Date)
				month := time.Date(start.Year(), start.Month()+time.Month(m+1), 1, 0, 0, 0, 0, time.UTC)
				due := month.AddDate(0, 0, min(start.Day(), month.AddDate(0, 1, -1).Day())-1).Format(time.DateOnly)
				interest := roundCents(mul(cents(balance), monthly))
				balance -= pay - interest
				event(due, -pay, label+" payment", fmt.Sprintf("%s:%d", key, m), true)
				debt[due] -= pay - interest
			}
		case "bill_change":
			at := slices.IndexFunc(in.plans.Obligations, func(o obligation) bool { return o.ID == c.ObligationID })
			if at < 0 {
				return in, nil, nil, planError("a scenario change refers to a bill that is not in this plan")
			}
			original := in.plans.Obligations[at]
			in.plans.Obligations[at].EndsOn = civil(c.Date).AddDate(0, 0, -1).Format(time.DateOnly)
			if c.Amount != "" {
				changed := original
				changed.ID, changed.Amount, changed.FirstDue = key, c.Amount, c.Date
				for _, due := range occurrences(original, civil(c.Date).AddDate(0, 0, -1), civil(c.Date).AddDate(1, 0, 0)) {
					changed.FirstDue = due.Format(time.DateOnly) // keep the bill's own schedule
					break
				}
				in.plans.Obligations = append(in.plans.Obligations, changed)
			}
		}
	}
	return in, events, debt, nil
}

// branchMetrics summarize one projected branch. Runway is how many days the ending cash would cover,
// with no income, the greater of the recent 90-day posted spending rate and planned bills, plus the
// branch's hypothetical recurring costs and loan payments.
type branchMetrics struct {
	EndingBalance  string `json:"endingBalance"`
	LowestBalance  string `json:"lowestBalance"`
	FirstShortfall string `json:"firstShortfall,omitempty"`
	ShortfallDays  int    `json:"shortfallDays"`
	RunwayDays     int    `json:"runwayDays"`
	DailyOutflow   string `json:"dailyOutflow"`
	Debt           string `json:"debt"`
	NetWorth       string `json:"netWorth"`
	Income         string `json:"income"`
	Outflow        string `json:"outflow"`
}

func summarize(in forecastInputs, result forecastResult, debt map[string]int64) branchMetrics {
	m := branchMetrics{EndingBalance: result.EndingBalance, LowestBalance: result.LowestBalance, FirstShortfall: result.FirstShortfall}
	var income, outflow, planned, hypothetical int64
	for _, p := range result.Points {
		if strings.HasPrefix(p.Balance, "-") {
			m.ShortfallDays++
		}
	}
	for _, e := range result.Events {
		if e.minor > 0 {
			income += e.minor
		} else {
			outflow -= e.minor
			switch {
			case e.recurring:
				hypothetical -= e.minor
			case e.Kind == "obligation":
				planned -= e.minor
			}
		}
	}
	var owed int64
	for date, change := range debt {
		if date <= result.Points[len(result.Points)-1].Date {
			owed += change
		}
	}
	days := int64(len(result.Points))
	// Posted spending already includes bills the user paid, so planned bills count only beyond it;
	// hypothetical commitments are new and always add.
	daily := max(in.recentOutflow/90, planned/days) + hypothetical/days
	if daily > 0 && result.ending > 0 {
		m.RunwayDays = int(result.ending / daily)
	}
	m.DailyOutflow, m.Debt = wireMoney(daily), wireMoney(owed)
	m.NetWorth = wireMoney(result.ending + in.credit - owed)
	m.Income, m.Outflow = wireMoney(income), wireMoney(outflow)
	return m
}
