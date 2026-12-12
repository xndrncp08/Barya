package main

import (
	"slices"
	"testing"
)

func TestGravityUsesBranchEvidence(t *testing.T) {
	in := forecastInputs{opening: 10001, credit: -911, plans: plans{Employments: []employment{{ID: "hourly", PayType: "hourly"}}}}
	in.posted = []forecastEvent{
		{Kind: "paycheck", SourceID: "hourly", Paycheck: &paycheck{ShiftCount: 2}, Date: "2026-12-13", minor: 3000},
		{Kind: "paycheck", SourceID: "salary", Paycheck: &paycheck{ShiftCount: 6}, Date: "2026-12-13", minor: 2000},
	}
	req := forecastRequest{Currency: "CAD", AnchorDate: "2026-12-11", Days: 30}
	evaluate := func(extra []forecastEvent) map[string]gravityNode {
		f, err := projectForecast(in, req, 1, extra)
		if err != nil {
			t.Fatal(err)
		}
		m := summarize(in, f, map[string]int64{"2026-12-13": 2000})
		goals := projectGoals(f, []savingsGoal{{Target: "200.00", StartDate: req.AnchorDate, Deadline: "2027-01-10", Strategy: "weekly", Amount: "50.00", Envelope: "Trip"}}, map[string]int64{"Trip": 5000})
		got := map[string]gravityNode{}
		for _, n := range gravity(in, f, m, goals, true) {
			got[n.ID] = n
		}
		return got
	}
	base := evaluate(nil)
	alt := evaluate([]forecastEvent{{Kind: "hypothetical", Date: "2026-12-12", minor: -9002}})
	for key, want := range map[string]string{"Shifts": "2", "Income": "50.00", "Accounts": "100.01", "Expenses": "90.02", "Forecast": "59.99", "Credit": "-9.11", "Loans": "20.00", "Net worth": "30.88", "Goals": "59.99", "Autopilot": "9.99"} {
		if alt[key].Value != want {
			t.Errorf("%s: %q want %q", key, alt[key].Value, want)
		}
	}
	if base["Forecast"].Value != "150.01" || base["Goals"].Value != "150.01" || slices.Contains(base["Forecast"].Inputs, "Expenses") {
		t.Fatal(base)
	}
	for k, want := range map[string][]string{"Income": {"Shifts"}, "Forecast": {"Accounts", "Income", "Expenses"}, "Goals": {"Forecast", "Autopilot"}, "Net worth": {"Forecast", "Credit", "Loans"}} {
		if !slices.Equal(alt[k].Inputs, want) {
			t.Error(alt[k])
		}
	}
}

func BenchmarkGravityYear(b *testing.B) {
	f := forecastResult{Points: make([]scenarioPoint, 365), Events: make([]forecastEvent, 365), OpeningBalance: "10.00"}
	for i := range f.Events {
		f.Events[i].minor = -1
	}
	for b.Loop() {
		gravity(forecastInputs{}, f, branchMetrics{Debt: "0.00"}, nil, false)
	}
}
