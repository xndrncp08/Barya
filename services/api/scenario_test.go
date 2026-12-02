package main

import (
	"errors"
	"math"
	"testing"
)

func TestScenarioPreview(t *testing.T) {
	input := scenarioRequest{Currency: "CAD", AnchorDate: "2026-03-07", Days: 7, Branches: []scenarioBranch{
		{ID: "baseline", Name: "Current plan"},
		{ID: "purchase", Name: "Buy equipment", Events: []scenarioEvent{
			{Date: "2026-03-08", Description: "Equipment", Direction: "expense", Amount: "120.00"},
			{Date: "2026-03-08", Description: "Refund", Direction: "income", Amount: "0.01"},
			{Date: "2026-03-14", Description: "Income", Direction: "income", Amount: "25.00"},
		}},
	}}
	anchor, deltas, err := input.deltas()
	if err != nil {
		t.Fatal(err)
	}
	preview, err := input.preview(anchor, deltas, 10000, 17)
	if err != nil {
		t.Fatal(err)
	}
	if preview.WalletVersion != 17 || preview.CalculationVersion != "cash-scenario-v1" ||
		preview.Currency != "CAD" || preview.OpeningBalance != "100.00" {
		t.Fatal("unexpected preview metadata", preview)
	}
	baseline, purchase := preview.Branches[0], preview.Branches[1]
	if baseline.FirstShortfall != "" || baseline.LowestBalance != "100.00" || baseline.EndingBalance != "100.00" {
		t.Fatal("a competing branch changed the baseline", baseline)
	}
	if purchase.FirstShortfall != "2026-03-08" || purchase.LowestBalance != "-19.99" ||
		purchase.EndingBalance != "5.01" || len(purchase.Points) != 7 {
		t.Fatal("incorrect estimated branch outcome", purchase)
	}
	if first, last := purchase.Points[0], purchase.Points[6]; first.Change != "-119.99" ||
		first.Date != "2026-03-08" || last.Change != "25.00" || last.Date != "2026-03-14" {
		t.Fatal("invalid forecast dates or daily cash movements", first, last)
	}

	if _, err := input.preview(anchor, deltas, math.MinInt64, 17); !errors.Is(err, errScenarioOverflow) {
		t.Fatalf("forecast underflow was not rejected: %v", err)
	}
	deltas[1][0] = 1
	if _, err := input.preview(anchor, deltas, math.MaxInt64, 17); !errors.Is(err, errScenarioOverflow) {
		t.Fatalf("forecast overflow was not rejected: %v", err)
	}
}

func TestScenarioBoundaries(t *testing.T) {
	for name, adjust := range map[string]func(*scenarioRequest){
		"unrecognized currency": func(in *scenarioRequest) { in.Currency = "JPY" },
		"invalid calendar date": func(in *scenarioRequest) { in.AnchorDate = "2026-02-29" },
		"out-of-range horizon":  func(in *scenarioRequest) { in.AnchorDate = "9999-12-26" },
		"non-ISO format":        func(in *scenarioRequest) { in.AnchorDate = "2026-1-1" },
		"too short":             func(in *scenarioRequest) { in.Days = 6 },
		"too long":              func(in *scenarioRequest) { in.Days = 91 },
		"missing branches":      func(in *scenarioRequest) { in.Branches = nil },
		"too many branches":     func(in *scenarioRequest) { in.Branches = make([]scenarioBranch, 5) },
		"duplicate IDs":         func(in *scenarioRequest) { in.Branches = append(in.Branches, in.Branches[0]) },
		"too many events":       func(in *scenarioRequest) { in.Branches[0].Events = make([]scenarioEvent, 51) },
		"same day as anchor":    func(in *scenarioRequest) { in.Branches[0].Events[0].Date = "2026-01-01" },
		"after horizon":         func(in *scenarioRequest) { in.Branches[0].Events[0].Date = "2026-01-09" },
		"sub-cent amount":       func(in *scenarioRequest) { in.Branches[0].Events[0].Amount = "1.001" },
		"negative amount":       func(in *scenarioRequest) { in.Branches[0].Events[0].Amount = "-1.00" },
		"unknown direction":     func(in *scenarioRequest) { in.Branches[0].Events[0].Direction = "transfer" },
	} {
		t.Run(name, func(t *testing.T) {
			input := scenarioRequest{Currency: "CAD", AnchorDate: "2026-01-01", Days: 7, Branches: []scenarioBranch{
				{ID: "base", Name: "Base", Events: []scenarioEvent{
					{Date: "2026-01-08", Description: "Pay", Direction: "income", Amount: "2.00"},
				}},
			}}
			adjust(&input)
			if _, _, err := input.deltas(); err == nil {
				t.Fatal("accepted out-of-range scenario")
			}
		})
	}
}
