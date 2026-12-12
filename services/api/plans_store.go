package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
)

// planError carries a validation message that depends on stored records.
type planError string

func (e planError) Error() string { return string(e) }

var planTables = map[string]string{"employment": "employments", "shift": "shifts", "obligation": "obligations", "earning": "earnings",
	"reconciliation": "paycheque_links", "statement": "pay_statements", "goal": "savings_goals", "scenario": "scenarios", "settings": "settings", "automation": "settings"}

func jsonText(value any) (string, error) {
	data, err := json.Marshal(value)
	return string(data), err
}

// employmentTerms is the stored document for terms that are lists or nested settings.
type employmentTerms struct {
	Rates           []rateChange   `json:"rates"`
	WeeklyHours     string         `json:"weeklyHours,omitempty"`
	PayDateRule     string         `json:"payDateRule"`
	Vacation        vacationTerms  `json:"vacation"`
	Holiday         holidayTerms   `json:"holiday"`
	FederalClaim    string         `json:"federalClaim,omitempty"`
	ProvincialClaim string         `json:"provincialClaim,omitempty"`
	Deductions      []payDeduction `json:"deductions"`
	YTD             *ytdSnapshot   `json:"ytd,omitempty"`
	StartDate       string         `json:"startDate,omitempty"`
	EndDate         string         `json:"endDate,omitempty"`
}

const validAt = "user_id = $1 and valid_from <= $2 and (valid_to is null or valid_to > $2)"

func postPlan(ctx context.Context, tx pgx.Tx, userID string, version int64, request mutation) error {
	switch request.Kind {
	case "employment":
		e := request.Employment
		if err := requireCashAccount(ctx, tx, userID, e.AccountID, "CAD"); err != nil {
			return err
		}
		terms, err := json.Marshal(employmentTerms{Rates: e.Rates, WeeklyHours: e.WeeklyHours, PayDateRule: e.PayDateRule,
			Vacation: e.Vacation, Holiday: e.Holiday, FederalClaim: e.FederalClaim, ProvincialClaim: e.ProvincialClaim,
			Deductions: e.Deductions, YTD: e.YTD, StartDate: e.StartDate, EndDate: e.EndDate})
		if err != nil {
			return err
		}
		return replaceCurrent(ctx, tx, userID, version, "employment", e.ID, `
			insert into barya.employments (user_id, id, valid_from, name, account_id, pay_type, terms, frequency,
				period_end, pay_delay_days, province, timezone)
			values ($1, $2, $3, $4, $5, $6, $7::text::jsonb, $8, $9::text::date, $10, $11, $12)`,
			userID, e.ID, version, e.Name, e.AccountID, e.PayType, string(terms), e.Frequency, e.PeriodEnd, e.PayDelayDays,
			e.Province, e.Timezone)
	case "reconciliation":
		return postLink(ctx, tx, userID, version, request.Reconciliation)
	case "statement":
		return postStatement(ctx, tx, userID, version, request.Statement)
	case "goal":
		g := request.Goal
		var count int
		if err := tx.QueryRow(ctx, `select count(*) from barya.savings_goals where user_id=$1 and valid_to is null and id <> $2`, userID, g.ID).Scan(&count); err != nil {
			return err
		}
		if count >= 25 {
			return planError("save up to 25 goals")
		}
		definition, err := jsonText(g)
		if err != nil {
			return err
		}
		return replaceCurrent(ctx, tx, userID, version, "goal", g.ID, `insert into barya.savings_goals (user_id,id,valid_from,definition) values ($1,$2,$3,$4::text::jsonb)`, userID, g.ID, version, definition)
	case "scenario":
		return postScenario(ctx, tx, userID, version, request.Scenario)
	case "alert":
		return postSetting(ctx, tx, userID, version, "alert", request.Alert.ID, request.Alert)
	case "automation":
		return postSetting(ctx, tx, userID, version, "automation", request.Automation.ID, request.Automation)
	case "preferences":
		return postSetting(ctx, tx, userID, version, "preferences", preferencesID, request.Preferences)
	case "earning":
		x := request.Earning
		var current bool
		if err := tx.QueryRow(ctx, `select exists (select 1 from barya.employments
			where user_id = $1 and id = $2 and valid_to is null)`, userID, x.EmploymentID).Scan(&current); err != nil {
			return err
		}
		if !current {
			return errNotFound
		}
		amount, _ := moneyMinor(x.Amount)
		return replaceCurrent(ctx, tx, userID, version, "earning", x.ID, `
			insert into barya.earnings (user_id, id, valid_from, employment_id, pay_date, kind, amount_minor, description)
			values ($1, $2, $3, $4, $5::text::date, $6, $7, $8)`,
			userID, x.ID, version, x.EmploymentID, x.PayDate, x.Kind, amount, x.Description)
	case "shift":
		for _, s := range request.Shifts {
			var current bool
			if err := tx.QueryRow(ctx, `select exists (select 1 from barya.employments
				where user_id = $1 and id = $2 and valid_to is null)`, userID, s.EmploymentID).Scan(&current); err != nil {
				return err
			}
			if !current {
				return errNotFound
			}
			var uid *string
			if s.SourceUID != "" {
				uid = &s.SourceUID
			}
			// Re-importing an unchanged calendar event keeps the existing version.
			var unchanged bool
			if err := tx.QueryRow(ctx, `select exists (select 1 from barya.shifts where user_id = $1 and id = $2
				and valid_to is null and employment_id = $3 and work_date = $4::text::date and starts_at = $5::text::time
				and ends_at = $6::text::time and break_minutes = $7 and source = $8 and source_uid is not distinct from $9)`,
				userID, s.ID, s.EmploymentID, s.Date, s.Start, s.End, s.BreakMinutes, s.Source, uid).Scan(&unchanged); err != nil {
				return err
			}
			if unchanged {
				continue
			}
			if err := replaceCurrent(ctx, tx, userID, version, "shift", s.ID, `
				insert into barya.shifts (user_id, id, valid_from, employment_id, work_date, starts_at, ends_at,
					break_minutes, source, source_uid)
				values ($1, $2, $3, $4, $5::text::date, $6::text::time, $7::text::time, $8, $9, $10)`,
				userID, s.ID, version, s.EmploymentID, s.Date, s.Start, s.End, s.BreakMinutes, s.Source, uid); err != nil {
				return err
			}
		}
		return nil
	case "obligation":
		o := request.Obligation
		var currency string
		if err := tx.QueryRow(ctx, `select currency from barya.accounts where user_id = $1 and id = $2`, userID, o.AccountID).Scan(&currency); err != nil {
			if errors.Is(err, pgx.ErrNoRows) {
				return errNotFound
			}
			return err
		}
		// Forecasts follow cash; card-paid bills reach cash when the card is paid.
		if err := requireCashAccount(ctx, tx, userID, o.AccountID, currency); err != nil {
			if errors.Is(err, errNotFound) {
				return planError("pay bills from a cash, chequing or savings account")
			}
			return err
		}
		amount, _ := moneyMinor(o.Amount)
		var ends *string
		if o.EndsOn != "" {
			ends = &o.EndsOn
		}
		return replaceCurrent(ctx, tx, userID, version, "obligation", o.ID, `
			insert into barya.obligations (user_id, id, valid_from, name, account_id, amount_minor, cadence, first_due, ends_on)
			values ($1, $2, $3, $4, $5, $6, $7, $8::text::date, $9::text::date)`,
			userID, o.ID, version, o.Name, o.AccountID, amount, o.Cadence, o.FirstDue, ends)
	default:
		// Retiring an automation may only close automation settings, never runs or preferences.
		scope := ""
		if request.Retire.Kind == "automation" {
			scope = " and kind = 'automation'"
		}
		tag, err := tx.Exec(ctx, fmt.Sprintf(`update barya.%s set valid_to = $3
			where user_id = $1 and id = $2 and valid_to is null%s`, planTables[request.Retire.Kind], scope),
			userID, request.Retire.ID, version)
		if err == nil && tag.RowsAffected() == 0 {
			return errNotFound
		}
		return err
	}
}

func requireCashAccount(ctx context.Context, tx pgx.Tx, userID, accountID, currency string) error {
	var found string
	err := tx.QueryRow(ctx, `select currency from barya.accounts where user_id = $1 and id = $2
		and kind in ('cash', 'chequing', 'savings')`, userID, accountID).Scan(&found)
	if errors.Is(err, pgx.ErrNoRows) {
		return errNotFound
	}
	if err == nil && found != currency {
		return planError("paycheques must be deposited into a CAD cash, chequing or savings account")
	}
	return err
}

func replaceCurrent(ctx context.Context, tx pgx.Tx, userID string, version int64, kind, id, insert string, args ...any) error {
	if _, err := tx.Exec(ctx, fmt.Sprintf(`update barya.%s set valid_to = $3
		where user_id = $1 and id = $2 and valid_to is null`, planTables[kind]), userID, id, version); err != nil {
		return err
	}
	_, err := tx.Exec(ctx, insert, args...)
	return err
}

// readPlans returns the plan records in effect at a wallet version.
func readPlans(ctx context.Context, tx pgx.Tx, userID string, version int64) (plans, error) {
	result := plans{Employments: []employment{}, Shifts: []shift{}, Obligations: []obligation{}, Earnings: []earning{},
		Links: []paychequeLink{}, Statements: []payStatement{}, Scenarios: []savedScenario{}}
	rows, err := tx.Query(ctx, `
		select id::text, name, account_id::text, pay_type, terms::text, frequency,
			to_char(period_end, 'YYYY-MM-DD'), pay_delay_days, province, timezone
		from barya.employments where `+validAt+` order by valid_from, id`, userID, version)
	if err != nil {
		return plans{}, err
	}
	if result.Employments, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (employment, error) {
		var e employment
		var terms string
		if err := row.Scan(&e.ID, &e.Name, &e.AccountID, &e.PayType, &terms, &e.Frequency, &e.PeriodEnd,
			&e.PayDelayDays, &e.Province, &e.Timezone); err != nil {
			return e, err
		}
		var t employmentTerms
		if err := json.Unmarshal([]byte(terms), &t); err != nil {
			return e, err
		}
		e.Rates, e.WeeklyHours, e.PayDateRule, e.Vacation, e.Holiday = t.Rates, t.WeeklyHours, t.PayDateRule, t.Vacation, t.Holiday
		e.FederalClaim, e.ProvincialClaim, e.Deductions, e.YTD = t.FederalClaim, t.ProvincialClaim, t.Deductions, t.YTD
		e.StartDate, e.EndDate = t.StartDate, t.EndDate
		return e, nil
	}); err != nil {
		return plans{}, err
	}
	// shortcut: every current shift is returned, bound the window if schedules grow past a few thousand rows.
	rows, err = tx.Query(ctx, `
		select id::text, employment_id::text, to_char(work_date, 'YYYY-MM-DD'), to_char(starts_at, 'HH24:MI'),
			to_char(ends_at, 'HH24:MI'), break_minutes, source, coalesce(source_uid, '')
		from barya.shifts where `+validAt+` order by work_date, starts_at, id`, userID, version)
	if err != nil {
		return plans{}, err
	}
	if result.Shifts, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (shift, error) {
		var s shift
		err := row.Scan(&s.ID, &s.EmploymentID, &s.Date, &s.Start, &s.End, &s.BreakMinutes, &s.Source, &s.SourceUID)
		return s, err
	}); err != nil {
		return plans{}, err
	}
	rows, err = tx.Query(ctx, `
		select id::text, name, account_id::text, (amount_minor * 0.01)::text, cadence,
			to_char(first_due, 'YYYY-MM-DD'), coalesce(to_char(ends_on, 'YYYY-MM-DD'), '')
		from barya.obligations where `+validAt+` order by first_due, id`, userID, version)
	if err != nil {
		return plans{}, err
	}
	result.Obligations, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (obligation, error) {
		var o obligation
		err := row.Scan(&o.ID, &o.Name, &o.AccountID, &o.Amount, &o.Cadence, &o.FirstDue, &o.EndsOn)
		return o, err
	})
	if err != nil {
		return plans{}, err
	}
	rows, err = tx.Query(ctx, `
		select id::text, employment_id::text, to_char(pay_date, 'YYYY-MM-DD'), kind, (amount_minor * 0.01)::text, description
		from barya.earnings where `+validAt+` order by pay_date, id`, userID, version)
	if err != nil {
		return plans{}, err
	}
	result.Earnings, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (earning, error) {
		var x earning
		err := row.Scan(&x.ID, &x.EmploymentID, &x.PayDate, &x.Kind, &x.Amount, &x.Description)
		return x, err
	})
	if err != nil {
		return plans{}, err
	}
	rows, err = tx.Query(ctx, `
		select id::text, employment_id::text, to_char(period_end, 'YYYY-MM-DD'), decision, entry_ids::text[]
		from barya.paycheque_links l where `+validAt+`
			-- A match whose deposit was later reversed no longer pays the paycheque.
			and not (decision = 'matched' and exists (select 1 from barya.journal r join barya.mutations rm using (user_id, id)
				where r.user_id = l.user_id and r.reversal_of = any(l.entry_ids) and rm.version <= $2))
		order by period_end, id`, userID, version)
	if err != nil {
		return plans{}, err
	}
	if result.Links, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (paychequeLink, error) {
		var l paychequeLink
		err := row.Scan(&l.ID, &l.EmploymentID, &l.PeriodEnd, &l.Decision, &l.EntryIDs)
		return l, err
	}); err != nil {
		return plans{}, err
	}
	rows, err = tx.Query(ctx, `select figures::text from barya.pay_statements where `+validAt+` order by pay_date, id`, userID, version)
	if err != nil {
		return plans{}, err
	}
	result.Statements, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (payStatement, error) {
		var text string
		var p payStatement
		if err := row.Scan(&text); err != nil {
			return p, err
		}
		return p, json.Unmarshal([]byte(text), &p)
	})
	if err != nil {
		return plans{}, err
	}
	rows, err = tx.Query(ctx, `select definition from barya.savings_goals where `+validAt+` order by id`, userID, version)
	if err != nil {
		return plans{}, err
	}
	result.Goals, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (savingsGoal, error) {
		var g savingsGoal
		err := row.Scan(&g)
		return g, err
	})
	if err != nil {
		return plans{}, err
	}
	rows, err = tx.Query(ctx, `select definition::text from barya.scenarios where `+validAt+` order by valid_from, id`, userID, version)
	if err != nil {
		return plans{}, err
	}
	result.Scenarios, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (savedScenario, error) {
		var text string
		var s savedScenario
		if err := row.Scan(&text); err != nil {
			return s, err
		}
		return s, json.Unmarshal([]byte(text), &s)
	})
	if err != nil {
		return plans{}, err
	}
	return result, nil
}
