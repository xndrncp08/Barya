package main

import (
	"context"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
)

// planError carries a validation message that depends on stored records.
type planError string

func (e planError) Error() string { return string(e) }

var planTables = map[string]string{"employment": "employments", "shift": "shifts", "obligation": "obligations"}

const validAt = "user_id = $1 and valid_from <= $2 and (valid_to is null or valid_to > $2)"

func postPlan(ctx context.Context, tx pgx.Tx, userID string, version int64, request mutation) error {
	switch request.Kind {
	case "employment":
		e := request.Employment
		if err := requireCashAccount(ctx, tx, userID, e.AccountID, "CAD"); err != nil {
			return err
		}
		rate, _ := moneyMinor(e.HourlyRate)
		return replaceCurrent(ctx, tx, userID, version, "employment", e.ID, `
			insert into barya.employments (user_id, id, valid_from, name, account_id, hourly_rate_minor, frequency,
				period_end, pay_delay_days, vacation_pay_percent, province, timezone)
			values ($1, $2, $3, $4, $5, $6, $7, $8::text::date, $9, $10::text::numeric, $11, $12)`,
			userID, e.ID, version, e.Name, e.AccountID, rate, e.Frequency, e.PeriodEnd, e.PayDelayDays,
			e.VacationPayPercent, e.Province, e.Timezone)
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
		tag, err := tx.Exec(ctx, fmt.Sprintf(`update barya.%s set valid_to = $3
			where user_id = $1 and id = $2 and valid_to is null`, planTables[request.Retire.Kind]),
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
	result := plans{Employments: []employment{}, Shifts: []shift{}, Obligations: []obligation{}}
	rows, err := tx.Query(ctx, `
		select id::text, name, account_id::text, (hourly_rate_minor * 0.01)::text, frequency,
			to_char(period_end, 'YYYY-MM-DD'), pay_delay_days, vacation_pay_percent::text, province, timezone
		from barya.employments where `+validAt+` order by valid_from, id`, userID, version)
	if err != nil {
		return plans{}, err
	}
	if result.Employments, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (employment, error) {
		var e employment
		err := row.Scan(&e.ID, &e.Name, &e.AccountID, &e.HourlyRate, &e.Frequency, &e.PeriodEnd,
			&e.PayDelayDays, &e.VacationPayPercent, &e.Province, &e.Timezone)
		return e, err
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
	return result, nil
}
