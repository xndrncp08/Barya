package main

import (
	"testing"
)

func TestMoneyMinor(t *testing.T) {
	for _, fixture := range []struct {
		input string
		minor int64
		wire  string
	}{
		{"0", 0, "0.00"},
		{"000.10", 10, "0.10"},
		{"-0.01", -1, "-0.01"},
		{"0.2", 20, "0.20"},
		{"-999999999999.99", -99999999999999, "-999999999999.99"},
	} {
		got, err := moneyMinor(fixture.input)
		if err != nil || got != fixture.minor || wireMoney(got) != fixture.wire {
			t.Errorf("moneyMinor(%q) = %d, %v and wireMoney = %q", fixture.input, got, err, wireMoney(got))
		}
	}
	for _, input := range []string{"", "1,000.01", "1e3", "0.001", "9999999999999", "NaN", "0.", ".1", "+1", "١.٢"} {
		if _, err := moneyMinor(input); err == nil {
			t.Errorf("moneyMinor(%q) accepted unsupported precision or syntax", input)
		}
	}
}

func FuzzMoneyRoundTrip(f *testing.F) {
	for _, seed := range []int64{-99999999999999, -119, -1, 0, 1, 119, 99999999999999} {
		f.Add(seed)
	}
	f.Fuzz(func(t *testing.T, value int64) {
		value %= 100000000000000
		parsed, err := moneyMinor(wireMoney(value))
		if err != nil || parsed != value {
			t.Fatalf("round trip %d => %d (%v)", value, parsed, err)
		}
	})
}

func TestCivilDates(t *testing.T) {
	initial := int64(0)
	input := mutation{ID: testID(1), ExpectedVersion: &initial, Kind: "account", Currency: "CAD",
		Name: "Chequing", AccountKind: "chequing", Amount: "1.00"}
	for _, date := range []string{"", "2025-02-29", "2026-03-08T02:30:00", "0000-01-01", "2026-3-8"} {
		input.Date = date
		if _, err := input.validate(); err == nil {
			t.Errorf("accepted invalid opening date %q", date)
		}
	}
	for _, date := range []string{"2024-02-29", "2026-03-08", "2026-11-01"} {
		input.Date = date
		if _, err := input.validate(); err != nil {
			t.Errorf("civil date %q rejected: %v", date, err)
		}
	}
}
