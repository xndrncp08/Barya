package main

import (
	"errors"
	"math/big"
	"regexp"
	"slices"
	"strings"
	"time"
)

var (
	clockPattern   = regexp.MustCompile(`^([01][0-9]|2[0-3]):[0-5][0-9]$`)
	percentPattern = regexp.MustCompile(`^[0-9]{1,2}(\.[0-9]{1,2})?$`)
	frequencyDays  = map[string]int{"weekly": 7, "biweekly": 14}
	periodsPerYear = map[string]int64{"weekly": 52, "biweekly": 26, "semimonthly": 24, "monthly": 12}
)

type employment struct {
	ID                 string `json:"id"`
	Name               string `json:"name"`
	AccountID          string `json:"accountId"`
	HourlyRate         string `json:"hourlyRate"`
	Frequency          string `json:"frequency"`
	PeriodEnd          string `json:"periodEnd"`
	PayDelayDays       int    `json:"payDelayDays"`
	VacationPayPercent string `json:"vacationPayPercent"`
	Province           string `json:"province"`
	Timezone           string `json:"timezone"`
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
	Employments []employment `json:"employments"`
	Shifts      []shift      `json:"shifts"`
	Obligations []obligation `json:"obligations"`
}

func (e *employment) validate() error {
	e.ID, e.AccountID = strings.ToLower(e.ID), strings.ToLower(e.AccountID)
	e.Name = strings.TrimSpace(e.Name)
	if e.Province == "" {
		e.Province = "AB"
	}
	if e.Timezone == "" {
		e.Timezone = "America/Edmonton"
	}
	if e.VacationPayPercent == "" {
		e.VacationPayPercent = "0"
	}
	rate, err := moneyMinor(e.HourlyRate)
	switch {
	case !uuidPattern.MatchString(e.ID) || !uuidPattern.MatchString(e.AccountID) || !safeLabel(e.Name, 80):
		return errors.New("enter an employer name and choose a deposit account")
	case err != nil || rate <= 0 || rate > 1_000_000:
		return errors.New("enter an hourly rate between 0.01 and 10000.00")
	case periodsPerYear[e.Frequency] == 0:
		return errors.New("choose a weekly, biweekly, semimonthly or monthly pay frequency")
	case e.PayDelayDays < 0 || e.PayDelayDays > 31:
		return errors.New("the pay date must fall within 31 days of the period end")
	case !percentPattern.MatchString(e.VacationPayPercent) || rat(e.VacationPayPercent).Cmp(big.NewRat(20, 1)) > 0:
		return errors.New("vacation pay must be between 0 and 20 percent")
	case e.Province != "AB":
		return errors.New("payroll estimates currently support Alberta only")
	}
	if anchor, err := civilDate(e.PeriodEnd); err != nil || anchor.Year() < 2000 || anchor.Year() > 2100 {
		return errors.New("enter the end date of a recent pay period")
	}
	if _, err := time.LoadLocation(e.Timezone); err != nil || !strings.Contains(e.Timezone, "/") {
		return errors.New("choose a valid IANA time zone")
	}
	e.HourlyRate = wireMoney(rate)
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
	if !uuidPattern.MatchString(r.ID) || (r.Kind != "employment" && r.Kind != "shift" && r.Kind != "obligation") {
		return errors.New("choose an employment, shift or obligation to remove")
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

type paycheck struct {
	EmploymentID   string `json:"employmentId"`
	PeriodStart    string `json:"periodStart"`
	PeriodEnd      string `json:"periodEnd"`
	PayDate        string `json:"payDate"`
	RegularMinutes int    `json:"regularMinutes"`
	OvertimeMin    int    `json:"overtimeMinutes"`
	ShiftCount     int    `json:"shiftCount"`
	Gross          string `json:"gross"`
	VacationPay    string `json:"vacationPay"`
	CPP            string `json:"cpp"`
	CPP2           string `json:"cpp2"`
	EI             string `json:"ei"`
	FederalTax     string `json:"federalTax"`
	ProvincialTax  string `json:"provincialTax"`
	Net            string `json:"net"`
	Rules          string `json:"rules"`
	netMinor       int64
}

// estimatePaychecks returns estimated paychecks with pay dates from the start of from's year through
// to. Earlier periods in the same calendar year accumulate the CPP and EI year-to-date amounts.
func estimatePaychecks(e employment, shifts []shift, through time.Time, yearOf time.Time) []paycheck {
	location, err := time.LoadLocation(e.Timezone)
	if err != nil {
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
	worked := allocateOvertime(minutes, civil(e.PeriodEnd).AddDate(0, 0, 1))
	rate := cents(must(moneyMinor(e.HourlyRate)))
	vacation := new(big.Rat).Quo(rat(e.VacationPayPercent), big.NewRat(100, 1))

	jan1 := time.Date(yearOf.Year(), 1, 1, 0, 0, 0, 0, time.UTC)
	period := e.periodContaining(jan1.AddDate(0, 0, -e.PayDelayDays))
	if period.payDate.Before(jan1) {
		period = e.periodContaining(period.end.AddDate(0, 0, 1))
	}
	var result []paycheck
	ytd := payrollYTD{}
	year := jan1.Year()
	for !period.payDate.After(through) {
		if period.payDate.Year() != year {
			year, ytd = period.payDate.Year(), payrollYTD{}
		}
		check := paycheck{EmploymentID: e.ID, PeriodStart: period.start.Format(time.DateOnly),
			PeriodEnd: period.end.Format(time.DateOnly), PayDate: period.payDate.Format(time.DateOnly)}
		for day := period.start; !day.After(period.end); day = day.AddDate(0, 0, 1) {
			check.RegularMinutes += worked[day].regular
			check.OvertimeMin += worked[day].overtime
			check.ShiftCount += counts[day]
		}
		weighted := new(big.Rat).Add(big.NewRat(int64(check.RegularMinutes), 60), big.NewRat(int64(check.OvertimeMin)*3, 120))
		earned := mul(rate, weighted)
		vacationPay := mul(earned, vacation)
		gross := roundCents(new(big.Rat).Add(earned, vacationPay))
		check.Gross, check.VacationPay = wireMoney(gross), wireMoney(roundCents(vacationPay))
		var taken deductions
		if rules, ok := rulesFor(e.Province, period.payDate); ok {
			taken = rules.estimate(gross, periodsPerYear[e.Frequency], ytd)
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
		check.netMinor = gross - taken.total()
		check.Net = wireMoney(check.netMinor)
		result = append(result, check)
		period = e.periodContaining(period.end.AddDate(0, 0, 1))
	}
	return result
}

func must[T any](value T, err error) T {
	if err != nil {
		panic(err)
	}
	return value
}
