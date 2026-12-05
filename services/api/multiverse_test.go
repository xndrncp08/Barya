package main

import "testing"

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
