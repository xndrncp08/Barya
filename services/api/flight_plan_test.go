package main

import (
	"strings"
	"testing"
)

func TestFlightPlanTimingAndPriority(t *testing.T) {
	day := "2026-12-12"
	in := forecastInputs{opening: 30000}
	f, err := projectForecast(in, forecastRequest{Currency: "CAD", AnchorDate: day, Days: 90}, 7, nil)
	if err != nil {
		t.Fatal(err)
	}
	goals := []savingsGoal{
		{ID: "second", Name: "Trip", Priority: 2, Target: "100.00", Deadline: "2026-12-19", StartDate: day, Strategy: "weekly", Amount: "50.00"},
		{ID: "first", Name: "Rent", Priority: 1, Target: "100.00", Deadline: "2026-12-19", StartDate: day, Strategy: "weekly", Amount: "100.00"},
	}
	plan := makeFlightPlan(f, -5201, goals, nil, []finding{{Status: "dismissed"}, {Status: "open", Fingerprint: "open", Severity: "warning"}})
	if len(plan.Points) != 91 || len(plan.Milestones) != 5 || plan.Milestones[0].ID != "sentinel:open" {
		t.Fatal(plan.Milestones)
	}
	byID := map[string]milestone{}
	for _, m := range plan.Milestones {
		byID[m.ID] = m
	}
	late := byID["goal:second"]
	if late.GravityNode != "Goals" || late.Amount != "50.00" || late.ProposedDeadline != "2026-12-26" || !late.Attention || !strings.Contains(late.Dependency, "Rent") {
		t.Fatal(late)
	}
	if byID["credit"].Amount != "-52.01" || byID["buffer"].Amount != "300.00" || plan.Points[90].Balance != "300.00" {
		t.Fatal(plan.Milestones)
	}
	if goals[0].Deadline != "2026-12-19" {
		t.Fatal("preview changed a goal")
	}
}

func TestFlightPlanOpeningShortfall(t *testing.T) {
	req := forecastRequest{Currency: "CAD", AnchorDate: "2026-12-12", Days: 90}
	f, err := projectForecast(forecastInputs{opening: -1, posted: []forecastEvent{{Kind: "scheduled", key: "entry:1", Date: "2026-12-13", minor: 200}}}, req, 3, nil)
	if err != nil {
		t.Fatal(err)
	}
	findings := cashShortfalls(sentinelInput{forecast: f})
	if len(findings) != 1 || !strings.Contains(findings[0].Title, req.AnchorDate) {
		t.Fatal(findings)
	}
	findings[0].Status = "open"
	p := makeFlightPlan(f, 0, nil, nil, findings)
	if len(p.Milestones) != 2 || p.Milestones[0].Date != req.AnchorDate || p.Milestones[0].Amount != "-0.01" {
		t.Fatal(p.Milestones)
	}
}
