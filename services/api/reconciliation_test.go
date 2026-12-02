package main

import (
	"errors"
	"math"
	"testing"
)

func TestReconciliationDifference(t *testing.T) {
	for _, fixture := range []struct {
		statement, ledger, difference int64
	}{
		{8000, 7990, 10},
		{-1000, -980, -20},
		{-20, -20, 0},
		{0, 0, 0},
		{-1, math.MinInt64, math.MaxInt64},
		{-1, math.MaxInt64, math.MinInt64},
	} {
		got, err := reconciliationDifference(fixture.statement, fixture.ledger)
		if err != nil || got != fixture.difference {
			t.Errorf("difference(%d, %d) = %d, %v; want %d", fixture.statement, fixture.ledger, got, err, fixture.difference)
		}
	}
	for _, fixture := range [][2]int64{{0, math.MinInt64}, {math.MinInt64, 1}, {math.MaxInt64, -1}} {
		if _, err := reconciliationDifference(fixture[0], fixture[1]); !errors.Is(err, errReconciliationOverflow) {
			t.Errorf("difference(%d, %d) should overflow; got %v", fixture[0], fixture[1], err)
		}
	}
}
