package main

import "testing"

func TestGoalFundingProtectsBillsAndSharesEnvelope(t *testing.T) {
	f := forecastResult{AnchorDate: "2026-12-11", opening: 10000}
	for day := range 15 {
		balance := "100.00"
		if day == 7 {
			balance = "40.00"
		}
		if day > 7 {
			balance = "150.00"
		}
		f.Points = append(f.Points, scenarioPoint{Date: civil(f.AnchorDate).AddDate(0, 0, day+1).Format("2006-01-02"), Balance: balance, minor: must(moneyMinor(balance))})
	}
	f.Events = []forecastEvent{{Kind: "paycheck", Date: "2026-12-25", minor: 10000}}
	goals := []savingsGoal{
		{ID: "second", Target: "100.00", Deadline: "2026-12-25", StartDate: f.AnchorDate, Priority: 2, Envelope: "Reserve", Strategy: "payday", Percent: 50},
		{ID: "first", Target: "100.00", Deadline: "2026-12-25", StartDate: f.AnchorDate, Priority: 1, Envelope: "Reserve", Strategy: "weekly", Amount: "40.00"},
	}
	got := projectGoals(f, goals, map[string]int64{"Reserve": 6000})
	if got[0].ID != "first" || got[0].Funded != "40.00" || got[1].Funded != "0.00" {
		t.Fatalf("the available envelope must be shared once in priority order: %+v %+v", got[0].Funded, got[1].Funded)
	}
	if got[0].Points[7].Amount != "40.00" || got[0].Projected != "80.00" || *got[0].Shortfall != "20.00" || *got[0].RequiredWeekly != "30.00" || got[1].Projected != "50.00" {
		t.Fatalf("late bills and pay should shape funding: %+v %+v", got[0], got[1])
	}
	f.Points[7].Balance, f.Points[7].minor = "100.00", 10000
	revised := projectGoals(f, goals, map[string]int64{"Reserve": 6000})
	if revised[0].Completion != "2026-12-18" || *revised[0].Shortfall != "0.00" {
		t.Fatalf("removing the expense should advance the first goal: %+v", revised[0])
	}
}

func TestGoalMutationValidatesItsOwnRecord(t *testing.T) {
	goal := savingsGoal{ID: "2d175912-e49b-4aba-bfb0-5c92d669d09a", Name: "Target", Target: "150", StartDate: "2026-12-11",
		Deadline: "2027-01-11", Priority: 1, Strategy: "weekly", Amount: "20"}
	version := int64(1)
	m := mutation{ID: "190aa0e1-d249-420e-a835-d410f7462fce", ExpectedVersion: &version, Kind: "goal", Goal: &goal}
	if amount, err := m.validate(); err != nil || amount != 0 || goal.Target != "150.00" {
		t.Fatalf("valid goal returned amount %d, error %v, target %s", amount, err, goal.Target)
	}
	m.Scenario = &savedScenario{}
	if _, err := m.validate(); err == nil {
		t.Fatal("accepted a goal mixed with another plan record")
	}
}

func TestGoalEnvelopesUseSuccessfulVirtualAllocations(t *testing.T) {
	state := autopilotState{runs: map[string]autopilotRun{
		"a": {Status: "succeeded", Records: []autopilotRecord{{Kind: "allocation", Envelope: "Reserve", Amount: "999999999999.00"}}},
		"b": {Status: "failed", Records: []autopilotRecord{{Kind: "allocation", Envelope: "Other", Amount: "70.00"}}},
	}}
	got := goalEnvelopeBalances(state, []savingsGoal{{Target: "50.00", Envelope: "Reserve"}, {Target: "10.00", Envelope: "Other"}})
	if got["Reserve"] != 5000 || got["Other"] != 0 {
		t.Fatalf("unexpected virtual funding: %v", got)
	}
}
