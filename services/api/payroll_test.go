package main

import (
	"math/big"
	"testing"
	"time"
)

func TestPayrollConstantsReconcile(t *testing.T) {
	for year, rules := range albertaRules {
		for name, table := range map[string][]taxBracket{"federal": rules.federal, "provincial": rules.provincial} {
			for i := 1; i < len(table); i++ {
				// K(i) = K(i-1) + threshold(i) × (R(i) − R(i-1)), published rounded to whole dollars.
				want := new(big.Rat).Add(table[i-1].constant, mul(table[i].threshold, sub(table[i].rate, table[i-1].rate)))
				if diff := sub(want, table[i].constant); diff.Abs(diff).Cmp(big.NewRat(1, 1)) >= 0 {
					t.Errorf("%d %s bracket %d constant %s, derived %s", year, name, i, table[i].constant.FloatString(2), want.FloatString(2))
				}
			}
		}
		if got := mul(sub(rules.ympe, rules.cppExemption), rules.cppRate); got.Cmp(rules.cppMax) != 0 {
			t.Errorf("%d CPP maximum %s, derived %s", year, rules.cppMax.FloatString(2), got.FloatString(2))
		}
	}
}

func TestAlbertaBiweeklyEstimate(t *testing.T) {
	rules, ok := rulesFor("AB", time.Date(2026, 12, 11, 0, 0, 0, 0, time.UTC))
	if !ok || rules.version != "ca-ab-2026-01" {
		t.Fatal("2026 Alberta rules should apply to a 2026 pay date")
	}
	// Derived step by step from the 122nd edition formulas for $2,000.00 biweekly with no year-to-date amounts:
	// C = 0.0595 × (2000 − 3500/26) = 110.99; EI = 32.60; A = 26 × (2000 − 110.99 × 0.01/0.0595) = 51,515.00;
	// T3 = 0.14A − 0.14(16,452 + 3,248.35 + 1,501) = 4,243.91; T4 = 0.08A − 0.08(22,769 + 3,248.35) = 2,039.81.
	got := rules.estimate(200000, 26, payrollYTD{})
	want := deductions{CPP: 11099, CPP2: 0, EI: 3260, FederalTax: 16323, ProvincialTax: 7845}
	if got != want {
		t.Fatalf("estimate %+v, want %+v", got, want)
	}
	if net := 200000 - got.total(); net != 161473 {
		t.Fatalf("net %d", net)
	}
}

func TestContributionCapsAndSecondCPP(t *testing.T) {
	rules := albertaRules[2026]
	// Already past the YMPE: base CPP and EI room exhausted, CPP2 applies on the whole period.
	got := rules.estimate(400000, 26, payrollYTD{pensionable: 7_500_000, cpp: 423045, ei: 112307})
	if got.CPP != 0 || got.EI != 0 || got.CPP2 != 16000 {
		t.Fatalf("capped estimate %+v", got)
	}
	// Crossing the YMPE inside a period: CPP2 only on the portion above it.
	got = rules.estimate(400000, 26, payrollYTD{pensionable: 7_300_000})
	if got.CPP2 != 9600 {
		t.Fatalf("partial CPP2 %d", got.CPP2)
	}
	if empty := rules.estimate(0, 26, payrollYTD{}); empty != (deductions{}) {
		t.Fatalf("zero pay produced deductions %+v", empty)
	}
	if _, ok := rulesFor("AB", time.Date(2028, 1, 7, 0, 0, 0, 0, time.UTC)); ok {
		t.Fatal("unpublished years must not silently reuse other rules")
	}
	if _, ok := rulesFor("BC", time.Date(2026, 1, 7, 0, 0, 0, 0, time.UTC)); ok {
		t.Fatal("unsupported provinces must not receive Alberta rules")
	}
}
