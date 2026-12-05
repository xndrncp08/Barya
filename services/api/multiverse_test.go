package main

import (
	"strings"
	"testing"
)

func TestLoanAmortization(t *testing.T) {
	// $20,000 at 6% for 60 months is the textbook $386.66 monthly payment.
	payments := loanPayments(2000000, "6.00", 60)
	if len(payments) != 60 || payments[0] != 38666 {
		t.Fatalf("payments %d first %d", len(payments), payments[0])
	}
	var total int64
	for _, p := range payments {
		total += p
	}
	// Interest over the term is the total paid less principal; the last payment settles exactly.
	if interest := total - 2000000; interest < 319900 || interest > 320000 {
		t.Fatalf("interest %d", interest)
	}
	if free := loanPayments(120000, "0", 12); free[0] != 10000 || free[11] != 10000 {
		t.Fatalf("interest-free %v", free)
	}
}

func TestScenarioChangesValidate(t *testing.T) {
	bad := []scenarioChange{
		{Kind: "teleport", Date: "2026-12-10"},
		{Kind: "purchase", Date: "2026-12-10", Amount: "-5"},
		{Kind: "loan", Date: "2026-12-10", Amount: "1000", DownPayment: "1000", TermMonths: 12},
		{Kind: "fewer_shifts", Date: "2026-12-10", EmploymentID: testID(1), Weekdays: []int{9}},
		{Kind: "recurring", Date: "2026-12-10", Amount: "10", Direction: "sideways", Cadence: "monthly"},
	}
	for _, c := range bad {
		if err := c.validate(); err == nil {
			t.Errorf("accepted %+v", c)
		}
	}
}

func TestScenarioOverlaysStayBounded(t *testing.T) {
	anchor, end := civil("2026-12-04"), civil("2027-12-04")
	in := forecastInputs{plans: plans{Employments: []employment{testEmployment()}}, cashCurrency: map[string]string{testID(901): "CAD"}}
	ancient := []scenarioChange{{Kind: "weekly_shifts", Date: "0001-01-01", EmploymentID: testID(900), Weekdays: []int{0, 1, 2, 3, 4, 5, 6}, Start: "09:00", End: "17:00"}}
	shaped, _, _, err := overlay(in, ancient, "CAD", anchor, end)
	// From five weeks before the anchor year through the horizon (about 740 days), not two thousand years.
	if err != nil || len(shaped.plans.Shifts) > 740 {
		t.Fatalf("pattern produced %d shifts (%v)", len(shaped.plans.Shifts), err)
	}
	loan := []scenarioChange{{Kind: "loan", Date: "2027-01-31", Amount: "1200", DownPayment: "0", AnnualRate: "0", TermMonths: 3, Description: "Desk"}}
	_, events, _, _ := overlay(in, loan, "CAD", anchor, end)
	var dates []string
	for _, e := range events {
		dates = append(dates, e.Date)
	}
	if strings.Join(dates, ",") != "2027-01-31,2027-02-28,2027-03-31,2027-04-30" {
		t.Fatalf("loan payment dates %v", dates)
	}
}
