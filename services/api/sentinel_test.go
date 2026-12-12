package main

import (
	"strings"
	"testing"
)

func expense(id int, date, description, amount string) entry {
	return entry{ID: testID(id), Kind: "expense", Date: date, Description: description, Amount: amount, AccountID: testID(99), Currency: "CAD"}
}

func TestSentinelRulesExplainWithoutOverclaiming(t *testing.T) {
	in := sentinelInput{anchor: civil("2026-12-04")}
	in.entries = []entry{
		expense(1, "2026-12-01", "Corner Café", "4.50"), expense(2, "2026-12-02", "corner cafe", "4.50"),
		expense(3, "2026-09-03", "StreamCo", "15.99"), expense(4, "2026-10-03", "StreamCo", "15.99"), expense(5, "2026-11-03", "StreamCo", "17.99"),
		expense(6, "2026-11-20", "Refunded", "90.00"),
		{ID: testID(7), Kind: "reversal", ReversalOf: testID(6), Date: "2026-11-21", Amount: "90.00", Description: "Reversal"},
		expense(8, "2026-11-22", "Refunded", "90.00"),
	}
	for i := range 300 {
		in.entries = append(in.entries, expense(1000+i, "2026-11-25", "Vending", "2.00"))
	}
	duplicates := duplicateCharges(in)
	if len(duplicates) != 2 || !strings.Contains(duplicates[0].Title, "300 Vending charges") || len(duplicates[0].Records) != 6 {
		t.Fatalf("grouped duplicates %+v", duplicates)
	}
	duplicates = duplicates[1:]
	if len(duplicates) != 1 || duplicates[0].Confidence != "possible" || !strings.Contains(duplicates[0].Limitations, "not an indication of fraud") {
		t.Fatalf("duplicates %+v", duplicates)
	}
	increases := subscriptionIncreases(in)
	if len(increases) != 1 || increases[0].Impact != "-24.00" || increases[0].Records[1].Amount != "17.99" {
		t.Fatalf("subscription %+v", increases)
	}
	// A reversed charge followed by a new one is not a duplicate.
	for _, f := range duplicates {
		if strings.Contains(f.Fingerprint, testID(8)) {
			t.Fatalf("reversed charge flagged %+v", f)
		}
	}

	shortfall := sentinelInput{forecast: forecastResult{Currency: "CAD", LowestBalance: "-40.00", FirstShortfall: "2026-12-20",
		Points: []scenarioPoint{{Date: "2026-12-20", Balance: "-40.00"}},
		Events: []forecastEvent{{Date: "2026-12-20", Kind: "obligation", Description: "Rent", Amount: "-820.00", minor: -82000}}}}
	if got := cashShortfalls(shortfall); len(got) != 1 || got[0].Severity != "critical" || got[0].Records[0].Description != "Rent" {
		t.Fatalf("shortfall %+v", got)
	}
	shortfall.forecast.LowestBalance, shortfall.forecast.FirstShortfall = "40.00", ""
	shortfall.forecast.Points[0].Balance = "40.00"
	if got := cashShortfalls(shortfall); got != nil {
		t.Fatalf("no threshold, no finding: %+v", got)
	}
	shortfall.prefs.LowBalance = "100.00"
	if got := cashShortfalls(shortfall); len(got) != 1 || got[0].Severity != "warning" {
		t.Fatalf("low balance threshold %+v", got)
	}
}

func TestFindingStateIdentityIsDeterministic(t *testing.T) {
	a := alertState{Fingerprint: "duplicate_charge:x:y", Status: "dismissed"}
	b := alertState{Fingerprint: "duplicate_charge:x:y", Status: "snoozed", Until: "2026-12-11"}
	if a.validate() != nil || b.validate() != nil || a.ID != b.ID || !uuidPattern.MatchString(a.ID) {
		t.Fatalf("ids %s %s", a.ID, b.ID)
	}
	if err := (&alertState{Fingerprint: "x", Status: "snoozed"}).validate(); err == nil {
		t.Fatal("a snooze needs a return date")
	}
	if err := (&sentinelPreferences{Disabled: []string{"crystal_ball"}}).validate(); err == nil {
		t.Fatal("unknown rules must be rejected")
	}
}

func TestSentinelUsesOnlyCADForCashComparisons(t *testing.T) {
	in := sentinelInput{anchor: civil("2026-12-04"), accounts: map[string]account{"a": {Currency: "CAD"}, "b": {Currency: "USD"}}}
	in.entries = []entry{expense(1, "2026-12-01", "Cafe", "4.50"), expense(2, "2026-12-01", "Cafe", "4.50")}
	in.entries[1].Currency = "USD"
	in.forecast.Events = []forecastEvent{{Kind: "paycheck", minor: 10000}}
	in.plans.Obligations = []obligation{{Name: "Rent", AccountID: "a", Amount: "1200.00"}, {Name: "Foreign bill", AccountID: "b", Amount: "1200.00"}}
	if len(duplicateCharges(in)) != 0 {
		t.Fatal("different currencies flagged as duplicates")
	}
	if got := largeRecurring(in); len(got) != 1 || !strings.Contains(got[0].Title, "Rent") {
		t.Fatalf("compared foreign cost to CAD income: %+v", got)
	}
}
