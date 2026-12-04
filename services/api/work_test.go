package main

import (
	"testing"
	"time"
)

func testEmployment() employment {
	return employment{ID: testID(900), Name: "Synthetic Grocer", AccountID: testID(901), HourlyRate: "20.00",
		Frequency: "biweekly", PeriodEnd: "2026-11-28", PayDelayDays: 6, VacationPayPercent: "0",
		Province: "AB", Timezone: "America/Edmonton"}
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
	checks := estimatePaychecks(e, shifts, civil("2027-01-31"), civil("2026-12-04"))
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
	e.VacationPayPercent = "4"
	withVacation := estimatePaychecks(e, shifts[:1], civil("2026-12-31"), civil("2026-12-04"))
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
