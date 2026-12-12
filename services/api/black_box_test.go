package main

import (
	"strings"
	"testing"
)

func TestBlackBoxTimingRiskAndHypothetical(t *testing.T) {
	snapshot := func(version int64, due string) replayFrame {
		in := forecastInputs{opening: 1000, cashCurrency: map[string]string{"cash": "CAD"},
			posted: []forecastEvent{{Kind: "scheduled", Basis: "confirmed", key: "entry:income", Date: "2026-12-15", minor: 1200}},
			plans:  plans{Obligations: []obligation{{ID: "phone", Name: "Phone", Amount: "12.34", FirstDue: due, EndsOn: due, AccountID: "cash", Cadence: "monthly"}}}}
		f, err := projectForecast(in, forecastRequest{Currency: "CAD", AnchorDate: "2026-12-12", Days: 90}, version, nil)
		if err != nil {
			t.Fatal(err)
		}
		return frame(projectionBase{inputs: in, forecast: f})
	}
	before, after := snapshot(4, "2026-12-16"), snapshot(5, "2026-12-13")
	e, err := explainRevision(before, after, forecastCause{Version: 5, Kind: "obligation"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	risk := e.Impacts[len(e.Impacts)-1]
	if strings.Join(e.Path, "/") != "Expenses/Forecast" || e.Forecast.Change != "0.00" || risk.After != "-2.34" || risk.Change != "-12.00" || !strings.Contains(risk.Detail, "0 → 2") || len(e.Records) != 2 {
		t.Fatal(e)
	}
	scenario, err := explainRevision(after, after, forecastCause{Version: 6, Kind: "scenario"}, nil)
	if err != nil || scenario.Basis != "hypothetical" || scenario.Forecast.Change != "0.00" {
		t.Fatal(scenario, err)
	}
}
