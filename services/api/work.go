package main

import (
	"cmp"
	"errors"
	"math/big"
	"regexp"
	"slices"
	"strings"
	"time"
)

var (
	clockPattern   = regexp.MustCompile(`^([01][0-9]|2[0-3]):[0-5][0-9]$`)
	frequencyDays  = map[string]int{"weekly": 7, "biweekly": 14}
	periodsPerYear = map[string]int64{"weekly": 52, "biweekly": 26, "semimonthly": 24, "monthly": 12}
)

type rateChange struct {
	From   string `json:"from"`
	Amount string `json:"amount"`
}

type vacationTerms struct {
	Treatment string `json:"treatment"`
	Percent   string `json:"percent"`
}

type holidayTerms struct {
	Eligible   bool  `json:"eligible"`
	NormalDays []int `json:"normalDays"`
}

type payDeduction struct {
	Name   string `json:"name"`
	Kind   string `json:"kind"`
	Amount string `json:"amount"`
	Timing string `json:"timing"`
}

type ytdSnapshot struct {
	AsOf        string `json:"asOf"`
	Pensionable string `json:"pensionable"`
	CPP         string `json:"cpp"`
	CPP2        string `json:"cpp2"`
	EI          string `json:"ei"`
}

// employment terms are what the employer and the employee's TD1 forms establish. Nothing here is
// inferred: absent terms mean the default stated in the contract and in each paycheque's assumptions.
type employment struct {
	ID                 string         `json:"id"`
	Name               string         `json:"name"`
	AccountID          string         `json:"accountId"`
	PayType            string         `json:"payType"`
	Rates              []rateChange   `json:"rates"`
	HourlyRate         string         `json:"hourlyRate,omitempty"`
	WeeklyHours        string         `json:"weeklyHours,omitempty"`
	Frequency          string         `json:"frequency"`
	PeriodEnd          string         `json:"periodEnd"`
	PayDelayDays       int            `json:"payDelayDays"`
	PayDateRule        string         `json:"payDateRule"`
	Vacation           vacationTerms  `json:"vacation"`
	VacationPayPercent string         `json:"vacationPayPercent,omitempty"`
	Holiday            holidayTerms   `json:"holiday"`
	FederalClaim       string         `json:"federalClaim,omitempty"`
	ProvincialClaim    string         `json:"provincialClaim,omitempty"`
	Deductions         []payDeduction `json:"deductions"`
	YTD                *ytdSnapshot   `json:"ytd,omitempty"`
	StartDate          string         `json:"startDate,omitempty"`
	EndDate            string         `json:"endDate,omitempty"`
	Province           string         `json:"province"`
	Timezone           string         `json:"timezone"`
}

// earning is irregular pay such as a bonus, paid with the cheque on its pay date.
type earning struct {
	ID           string `json:"id"`
	EmploymentID string `json:"employmentId"`
	PayDate      string `json:"payDate"`
	Kind         string `json:"kind"`
	Amount       string `json:"amount"`
	Description  string `json:"description"`
}

type shift struct {
	ID           string `json:"id"`
	EmploymentID string `json:"employmentId"`
	Date         string `json:"date"`
	Start        string `json:"start"`
	End          string `json:"end"`
	BreakMinutes int    `json:"breakMinutes"`
	Source       string `json:"source"`
	SourceUID    string `json:"sourceUid,omitempty"`
}

type obligation struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	AccountID string `json:"accountId"`
	Amount    string `json:"amount"`
	Cadence   string `json:"cadence"`
	FirstDue  string `json:"firstDue"`
	EndsOn    string `json:"endsOn,omitempty"`
}

type retirement struct {
	Kind string `json:"kind"`
	ID   string `json:"id"`
}

type plans struct {
	Goals       []savingsGoal   `json:"goals"`
	Employments []employment    `json:"employments"`
	Shifts      []shift         `json:"shifts"`
	Obligations []obligation    `json:"obligations"`
	Earnings    []earning       `json:"earnings"`
	Links       []paychequeLink `json:"links"`
	Statements  []payStatement  `json:"statements"`
	Scenarios   []savedScenario `json:"scenarios"`
}

func amountWithin(value string, low, high int64) (int64, bool) {
	minor, err := moneyMinor(value)
	return minor, err == nil && minor >= low && minor <= high
}

func (e *employment) validate() error {
	e.ID, e.AccountID = strings.ToLower(e.ID), strings.ToLower(e.AccountID)
	e.Name = strings.TrimSpace(e.Name)
	e.Province = cmp.Or(e.Province, "AB")
	e.Timezone = cmp.Or(e.Timezone, "America/Edmonton")
	e.PayType = cmp.Or(e.PayType, "hourly")
	e.PayDateRule = cmp.Or(e.PayDateRule, "exact")
	// Earlier clients send a single hourly rate and a per-cheque vacation percentage.
	if len(e.Rates) == 0 && e.HourlyRate != "" {
		e.Rates = []rateChange{{From: "2000-01-01", Amount: e.HourlyRate}}
	}
	if e.Vacation.Treatment == "" {
		e.Vacation = vacationTerms{Treatment: "none", Percent: "0"}
		if e.VacationPayPercent != "" && e.VacationPayPercent != "0" {
			e.Vacation = vacationTerms{Treatment: "per_cheque", Percent: e.VacationPayPercent}
		}
	}
	e.HourlyRate, e.VacationPayPercent = "", ""
	if e.Deductions == nil {
		e.Deductions = []payDeduction{}
	}
	if e.Holiday.NormalDays == nil {
		e.Holiday.NormalDays = []int{}
	}
	switch {
	case !uuidPattern.MatchString(e.ID) || !uuidPattern.MatchString(e.AccountID) || !safeLabel(e.Name, 80):
		return errors.New("enter an employer name and choose a deposit account")
	case e.PayType != "hourly" && e.PayType != "salary":
		return errors.New("choose hourly or salaried pay")
	case len(e.Rates) < 1 || len(e.Rates) > 50:
		return errors.New("enter between one and fifty pay rates")
	case periodsPerYear[e.Frequency] == 0:
		return errors.New("choose a weekly, biweekly, semimonthly or monthly pay frequency")
	case e.PayDelayDays < 0 || e.PayDelayDays > 31:
		return errors.New("the pay date must fall within 31 days of the period end")
	case e.PayDateRule != "exact" && e.PayDateRule != "previous_business_day" && e.PayDateRule != "next_business_day":
		return errors.New("choose how the employer moves pay dates that fall on weekends or holidays")
	case e.Province != "AB":
		return errors.New("payroll estimates currently support Alberta only")
	case len(e.Deductions) > 10 || len(e.Holiday.NormalDays) > 7:
		return errors.New("use up to ten deductions and seven normal work days")
	}
	limit := int64(1_000_000) // $10,000.00 per hour
	if e.PayType == "salary" {
		limit = 10_000_000_000 // $100,000,000.00 per year
	}
	for i := range e.Rates {
		from, err := civilDate(e.Rates[i].From)
		amount, ok := amountWithin(e.Rates[i].Amount, 1, limit)
		if err != nil || !ok || from.Year() < 2000 || (i > 0 && e.Rates[i].From <= e.Rates[i-1].From) {
			return errors.New("enter positive pay rates with increasing effective dates")
		}
		e.Rates[i].Amount = wireMoney(amount)
	}
	if e.WeeklyHours != "" || e.PayType == "salary" {
		hours, ok := amountWithin(e.WeeklyHours, 1, 16800)
		if !ok {
			return errors.New("enter standard weekly hours between 0.01 and 168")
		}
		e.WeeklyHours = wireMoney(hours)
	}
	switch e.Vacation.Treatment {
	case "none":
		e.Vacation.Percent = "0.00"
	case "per_cheque", "accrued":
		percent, ok := amountWithin(e.Vacation.Percent, 1, 2000)
		if !ok {
			return errors.New("vacation pay must be between 0.01 and 20 percent")
		}
		e.Vacation.Percent = wireMoney(percent)
	default:
		return errors.New("choose no vacation pay, paid on each cheque, or accrued")
	}
	seen := map[int]bool{}
	for _, day := range e.Holiday.NormalDays {
		if day < 0 || day > 6 || seen[day] {
			return errors.New("normal work days are distinct weekdays from 0 (Sunday) to 6")
		}
		seen[day] = true
	}
	slices.Sort(e.Holiday.NormalDays)
	for _, claim := range []*string{&e.FederalClaim, &e.ProvincialClaim} {
		if *claim != "" {
			amount, ok := amountWithin(*claim, 0, 10_000_000)
			if !ok {
				return errors.New("TD1 claim amounts must be between 0 and 100000.00")
			}
			*claim = wireMoney(amount)
		}
	}
	for i := range e.Deductions {
		d := &e.Deductions[i]
		d.Name = strings.TrimSpace(d.Name)
		high := int64(10_000_000)
		if d.Kind == "percent" {
			high = 10000
		}
		amount, ok := amountWithin(d.Amount, 1, high)
		if !safeLabel(d.Name, 60) || (d.Kind != "fixed" && d.Kind != "percent") || (d.Timing != "pretax" && d.Timing != "posttax") || !ok {
			return errors.New("each deduction needs a name, a fixed amount or percentage, and pre-tax or after-tax timing")
		}
		d.Amount = wireMoney(amount)
	}
	if e.YTD != nil {
		if _, err := civilDate(e.YTD.AsOf); err != nil {
			return errors.New("enter the date of the year-to-date figures")
		}
		for _, field := range []*string{&e.YTD.Pensionable, &e.YTD.CPP, &e.YTD.CPP2, &e.YTD.EI} {
			amount, ok := amountWithin(*field, 0, 100_000_000_000)
			if !ok {
				return errors.New("year-to-date amounts must be zero or positive")
			}
			*field = wireMoney(amount)
		}
	}
	if anchor, err := civilDate(e.PeriodEnd); err != nil || anchor.Year() < 2000 || anchor.Year() > 2100 {
		return errors.New("enter the end date of a recent pay period")
	}
	for _, date := range []string{e.StartDate, e.EndDate} {
		if _, err := civilDate(date); date != "" && err != nil {
			return errors.New("use valid start and end dates")
		}
	}
	if e.StartDate != "" && e.EndDate != "" && e.EndDate < e.StartDate {
		return errors.New("the employment must end after it starts")
	}
	if _, err := time.LoadLocation(e.Timezone); err != nil || !strings.Contains(e.Timezone, "/") {
		return errors.New("choose a valid IANA time zone")
	}
	return nil
}

func (x *earning) validate() error {
	x.ID, x.EmploymentID = strings.ToLower(x.ID), strings.ToLower(x.EmploymentID)
	x.Description = strings.TrimSpace(x.Description)
	amount, ok := amountWithin(x.Amount, 1, 100_000_000_000)
	switch {
	case !uuidPattern.MatchString(x.ID) || !uuidPattern.MatchString(x.EmploymentID):
		return errors.New("an earning needs an ID and an employment")
	case x.Kind != "bonus" && x.Kind != "commission" && x.Kind != "retroactive" && x.Kind != "other":
		return errors.New("choose bonus, commission, retroactive pay or other")
	case !ok || (x.Description != "" && !safeLabel(x.Description, 80)):
		return errors.New("enter a positive amount and a short description")
	}
	if _, err := civilDate(x.PayDate); err != nil {
		return err
	}
	x.Amount = wireMoney(amount)
	return nil
}

func (s *shift) validate() error {
	s.ID, s.EmploymentID = strings.ToLower(s.ID), strings.ToLower(s.EmploymentID)
	if s.Source == "" {
		s.Source = "manual"
	}
	if !uuidPattern.MatchString(s.ID) || !uuidPattern.MatchString(s.EmploymentID) {
		return errors.New("a shift needs an ID and an employment")
	}
	if _, err := civilDate(s.Date); err != nil {
		return err
	}
	if !clockPattern.MatchString(s.Start) || !clockPattern.MatchString(s.End) || s.Start == s.End {
		return errors.New("enter distinct start and end times as HH:MM")
	}
	if s.BreakMinutes < 0 || s.BreakMinutes > 720 {
		return errors.New("unpaid breaks must be between 0 and 720 minutes")
	}
	switch s.Source {
	case "manual":
		if s.SourceUID != "" {
			return errors.New("manual shifts do not carry a calendar identifier")
		}
	case "calendar", "ics":
		if !safeLabel(s.SourceUID, 255) {
			return errors.New("imported shifts need their calendar identifier")
		}
	default:
		return errors.New("shift source must be manual, calendar or ics")
	}
	return nil
}

func (o *obligation) validate() error {
	o.ID, o.AccountID = strings.ToLower(o.ID), strings.ToLower(o.AccountID)
	o.Name = strings.TrimSpace(o.Name)
	amount, err := moneyMinor(o.Amount)
	switch {
	case !uuidPattern.MatchString(o.ID) || !uuidPattern.MatchString(o.AccountID) || !safeLabel(o.Name, 80):
		return errors.New("enter a name and choose the paying account")
	case err != nil || amount <= 0:
		return errors.New("enter a positive amount with up to two decimal places")
	case o.Cadence != "weekly" && o.Cadence != "biweekly" && o.Cadence != "monthly":
		return errors.New("choose a weekly, biweekly or monthly schedule")
	}
	first, err := civilDate(o.FirstDue)
	if err != nil {
		return err
	}
	if o.EndsOn != "" {
		end, err := civilDate(o.EndsOn)
		if err != nil || end.Before(first) {
			return errors.New("the end date must follow the first due date")
		}
	}
	o.Amount = wireMoney(amount)
	return nil
}

func (r *retirement) validate() error {
	r.ID = strings.ToLower(r.ID)
	if !uuidPattern.MatchString(r.ID) || planTables[r.Kind] == "" || r.Kind == "settings" {
		return errors.New("choose an employment, shift, obligation or earning to remove")
	}
	return nil
}

func civil(value string) time.Time {
	date, _ := time.Parse(time.DateOnly, value)
	return date
}

// dayCount works on civil dates; Unix seconds avoid time.Duration's ±292-year range.
func dayCount(from, to time.Time) int {
	return int(floorDiv64(to.Unix()-from.Unix()+43200, 86400))
}

func floorDiv64(a, b int64) int64 {
	q := a / b
	if a%b != 0 && (a < 0) != (b < 0) {
		q--
	}
	return q
}

func floorDiv(a, b int) int {
	q := a / b
	if a%b != 0 && (a < 0) != (b < 0) {
		q--
	}
	return q
}

// paidMinutes measures elapsed wall time in the employment's zone, so DST changes are paid as worked.
// An end at or before the start crosses midnight; the whole shift belongs to its start date.
func (s shift) paidMinutes(location *time.Location) int {
	date := civil(s.Date)
	clock := func(value string, day time.Time) time.Time {
		parsed, _ := time.Parse("15:04", value)
		return time.Date(day.Year(), day.Month(), day.Day(), parsed.Hour(), parsed.Minute(), 0, 0, location)
	}
	start := clock(s.Start, date)
	endDay := date
	if s.End <= s.Start {
		endDay = date.AddDate(0, 0, 1)
	}
	minutes := int(clock(s.End, endDay).Sub(start)/time.Minute) - s.BreakMinutes
	return max(0, minutes)
}

type payPeriod struct {
	start, end, payDate time.Time
}

func (e employment) periodContaining(date time.Time) payPeriod {
	var start, end time.Time
	if length, ok := frequencyDays[e.Frequency]; ok {
		anchor := civil(e.PeriodEnd)
		k := floorDiv(dayCount(anchor, date)+length-1, length)
		end = anchor.AddDate(0, 0, k*length)
		start = end.AddDate(0, 0, 1-length)
	} else {
		start = time.Date(date.Year(), date.Month(), 1, 0, 0, 0, 0, time.UTC)
		end = start.AddDate(0, 1, -1)
		if e.Frequency == "semimonthly" {
			if date.Day() <= 15 {
				end = start.AddDate(0, 0, 14)
			} else {
				start = start.AddDate(0, 0, 15)
			}
		}
	}
	return payPeriod{start: start, end: end, payDate: end.AddDate(0, 0, e.PayDelayDays)}
}

type workedDay struct {
	regular, overtime int
}

// allocateOvertime applies Alberta's rule: overtime is the greater of daily hours over 8 and weekly
// hours over 44. Weekly excess beyond the daily total is taken from the latest days of the week.
func allocateOvertime(minutes map[time.Time]int, weekAnchor time.Time) map[time.Time]workedDay {
	weeks := map[int][]time.Time{}
	for day := range minutes {
		week := floorDiv(dayCount(weekAnchor, day), 7)
		weeks[week] = append(weeks[week], day)
	}
	result := make(map[time.Time]workedDay, len(minutes))
	for _, days := range weeks {
		slices.SortFunc(days, func(a, b time.Time) int { return a.Compare(b) })
		total, daily := 0, 0
		for _, day := range days {
			over := max(0, minutes[day]-8*60)
			result[day] = workedDay{regular: minutes[day] - over, overtime: over}
			total += minutes[day]
			daily += over
		}
		extra := max(0, total-44*60) - daily
		for i := len(days) - 1; i >= 0 && extra > 0; i-- {
			worked := result[days[i]]
			moved := min(extra, worked.regular)
			worked.regular -= moved
			worked.overtime += moved
			result[days[i]] = worked
			extra -= moved
		}
	}
	return result
}

type paycheckLine struct {
	Name   string `json:"name"`
	Amount string `json:"amount"`
	Timing string `json:"timing"`
}

type paycheck struct {
	EmploymentID     string         `json:"employmentId"`
	PeriodStart      string         `json:"periodStart"`
	PeriodEnd        string         `json:"periodEnd"`
	ScheduledPayDate string         `json:"scheduledPayDate"`
	PayDate          string         `json:"payDate"`
	RegularMinutes   int            `json:"regularMinutes"`
	OvertimeMin      int            `json:"overtimeMinutes"`
	HolidayMinutes   int            `json:"holidayMinutes"`
	ShiftCount       int            `json:"shiftCount"`
	Wages            string         `json:"wages"`
	HolidayPay       string         `json:"holidayPay"`
	VacationPay      string         `json:"vacationPay"`
	VacationAccrued  string         `json:"vacationAccrued"`
	Bonus            string         `json:"bonus"`
	Gross            string         `json:"gross"`
	CPP              string         `json:"cpp"`
	CPP2             string         `json:"cpp2"`
	EI               string         `json:"ei"`
	FederalTax       string         `json:"federalTax"`
	ProvincialTax    string         `json:"provincialTax"`
	Deductions       []paycheckLine `json:"deductions"`
	Net              string         `json:"net"`
	Rules            string         `json:"rules"`
	Holidays         []string       `json:"holidays"`
	netMinor         int64
	workedMinor      int64
}

// rateOn returns the rate in effect on a date; rates are sorted by effective date.
func (e employment) rateOn(date time.Time) *big.Rat {
	rate := e.Rates[0].Amount
	for _, change := range e.Rates {
		if !civil(change.From).After(date) {
			rate = change.Amount
		}
	}
	return cents(must(moneyMinor(rate)))
}

func claimOf(value string) *big.Rat {
	if value == "" {
		return nil
	}
	return cents(must(moneyMinor(value)))
}

// estimatePaychecks returns estimated paycheques with pay dates from the start of yearOf's year through
// to. Earlier periods in a calendar year accumulate CPP and EI year-to-date amounts unless a year-to-date
// snapshot from a pay statement supersedes them.
func estimatePaychecks(e employment, shifts []shift, earnings []earning, statements []payStatement, through time.Time, yearOf time.Time) []paycheck {
	location, err := time.LoadLocation(e.Timezone)
	if err != nil || len(e.Rates) == 0 {
		return nil
	}
	minutes := map[time.Time]int{}
	counts := map[time.Time]int{}
	for _, item := range shifts {
		if item.EmploymentID == e.ID {
			day := civil(item.Date)
			minutes[day] += item.paidMinutes(location)
			counts[day]++
		}
	}
	hourly := e.PayType == "hourly"
	worked := allocateOvertime(minutes, civil(e.PeriodEnd).AddDate(0, 0, 1))
	// Wages earned per day, at the rate in effect that day, before holiday premiums.
	wages := map[time.Time]*big.Rat{}
	for day, w := range worked {
		weighted := new(big.Rat).Add(big.NewRat(int64(w.regular), 60), big.NewRat(int64(w.overtime)*3, 120))
		wages[day] = mul(e.rateOn(day), weighted)
	}
	vacationRate := new(big.Rat).Quo(rat(e.Vacation.Percent), big.NewRat(100, 1))
	periods := periodsPerYear[e.Frequency]
	normal := map[time.Weekday]bool{}
	for _, d := range e.Holiday.NormalDays {
		normal[time.Weekday(d)] = true
	}

	holidayPaid := map[time.Time]*big.Rat{}
	jan1 := time.Date(yearOf.Year(), 1, 1, 0, 0, 0, 0, time.UTC)
	period := e.periodContaining(jan1.AddDate(0, 0, -e.PayDelayDays-7))
	for adjustPayDate(period.payDate, e.PayDateRule).Before(jan1) {
		period = e.periodContaining(period.end.AddDate(0, 0, 1))
	}
	// Year-to-date snapshots: the employment's entered figures and every reviewed statement that has them.
	var snapshots []ytdSnapshot
	if e.YTD != nil {
		snapshots = append(snapshots, *e.YTD)
	}
	for _, p := range statements {
		if p.EmploymentID == e.ID && p.YTD != nil {
			snapshots = append(snapshots, *p.YTD)
		}
	}
	slices.SortStableFunc(snapshots, func(a, b ytdSnapshot) int { return strings.Compare(a.AsOf, b.AsOf) })
	var result []paycheck
	ytd := payrollYTD{}
	year, applied := jan1.Year(), ""
	for {
		payDate := adjustPayDate(period.payDate, e.PayDateRule)
		if payDate.After(through) {
			return result
		}
		if payDate.Year() != year {
			year, ytd = payDate.Year(), payrollYTD{}
		}
		// The latest snapshot dated before this pay date in the same year replaces running estimates.
		for _, snap := range snapshots {
			if snap.AsOf > applied && civil(snap.AsOf).Year() == year && payDate.After(civil(snap.AsOf)) {
				ytd = payrollYTD{pensionable: must(moneyMinor(snap.Pensionable)), cpp: must(moneyMinor(snap.CPP)),
					cpp2: must(moneyMinor(snap.CPP2)), ei: must(moneyMinor(snap.EI))}
				applied = snap.AsOf
			}
		}
		// Periods entirely outside the employment's dates pay nothing; salary is prorated by calendar day.
		active := int64(0)
		for day := period.start; !day.After(period.end); day = day.AddDate(0, 0, 1) {
			if (e.StartDate == "" || !day.Before(civil(e.StartDate))) && (e.EndDate == "" || !day.After(civil(e.EndDate))) {
				active++
			}
		}
		if active == 0 {
			period = e.periodContaining(period.end.AddDate(0, 0, 1))
			continue
		}
		check := paycheck{EmploymentID: e.ID, PeriodStart: period.start.Format(time.DateOnly), PeriodEnd: period.end.Format(time.DateOnly),
			ScheduledPayDate: period.payDate.Format(time.DateOnly), PayDate: payDate.Format(time.DateOnly),
			Deductions: []paycheckLine{}, Holidays: []string{}}
		earned, holidayPay := new(big.Rat), new(big.Rat)
		for day := period.start; !day.After(period.end); day = day.AddDate(0, 0, 1) {
			check.RegularMinutes += worked[day].regular
			check.OvertimeMin += worked[day].overtime
			check.ShiftCount += counts[day]
			if hourly && wages[day] != nil {
				earned.Add(earned, wages[day])
			}
			name, holiday := albertaGeneralHolidays(day.Year())[day]
			if !holiday || !e.Holiday.Eligible || !hourly {
				continue
			}
			// Alberta: hours worked on a general holiday earn 1.5× the wage rate; an average daily wage
			// (5% of wages, holiday pay and vacation pay in the four preceding weeks) is added when the
			// holiday falls on a normal work day.
			workedThere := worked[day].regular
			paid := new(big.Rat)
			if workedThere > 0 {
				paid.Add(paid, mul(e.rateOn(day), big.NewRat(int64(workedThere), 120)))
				check.HolidayMinutes += workedThere
			}
			if normal[day.Weekday()] {
				// Wages, general holiday pay and vacation pay (paid or accrued) earned in the four weeks before.
				prior := new(big.Rat)
				for back := day.AddDate(0, 0, -28); back.Before(day); back = back.AddDate(0, 0, 1) {
					if wages[back] != nil {
						prior.Add(prior, wages[back])
					}
					if holidayPaid[back] != nil {
						prior.Add(prior, holidayPaid[back])
					}
				}
				if e.Vacation.Treatment != "none" {
					prior = mul(prior, new(big.Rat).Add(big.NewRat(1, 1), vacationRate))
				}
				paid.Add(paid, mul(prior, big.NewRat(5, 100)))
			}
			holidayPaid[day] = paid
			holidayPay.Add(holidayPay, paid)
			if workedThere > 0 || normal[day.Weekday()] {
				check.Holidays = append(check.Holidays, name)
			}
		}
		if !hourly {
			days := int64(dayCount(period.start, period.end) + 1)
			earned = mul(new(big.Rat).Quo(e.rateOn(period.end), big.NewRat(periods, 1)), big.NewRat(active, days))
			weekly := cents(must(moneyMinor(e.WeeklyHours)))
			check.RegularMinutes = int(roundCents(mul(weekly, big.NewRat(60*active, 7))) / 100)
		}
		check.workedMinor = roundCents(earned)
		check.Wages = wireMoney(check.workedMinor)
		holidayMinor := roundCents(holidayPay)
		check.HolidayPay = wireMoney(holidayMinor)
		vacation := roundCents(mul(new(big.Rat).Add(cents(check.workedMinor), cents(holidayMinor)), vacationRate))
		check.VacationPay, check.VacationAccrued = "0.00", "0.00"
		regular := check.workedMinor + holidayMinor
		switch e.Vacation.Treatment {
		case "per_cheque":
			check.VacationPay = wireMoney(vacation)
			regular += vacation
		case "accrued":
			check.VacationAccrued = wireMoney(vacation)
		}
		var bonus int64
		previous := e.periodContaining(period.start.AddDate(0, 0, -1))
		for _, x := range earnings {
			// Irregular pay joins the first cheque paid on or after its date.
			if date := civil(x.PayDate); x.EmploymentID == e.ID && date.After(adjustPayDate(previous.payDate, e.PayDateRule)) && !date.After(payDate) {
				bonus += must(moneyMinor(x.Amount))
			}
		}
		check.Bonus = wireMoney(bonus)
		gross := regular + bonus
		check.Gross = wireMoney(gross)

		var pretax, posttax int64
		for _, d := range e.Deductions {
			amount := must(moneyMinor(d.Amount))
			if d.Kind == "percent" {
				amount = roundCents(mul(cents(gross), cents(amount), big.NewRat(1, 100)))
			}
			amount = min(amount, gross-pretax-posttax)
			if d.Timing == "pretax" {
				pretax += amount
			} else {
				posttax += amount
			}
			check.Deductions = append(check.Deductions, paycheckLine{Name: d.Name, Amount: wireMoney(amount), Timing: d.Timing})
		}
		var taken deductions
		if rules, ok := projectedRulesFor(e.Province, payDate); ok {
			taken = rules.deduct(payInput{regular: regular, bonus: bonus, pretax: pretax, periods: periods, ytd: ytd,
				federalClaim: claimOf(e.FederalClaim), provincialClaim: claimOf(e.ProvincialClaim)})
			check.Rules = rules.version
		} else {
			check.Rules = "unsupported"
		}
		ytd.pensionable += gross
		ytd.cpp += taken.CPP
		ytd.cpp2 += taken.CPP2
		ytd.ei += taken.EI
		check.CPP, check.CPP2, check.EI = wireMoney(taken.CPP), wireMoney(taken.CPP2), wireMoney(taken.EI)
		check.FederalTax, check.ProvincialTax = wireMoney(taken.FederalTax), wireMoney(taken.ProvincialTax)
		check.netMinor = max(0, gross-taken.total()-pretax-posttax)
		check.Net = wireMoney(check.netMinor)
		result = append(result, check)
		period = e.periodContaining(period.end.AddDate(0, 0, 1))
	}
}

func must[T any](value T, err error) T {
	if err != nil {
		panic(err)
	}
	return value
}
