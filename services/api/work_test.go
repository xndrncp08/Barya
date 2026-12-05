package main

import (
	"math/big"
	"testing"
	"time"
)

func testEmployment() employment {
	e := employment{ID: testID(900), Name: "Synthetic Grocer", AccountID: testID(901), HourlyRate: "20.00",
		Frequency: "biweekly", PeriodEnd: "2026-11-28", PayDelayDays: 6}
	if err := e.validate(); err != nil {
		panic(err)
	}
	return e
}

func TestShiftMinutesAcrossMidnightAndDST(t *testing.T) {
	edmonton, _ := time.LoadLocation("America/Edmonton")
	overnight := shift{Date: "2026-12-10", Start: "22:00", End: "06:30", BreakMinutes: 30}
	if got := overnight.paidMinutes(edmonton); got != 480 {
		t.Fatalf("overnight paid minutes %d", got)
	}
	// Clocks sprang forward at 02:00 on 2026-03-08, so 22:00 to 06:00 is seven elapsed hours.
	springForward := shift{Date: "2026-03-07", Start: "22:00", End: "06:00"}
	if got := springForward.paidMinutes(edmonton); got != 420 {
		t.Fatalf("spring-forward shift paid minutes %d", got)
	}
	if got := (shift{Date: "2026-12-10", Start: "09:00", End: "09:30", BreakMinutes: 60}).paidMinutes(edmonton); got != 0 {
		t.Fatalf("a break longer than the shift must not produce negative time, got %d", got)
	}
}

func TestPayPeriods(t *testing.T) {
	e := testEmployment()
	for date, want := range map[string][3]string{
		"2026-11-28": {"2026-11-15", "2026-11-28", "2026-12-04"},
		"2026-11-29": {"2026-11-29", "2026-12-12", "2026-12-18"},
		"2026-01-01": {"2025-12-21", "2027-01-03", ""},
	} {
		got := e.periodContaining(civil(date))
		if want[2] == "" {
			if !got.start.Before(civil(date)) || got.end.Before(civil(date)) {
				t.Errorf("%s outside its period %v–%v", date, got.start, got.end)
			}
			continue
		}
		if got.start.Format(time.DateOnly) != want[0] || got.end.Format(time.DateOnly) != want[1] || got.payDate.Format(time.DateOnly) != want[2] {
			t.Errorf("period for %s: %v %v %v", date, got.start, got.end, got.payDate)
		}
	}
	e.Frequency, e.PayDelayDays = "semimonthly", 0
	if got := e.periodContaining(civil("2026-02-20")); got.start.Format(time.DateOnly) != "2026-02-16" || got.end.Format(time.DateOnly) != "2026-02-28" {
		t.Errorf("semimonthly second half %v %v", got.start, got.end)
	}
}

func TestAlbertaOvertimeTakesGreaterOfDailyOrWeekly(t *testing.T) {
	anchor := civil("2026-11-29")
	day := func(offset int) time.Time { return anchor.AddDate(0, 0, offset) }
	// Five 9.5-hour days: 7.5 daily overtime hours versus 3.5 weekly hours over 44, so daily wins.
	daily := allocateOvertime(map[time.Time]int{day(0): 570, day(1): 570, day(2): 570, day(3): 570, day(4): 570}, anchor)
	total := 0
	for _, worked := range daily {
		total += worked.overtime
	}
	if total != 450 {
		t.Fatalf("daily overtime %d", total)
	}
	// Six 8-hour days: no daily overtime, 4 weekly hours taken from the last day.
	weekly := allocateOvertime(map[time.Time]int{day(0): 480, day(1): 480, day(2): 480, day(3): 480, day(4): 480, day(5): 480}, anchor)
	if weekly[day(5)] != (workedDay{regular: 240, overtime: 240}) || weekly[day(0)].overtime != 0 {
		t.Fatalf("weekly overtime allocation %+v", weekly)
	}
}

func TestEstimatedPaychecksCarryYearToDateAndChangeWithShifts(t *testing.T) {
	e := testEmployment()
	shifts := []shift{
		{ID: testID(910), EmploymentID: e.ID, Date: "2026-11-30", Start: "09:00", End: "17:30", BreakMinutes: 30},
		{ID: testID(911), EmploymentID: e.ID, Date: "2026-12-01", Start: "09:00", End: "17:30", BreakMinutes: 30},
		{ID: testID(912), EmploymentID: "other", Date: "2026-12-02", Start: "09:00", End: "17:00"},
	}
	checks := estimatePaychecks(e, shifts, nil, nil, civil("2027-01-31"), civil("2026-12-04"))
	var december paycheck
	for _, check := range checks {
		if check.PayDate == "2026-12-18" {
			december = check
		}
	}
	if december.RegularMinutes != 960 || december.ShiftCount != 2 || december.Gross != "320.00" || december.Rules != "ca-ab-2026-01" {
		t.Fatalf("december paycheck %+v", december)
	}
	if december.netMinor >= 32000 || december.netMinor <= 0 || december.Net != wireMoney(december.netMinor) {
		t.Fatalf("net pay %s", december.Net)
	}
	last := checks[len(checks)-1]
	if last.Rules != "ca-ab-2027-01" || last.Gross != "0.00" || last.Net != "0.00" {
		t.Fatalf("2027 paycheck %+v", last)
	}
	e.Vacation = vacationTerms{Treatment: "per_cheque", Percent: "4.00"}
	withVacation := estimatePaychecks(e, shifts[:1], nil, nil, civil("2026-12-31"), civil("2026-12-04"))
	for _, check := range withVacation {
		if check.PayDate == "2026-12-18" && (check.Gross != "166.40" || check.VacationPay != "6.40") {
			t.Fatalf("vacation pay %+v", check)
		}
	}
}

func TestDistantAnchorsStillAdvance(t *testing.T) {
	e := testEmployment()
	e.PeriodEnd = "1700-01-06"
	period := e.periodContaining(civil("2026-12-04"))
	next := e.periodContaining(period.end.AddDate(0, 0, 1))
	if period.start.After(civil("2026-12-04")) || period.end.Before(civil("2026-12-04")) || !next.start.After(period.end) {
		t.Fatalf("periods %v %v", period, next)
	}
	if err := (&employment{ID: testID(1), Name: "Job", AccountID: testID(2), HourlyRate: "20", Frequency: "weekly",
		PeriodEnd: "0001-01-01"}).validate(); err == nil {
		t.Fatal("an implausible period anchor must be rejected")
	}
}

func TestAlbertaGeneralHolidaysAndPayDates(t *testing.T) {
	want := map[string]string{"2026-02-16": "Alberta Family Day", "2026-04-03": "Good Friday", "2026-05-18": "Victoria Day",
		"2026-09-07": "Labour Day", "2026-10-12": "Thanksgiving Day", "2027-03-26": "Good Friday", "2027-05-24": "Victoria Day"}
	for date, name := range want {
		if got := albertaGeneralHolidays(civil(date).Year())[civil(date)]; got != name {
			t.Errorf("%s: %q, want %q", date, got, name)
		}
	}
	christmas := civil("2026-12-25")
	for rule, wantDate := range map[string]string{"exact": "2026-12-25", "previous_business_day": "2026-12-24", "next_business_day": "2026-12-28"} {
		if got := adjustPayDate(christmas, rule).Format(time.DateOnly); got != wantDate {
			t.Errorf("%s moved Christmas to %s", rule, got)
		}
	}
}

func TestHolidayPayFollowsAlbertaRules(t *testing.T) {
	e := testEmployment()
	e.Holiday = holidayTerms{Eligible: true, NormalDays: []int{1, 2, 3, 4, 5}}
	var shifts []shift
	// Four preceding weeks of 8-hour weekdays: $3,200 of wages, so the average daily wage is $160.
	for day := civil("2026-11-27"); day.Before(civil("2026-12-25")); day = day.AddDate(0, 0, 1) {
		if day.Weekday() != time.Saturday && day.Weekday() != time.Sunday {
			shifts = append(shifts, shift{ID: testID(2000 + day.YearDay()), EmploymentID: e.ID, Date: day.Format(time.DateOnly), Start: "09:00", End: "17:00"})
		}
	}
	find := func(checks []paycheck, payDate string) paycheck {
		for _, c := range checks {
			if c.PayDate == payDate {
				return c
			}
		}
		t.Fatalf("no paycheque on %s", payDate)
		return paycheck{}
	}
	// Christmas falls on a normal work day and is not worked: the average daily wage is paid.
	off := find(estimatePaychecks(e, shifts, nil, nil, civil("2027-01-31"), civil("2026-12-04")), "2027-01-01")
	if off.HolidayPay != "160.00" || len(off.Holidays) != 1 {
		t.Fatalf("holiday not worked %+v", off)
	}
	// Working Christmas adds 1.5× for the hours worked on top of the average daily wage.
	worked := append(shifts, shift{ID: testID(2400), EmploymentID: e.ID, Date: "2026-12-25", Start: "09:00", End: "13:00"})
	on := find(estimatePaychecks(e, worked, nil, nil, civil("2027-01-31"), civil("2026-12-04")), "2027-01-01")
	if on.HolidayPay != "200.00" || on.HolidayMinutes != 240 {
		t.Fatalf("holiday worked %+v", on)
	}
	e.Holiday.Eligible = false
	if none := find(estimatePaychecks(e, shifts, nil, nil, civil("2027-01-31"), civil("2026-12-04")), "2027-01-01"); none.HolidayPay != "0.00" {
		t.Fatalf("ineligible holiday pay %s", none.HolidayPay)
	}
}

func TestSalaryRateChangesBonusesAndDeductions(t *testing.T) {
	e := testEmployment()
	e.PayType, e.WeeklyHours = "salary", "40"
	e.Rates = []rateChange{{From: "2026-01-01", Amount: "52000"}, {From: "2026-12-10", Amount: "65000"}}
	if err := e.validate(); err != nil {
		t.Fatal(err)
	}
	checks := estimatePaychecks(e, nil, []earning{{EmploymentID: e.ID, PayDate: "2026-12-16", Kind: "bonus", Amount: "1000"}}, nil,
		civil("2026-12-31"), civil("2026-12-04"))
	var before, after paycheck
	for _, c := range checks {
		switch c.PayDate {
		case "2026-12-04":
			before = c
		case "2026-12-18":
			after = c
		}
	}
	if before.Gross != "2000.00" || before.RegularMinutes != 4800 || before.Bonus != "0.00" {
		t.Fatalf("salary before the raise %+v", before)
	}
	// The raise is in effect at the period end, and the bonus joins the next cheque.
	if after.Wages != "2500.00" || after.Bonus != "1000.00" || after.Gross != "3500.00" {
		t.Fatalf("salary after the raise %+v", after)
	}
	rules := albertaRules[2026]
	plain := rules.deduct(payInput{regular: 250000, periods: 26})
	withBonus := rules.deduct(payInput{regular: 250000, bonus: 100000, periods: 26})
	if withBonus.CPP <= plain.CPP || withBonus.FederalTax <= plain.FederalTax {
		t.Fatalf("bonus should add contributions and tax: %+v vs %+v", withBonus, plain)
	}
	pension := rules.deduct(payInput{regular: 200000, pretax: 10000, periods: 26})
	base := rules.deduct(payInput{regular: 200000, periods: 26})
	if pension.CPP != base.CPP || pension.EI != base.EI || pension.FederalTax >= base.FederalTax {
		t.Fatalf("a pre-tax deduction lowers income tax only: %+v vs %+v", pension, base)
	}
}

func TestSecondEmployerClaimCodeZero(t *testing.T) {
	// Claim code 0 removes the basic personal amounts; derived from the 122nd edition formulas for
	// $2,000.00 biweekly: T3 = 0.14A − K2 − K4 = 6,547.19 and T4 = 0.08A − K2P = 3,861.33.
	got := albertaRules[2026].deduct(payInput{regular: 200000, periods: 26, federalClaim: new(big.Rat), provincialClaim: new(big.Rat)})
	if got.FederalTax != 25182 || got.ProvincialTax != 14851 {
		t.Fatalf("claim code 0 %+v", got)
	}
}

func TestYearToDateSnapshotSupersedesEstimates(t *testing.T) {
	e := testEmployment()
	e.YTD = &ytdSnapshot{AsOf: "2026-11-30", Pensionable: "80000.00", CPP: "4230.45", CPP2: "216.00", EI: "1123.07"}
	shifts := []shift{{ID: testID(3000), EmploymentID: e.ID, Date: "2026-12-01", Start: "09:00", End: "17:00"}}
	for _, c := range estimatePaychecks(e, shifts, nil, nil, civil("2026-12-31"), civil("2026-12-04")) {
		if c.PayDate == "2026-12-18" && (c.CPP != "0.00" || c.EI != "0.00" || c.CPP2 != "6.40") {
			t.Fatalf("year-to-date maxima should stop base CPP and EI: %+v", c)
		}
	}
}
