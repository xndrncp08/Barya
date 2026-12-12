package main

import (
	"fmt"
	"strconv"
)

// Inputs are dependencies of this evaluation, not correlations between wallet records.
type gravityNode struct {
	ID     string   `json:"id"`
	Value  string   `json:"value"`
	Detail string   `json:"detail"`
	Inputs []string `json:"inputs"`
}

func gravity(in forecastInputs, f forecastResult, m branchMetrics, goals []goalProjection, linked bool) []gravityNode {
	nodes := make([]gravityNode, 0, 10)
	add := func(id, value, detail string, inputs ...string) {
		nodes = append(nodes, gravityNode{id, value, detail, append([]string{}, inputs...)})
	}
	hourly := make(map[string]bool)
	for _, job := range in.plans.Employments {
		hourly[job.ID] = job.PayType == "hourly"
	}
	var shifts int
	var largestIn, largestOut *forecastEvent
	for i := range f.Events {
		event := &f.Events[i]
		if event.minor > 0 {
			if event.Paycheck != nil && hourly[event.SourceID] {
				shifts += event.Paycheck.ShiftCount
			}
			if largestIn == nil || event.minor > largestIn.minor {
				largestIn = event
			}
		} else if event.minor < 0 && (largestOut == nil || event.minor < largestOut.minor) {
			largestOut = event
		}
	}
	largest := func(e *forecastEvent) string {
		if e == nil {
			return " None in this period."
		}
		return fmt.Sprintf(" Largest: %s (%s), %s %s on %s.", e.Description, e.Basis, f.Currency, e.Amount, e.Date)
	}
	var income, worth, savings []string
	cash := []string{"Accounts"}
	if shifts > 0 {
		income = append(income, "Shifts")
	}
	if largestIn != nil {
		cash = append(cash, "Income")
	}
	if largestOut != nil {
		cash = append(cash, "Expenses")
	}
	add("Shifts", strconv.Itoa(shifts), "Shifts counted in estimated hourly paycheques. Salary and reconciled deposits are excluded.")
	add("Income", m.Income, "All cash inflows, including estimated net pay and scheduled deposits."+largest(largestIn), income...)
	add("Accounts", f.OpeningBalance, "Confirmed cash, chequing and savings balances on "+f.AnchorDate+". Transfers between these accounts cancel out.")
	add("Expenses", m.Outflow, "All cash outflows, including planned bills and scheduled payments."+largest(largestOut))
	low := f.AnchorDate
	for _, point := range f.Points {
		if f.OpeningBalance == m.LowestBalance {
			break
		}
		if point.Balance == m.LowestBalance {
			low = point.Date
			break
		}
	}
	add("Forecast", m.EndingBalance, fmt.Sprintf("Opening cash plus income less outflows. Lowest cash: %s %s on %s. Days below zero: %d.", f.Currency, m.LowestBalance, low, m.ShortfallDays), cash...)
	add("Credit", wireMoney(in.credit), "Confirmed credit card balances at the start. A negative balance reduces net worth.")
	add("Loans", m.Debt, "Hypothetical loan principal still owed at the end. Payments due in this period are already in expenses.")
	worth = append(worth, "Forecast")
	if in.credit != 0 {
		worth = append(worth, "Credit")
	}
	if m.Debt != "0.00" {
		worth = append(worth, "Loans")
	}
	add("Net worth", m.NetWorth, "Ending cash plus opening card balances less outstanding scenario loans. Virtual savings stay in cash.", worth...)
	var projected, funded int64
	for _, goal := range goals {
		projected += must(moneyMinor(goal.Projected))
		funded += must(moneyMinor(goal.Funded))
	}
	detail := "No CAD goals in this projection."
	if len(goals) > 0 {
		savings = append(savings, "Forecast")
		detail = "Projected virtual savings. Cash lows and higher priorities limit funding. No money moves."
	}
	source := "No linked Autopilot envelope in this projection."
	if linked {
		savings = append(savings, "Autopilot")
		source = "Virtual funding from linked envelopes after cash limits and priority. Only successful allocations count."
	}
	add("Autopilot", wireMoney(funded), source)
	add("Goals", wireMoney(projected), detail, savings...)
	return nodes
}
