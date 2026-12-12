package main

import (
	"cmp"
	"errors"
	"math"
	"slices"
	"strings"
)

const goalsVersion = "savings-goals-v1"

const maxGoalMinor = 10_000_000_000

type savingsGoal struct {
	StartDate string `json:"startDate"`
	ID        string `json:"id"`
	Name      string `json:"name"`
	Target    string `json:"target"`
	Deadline  string `json:"deadline"`
	Priority  int    `json:"priority"`
	Strategy  string `json:"strategy"`
	Amount    string `json:"amount,omitempty"`
	Percent   int    `json:"percent,omitempty"`
	Envelope  string `json:"envelope,omitempty"`
}

func (g *savingsGoal) validate() error {
	g.ID, g.Name, g.Envelope = strings.ToLower(g.ID), strings.TrimSpace(g.Name), strings.TrimSpace(g.Envelope)
	if !uuidPattern.MatchString(g.ID) || !safeLabel(g.Name, 80) || (g.Envelope != "" && !safeLabel(g.Envelope, 60)) {
		return errors.New("choose a goal name and valid envelope")
	}
	if _, err := civilDate(g.StartDate); err != nil {
		return errors.New("choose a valid funding start date")
	}
	if _, err := civilDate(g.Deadline); err != nil || g.Deadline < g.StartDate || g.Priority < 1 || g.Priority > 5 {
		return errors.New("choose a deadline and a priority from 1 to 5")
	}
	target, ok := amountWithin(g.Target, 1, maxGoalMinor)
	if !ok {
		return errors.New("choose a positive target up to $100,000,000")
	}
	g.Target = wireMoney(target)
	switch g.Strategy {
	case "weekly":
		amount, ok := amountWithin(g.Amount, 1, maxGoalMinor)
		if !ok || g.Percent != 0 {
			return errors.New("choose a positive weekly contribution up to $100,000,000")
		}
		g.Amount = wireMoney(amount)
	case "payday":
		if g.Percent < 1 || g.Percent > 100 || g.Amount != "" {
			return errors.New("choose a share from 1% to 100% of estimated net pay")
		}
	default:
		return errors.New("choose weekly funding or a share of paycheques")
	}
	return nil
}

type goalPoint struct {
	Date   string `json:"date"`
	Amount string `json:"amount"`
}

type goalProjection struct {
	ID             string      `json:"id"`
	Name           string      `json:"name"`
	Target         string      `json:"target"`
	Deadline       string      `json:"deadline"`
	Funded         string      `json:"funded"`
	Projected      string      `json:"projected"`
	Completion     string      `json:"completion,omitempty"`
	RequiredWeekly *string     `json:"requiredWeekly,omitempty"`
	Shortfall      *string     `json:"shortfall,omitempty"`
	Explanation    string      `json:"explanation"`
	Points         []goalPoint `json:"points"`
}

func projectGoals(f forecastResult, goals []savingsGoal, envelopes map[string]int64) []goalProjection {
	goals = slices.Clone(goals)
	slices.SortFunc(goals, func(a, b savingsGoal) int {
		return cmp.Or(cmp.Compare(a.Priority, b.Priority), cmp.Compare(a.Deadline, b.Deadline), cmp.Compare(a.ID, b.ID))
	})
	available := make([]int64, len(f.Points)+1)
	available[0] = f.opening
	for i, p := range f.Points {
		available[i+1] = p.minor
	}
	dates := []string{f.AnchorDate}
	for _, p := range f.Points {
		dates = append(dates, p.Date)
	}
	pay := map[string]int64{}
	for _, e := range f.Events {
		if e.Kind == "paycheck" && e.minor > 0 {
			pay[e.Date] += min(e.minor, math.MaxInt64-pay[e.Date])
		}
	}
	pools := make(map[string]int64, len(envelopes))
	for name, amount := range envelopes {
		pools[name] = amount
	}
	results := make([]goalProjection, 0, len(goals))
	reserved := make([]int64, len(dates))
	room := make([]int64, len(dates))
	for _, goal := range goals {
		// Subtract higher-priority allocations before protecting the lowest future cash day.
		for i := len(available) - 1; i >= 0; i-- {
			room[i] = max(0, max(0, available[i])-reserved[i])
			if i+1 < len(available) {
				room[i] = min(room[i], room[i+1])
			}
		}
		result := goalProjection{ID: goal.ID, Name: goal.Name, Target: goal.Target, Deadline: goal.Deadline}
		result.Points = make([]goalPoint, 0, len(dates))
		var saved, deadline int64
		var blocked, eligible bool
		target, _ := moneyMinor(goal.Target)
		for day, date := range dates {
			offset := dayCount(civil(goal.StartDate), civil(date))
			weekly := day > 0 && goal.Strategy == "weekly" && offset > 0 && offset%7 == 0
			payday := day > 0 && goal.Strategy == "payday" && offset >= 0 && pay[date] > 0
			var request int64
			switch {
			case day == 0 && goal.Envelope != "":
				request = max(0, pools[goal.Envelope])
			case weekly:
				request, _ = moneyMinor(goal.Amount)
			case payday:
				net, percent := pay[date], int64(goal.Percent)
				request = net/100*percent + net%100*percent/100
			}
			request = min(request, target-saved)
			allocated := min(request, max(0, room[day]-saved))
			saved += allocated
			reserved[day] += saved
			if day == 0 {
				result.Funded = wireMoney(saved)
				if goal.Envelope != "" {
					pools[goal.Envelope] -= allocated
				}
			}
			eligible = eligible || weekly || payday
			blocked = blocked || request > allocated
			if date <= goal.Deadline {
				deadline = saved
			}
			if result.Completion == "" && saved == target {
				result.Completion = date
			}
			result.Points = append(result.Points, goalPoint{date, wireMoney(saved)})
		}
		funded, _ := moneyMinor(result.Funded)
		days := dayCount(civil(goal.StartDate), civil(goal.Deadline))
		elapsed := max(0, dayCount(civil(goal.StartDate), civil(f.AnchorDate)))
		if days/7 > elapsed/7 {
			weeks := int64(days/7 - elapsed/7)
			rate := wireMoney((target - funded + weeks - 1) / weeks)
			result.RequiredWeekly = &rate
		}
		if goal.Deadline >= f.AnchorDate && goal.Deadline <= dates[len(dates)-1] {
			short := wireMoney(target - deadline)
			result.Shortfall = &short
		}
		result.Projected = wireMoney(saved)
		switch {
		case result.Completion != "" && result.Completion <= goal.Deadline:
			result.Explanation = "This strategy reaches the target by the deadline while leaving room for forecast bills."
		case goal.Deadline < f.AnchorDate:
			result.Explanation = "The deadline has passed. Choose a new date to check a revised plan."
		case blocked:
			result.Explanation = "Forecast bills, low cash days or higher-priority goals limit what you can set aside. An extra shift, a later deadline or fewer expenses may help."
		case !eligible && goal.Strategy == "payday":
			result.Explanation = "There are no estimated paycheques in this forecast. Add shifts or try weekly funding."
		case result.Completion == "":
			result.Explanation = "The strategy does not reach the target in this forecast. Try a larger contribution or compare a later deadline."
		default:
			result.Explanation = "The target is projected after the deadline. Compare a larger contribution or a later deadline."
		}
		results = append(results, result)
	}
	return results
}

// Only amounts a goal can use need to be retained. Cap before adding to keep large run histories exact.
func goalEnvelopeBalances(state autopilotState, goals []savingsGoal) map[string]int64 {
	needed := map[string]int64{}
	for _, goal := range goals {
		if goal.Envelope != "" {
			amount, _ := moneyMinor(goal.Target)
			needed[goal.Envelope] += amount
		}
	}
	funded := map[string]int64{}
	for _, run := range state.runs {
		if run.Status != "succeeded" {
			continue
		}
		for _, record := range run.Records {
			room := needed[record.Envelope] - funded[record.Envelope]
			if record.Kind != "allocation" || room <= 0 {
				continue
			}
			amount, _ := moneyMinor(record.Amount)
			funded[record.Envelope] += min(room, max(0, amount))
		}
	}
	return funded
}
