package main

import "testing"

func TestPulseThresholds(t *testing.T) {
	const day = "2026-12-04"
	req := forecastRequest{Currency: "CAD", AnchorDate: day, Days: 90}
	measure := func(in forecastInputs, p pulseLedger) map[string]reading {
		t.Helper()
		f, err := projectForecast(in, req, 1, nil)
		if err != nil {
			t.Fatal(err)
		}
		all, err := indicators(projectionBase{inputs: in, forecast: f}, p)
		if err != nil {
			t.Fatal(err)
		}
		got := map[string]reading{}
		for _, m := range all {
			got[m.ID] = m.Points[0]
		}
		return got
	}
	empty := measure(forecastInputs{}, pulseLedger{})
	if len(empty) != 7 {
		t.Fatal(empty)
	}
	for _, r := range empty {
		if r.State != "insufficient" || r.Value != "" {
			t.Fatal(r)
		}
	}
	for _, tc := range []struct {
		cash, weak, spent, owed int64
		state                   string
	}{
		{3000, 8000, 8999, 0, "healthy"}, {700, 7999, 9000, 700, "caution"}, {699, 5000, 10001, 700, "critical"},
	} {
		result := measure(forecastInputs{opening: tc.cash, recentOutflow: 9000}, pulseLedger{cash: true, card: true, income: [3]int64{10000, tc.weak, 10000}, expenses: tc.spent, owed: tc.owed, history: 90})
		for _, id := range []string{"runway", "spending", "debt", "stability"} {
			if result[id].State != tc.state {
				t.Fatal(id, tc, result[id])
			}
		}
	}
	in := forecastInputs{opening: 10000, cashCurrency: map[string]string{"cash": "CAD"}}
	in.plans.Obligations = []obligation{{ID: "1", Name: "Rent", AccountID: "cash", FirstDue: "2027-01-03", Amount: "90.01", Cadence: "monthly", EndsOn: "2027-01-03"}}
	in.plans.Goals = []savingsGoal{{ID: "2", Name: "Trip", Target: "50.00", Strategy: "weekly", Amount: "10.00", StartDate: day, Deadline: "2026-12-25"}}
	result := measure(in, pulseLedger{cash: true})
	if result["bills"].Value != "90.01" || result["savings"].Value != "9.99" || result["savings"].State != "critical" || result["liquidity"].Value != "100.00" {
		t.Fatal(result)
	}
	in.opening = 0
	result = measure(in, pulseLedger{cash: true})
	if result["bills"].State != "critical" || result["liquidity"].State != "caution" {
		t.Fatal(result)
	}
}

func TestPulseLinksOnlyOpenFindings(t *testing.T) {
	items := []indicator{{ID: "liquidity"}, {ID: "savings"}}
	linkPulse(items, []finding{{Rule: "cash_shortfall", Status: "dismissed", Title: "Old"}, {Rule: "cash_shortfall", Status: "open", Title: "Low"}}, []milestone{{ID: "goal:1", Kind: "goal", Title: "Reserve", Action: "Review"}})
	if items[0].Alert != "Low" || items[0].MilestoneID != "" || items[1].MilestoneID != "goal:1" {
		t.Fatal(items)
	}
}
