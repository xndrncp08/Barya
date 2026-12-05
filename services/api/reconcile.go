package main

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"net/http"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// paychequeLink is the user's decision about which posted deposits pay an estimated paycheque.
type paychequeLink struct {
	ID           string   `json:"id"`
	EmploymentID string   `json:"employmentId"`
	PeriodEnd    string   `json:"periodEnd"`
	Decision     string   `json:"decision"`
	EntryIDs     []string `json:"entryIds"`
}

func (l *paychequeLink) validate() error {
	l.ID, l.EmploymentID = strings.ToLower(l.ID), strings.ToLower(l.EmploymentID)
	if !uuidPattern.MatchString(l.ID) || !uuidPattern.MatchString(l.EmploymentID) || (l.Decision != "matched" && l.Decision != "rejected") ||
		len(l.EntryIDs) < 1 || len(l.EntryIDs) > 5 {
		return errors.New("choose a paycheque, one to five deposits and whether they match")
	}
	if _, err := civilDate(l.PeriodEnd); err != nil {
		return err
	}
	seen := map[string]bool{}
	for i, id := range l.EntryIDs {
		l.EntryIDs[i] = strings.ToLower(id)
		if !uuidPattern.MatchString(id) || seen[l.EntryIDs[i]] {
			return errors.New("list each deposit once")
		}
		seen[l.EntryIDs[i]] = true
	}
	slices.Sort(l.EntryIDs)
	return nil
}

// postLink enforces that a deposit pays at most one paycheque and a paycheque is matched at most once.
// The wallet row lock held by apply serializes these checks with every other write for the user.
func postLink(ctx context.Context, tx pgx.Tx, userID string, version int64, l *paychequeLink) error {
	var employer bool
	if err := tx.QueryRow(ctx, `select exists (select 1 from barya.employments where user_id = $1 and id = $2 and valid_to is null)`,
		userID, l.EmploymentID).Scan(&employer); err != nil {
		return err
	}
	if !employer {
		return errNotFound
	}
	var deposits int
	if err := tx.QueryRow(ctx, `select count(*) from barya.journal where user_id = $1 and id = any($2::uuid[]) and kind = 'income'
		and not exists (select 1 from barya.journal r where r.user_id = $1 and r.reversal_of = journal.id)`,
		userID, l.EntryIDs).Scan(&deposits); err != nil {
		return err
	}
	if deposits != len(l.EntryIDs) {
		return planError("choose income entries that have not been reversed")
	}
	if l.Decision == "matched" {
		var conflict string
		err := tx.QueryRow(ctx, `select case when employment_id = $3 and period_end = $4::text::date then 'paycheque' else 'deposit' end
			from barya.paycheque_links l where user_id = $1 and valid_to is null and decision = 'matched' and id <> $2
			and ((employment_id = $3 and period_end = $4::text::date) or entry_ids && $5::uuid[])
			and not exists (select 1 from barya.journal r where r.user_id = l.user_id and r.reversal_of = any(l.entry_ids)) limit 1`,
			userID, l.ID, l.EmploymentID, l.PeriodEnd, l.EntryIDs).Scan(&conflict)
		if err == nil {
			return planError(fmt.Sprintf("this %s is already reconciled; undo that match first", conflict))
		}
		if !errors.Is(err, pgx.ErrNoRows) {
			return err
		}
	}
	return replaceCurrent(ctx, tx, userID, version, "reconciliation", l.ID, `
		insert into barya.paycheque_links (user_id, id, valid_from, employment_id, period_end, decision, entry_ids)
		values ($1, $2, $3, $4, $5::text::date, $6, $7::uuid[])`,
		userID, l.ID, version, l.EmploymentID, l.PeriodEnd, l.Decision, l.EntryIDs)
}

type depositCandidate struct {
	EntryIDs   []string `json:"entryIds"`
	Actual     string   `json:"actual"`
	Difference string   `json:"difference"`
	DayOffset  int      `json:"dayOffset"`
	Score      int      `json:"score"`
	Confidence string   `json:"confidence"`
	Reasons    []string `json:"reasons"`
}

type paychequeReview struct {
	EmploymentID string             `json:"employmentId"`
	Employer     string             `json:"employer"`
	PeriodStart  string             `json:"periodStart"`
	PeriodEnd    string             `json:"periodEnd"`
	PayDate      string             `json:"payDate"`
	ExpectedNet  string             `json:"expectedNet"`
	Status       string             `json:"status"`
	Link         *reviewedLink      `json:"link,omitempty"`
	Statement    *statementCompare  `json:"statement,omitempty"`
	Candidates   []depositCandidate `json:"candidates"`
}

type reviewedLink struct {
	ID         string   `json:"id"`
	EntryIDs   []string `json:"entryIds"`
	Actual     string   `json:"actual"`
	Difference string   `json:"difference"`
}

type deposit struct {
	id, accountID, description string
	date                       time.Time
	amount                     int64
}

var nameToken = regexp.MustCompile(`[a-z0-9]{3,}`)

// scoreDeposits ranks single deposits and pairs (split or partial payments) against an expected net.
// Every point of the score has a stated reason; nothing above "possible" is accepted without the user.
func scoreDeposits(expected int64, payDate time.Time, employer, account string, deposits []deposit, rejected map[string]bool) []depositCandidate {
	tokens := nameToken.FindAllString(strings.ToLower(employer), -1)
	evaluate := func(group []deposit) (depositCandidate, bool) {
		var actual int64
		ids := make([]string, 0, len(group))
		offset, named, sameAccount := 0, false, true
		for _, d := range group {
			actual += d.amount
			ids = append(ids, d.id)
			offset = max(offset, abs(dayCount(payDate, d.date)))
			description := strings.ToLower(d.description)
			for _, token := range tokens {
				named = named || strings.Contains(description, token)
			}
			sameAccount = sameAccount && d.accountID == account
		}
		slices.Sort(ids)
		if rejected[strings.Join(ids, ",")] || expected <= 0 {
			return depositCandidate{}, false
		}
		difference := actual - expected
		// Differences are measured in basis points of the expected net.
		spread := abs64(difference) * 10000 / expected
		if spread > 2500 {
			return depositCandidate{}, false
		}
		c := depositCandidate{EntryIDs: ids, Actual: wireMoney(actual), Difference: wireMoney(difference), DayOffset: offset, Reasons: []string{}}
		c.Score = 100 - int(min(60, spread/50)) - 5*offset
		switch {
		case difference == 0:
			c.Reasons = append(c.Reasons, "Amount equals the estimated net pay")
		default:
			c.Reasons = append(c.Reasons, fmt.Sprintf("Amount differs from the estimate by %s (%d.%02d%%)", wireMoney(difference), spread/100, spread%100))
		}
		switch offset {
		case 0:
			c.Reasons = append(c.Reasons, "Posted on the expected pay date")
		case 1:
			c.Reasons = append(c.Reasons, "Posted 1 day from the expected pay date")
		default:
			c.Reasons = append(c.Reasons, fmt.Sprintf("Posted %d days from the expected pay date", offset))
		}
		if named {
			c.Score += 15
			c.Reasons = append(c.Reasons, "Description names the employer")
		}
		if sameAccount {
			c.Score += 10
			c.Reasons = append(c.Reasons, "Deposited to the employment's pay account")
		}
		if len(group) > 1 {
			c.Score -= 10
			c.Reasons = append(c.Reasons, "Split across two deposits")
		}
		c.Confidence = "possible"
		if spread <= 200 && offset <= 2 && (named || sameAccount) && len(group) == 1 {
			c.Confidence = "strong"
		}
		return c, true
	}
	var result []depositCandidate
	for i, d := range deposits {
		if c, ok := evaluate([]deposit{d}); ok {
			result = append(result, c)
		}
		for _, e := range deposits[i+1:] {
			if c, ok := evaluate([]deposit{d, e}); ok {
				result = append(result, c)
			}
		}
	}
	slices.SortStableFunc(result, func(a, b depositCandidate) int {
		return cmp.Or(cmp.Compare(b.Score, a.Score), cmp.Compare(strings.Join(a.EntryIDs, ","), strings.Join(b.EntryIDs, ",")))
	})
	if result == nil {
		return []depositCandidate{}
	}
	return result[:min(len(result), 5)]
}

func abs(v int) int {
	if v < 0 {
		return -v
	}
	return v
}

func abs64(v int64) int64 {
	if v < 0 {
		return -v
	}
	return v
}

type reviewRequest struct {
	AnchorDate string `json:"anchorDate"`
}

type reviewResult struct {
	WalletVersion int64             `json:"walletVersion"`
	AnchorDate    string            `json:"anchorDate"`
	Paycheques    []paychequeReview `json:"paycheques"`
}

func (s server) reviewPaycheques(w http.ResponseWriter, r *http.Request, identity user) {
	var input reviewRequest
	if !readJSON(w, r, &input, 1<<10) {
		return
	}
	if _, err := civilDate(input.AnchorDate); err != nil || input.AnchorDate > latestCivilDate() {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "anchor the review on today or an earlier date")
		return
	}
	result, err := s.store.reviewPaycheques(r.Context(), identity.ID, input.AnchorDate)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

// reviewPaycheques covers paycheques paid in the 60 days before the anchor and the 14 after it.
func (s walletStore) reviewPaycheques(ctx context.Context, userID, anchorDate string) (reviewResult, error) {
	tx, err := s.begin(ctx, userID, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return reviewResult{}, err
	}
	defer tx.Rollback(ctx)
	version, err := readVersion(ctx, tx)
	if err != nil {
		return reviewResult{}, err
	}
	result, err := s.reviewWithin(ctx, tx, userID, anchorDate, version)
	if err != nil {
		return reviewResult{}, err
	}
	return result, tx.Commit(ctx)
}

func (s walletStore) reviewWithin(ctx context.Context, tx pgx.Tx, userID, anchorDate string, version int64) (reviewResult, error) {
	current, err := readPlans(ctx, tx, userID, version)
	if err != nil {
		return reviewResult{}, err
	}
	anchor := civil(anchorDate)
	from, through := anchor.AddDate(0, 0, -60), anchor.AddDate(0, 0, 14)
	rows, err := tx.Query(ctx, `
		select j.id::text, j.display_account_id::text, j.description, to_char(j.effective_on, 'YYYY-MM-DD'), j.amount_minor
		from barya.journal j join barya.accounts a on a.user_id = j.user_id and a.id = j.display_account_id
		where j.user_id = $1 and j.kind = 'income' and a.currency = 'CAD'
			and j.effective_on between $2::text::date and $3::text::date
			and not exists (select 1 from barya.journal r where r.user_id = j.user_id and r.reversal_of = j.id)
		order by j.effective_on, j.id`, userID, from.AddDate(0, 0, -7).Format(time.DateOnly), through.AddDate(0, 0, 7).Format(time.DateOnly))
	if err != nil {
		return reviewResult{}, err
	}
	var deposits []deposit
	var id, account, description, date string
	var amount int64
	if _, err := pgx.ForEachRow(rows, []any{&id, &account, &description, &date, &amount}, func() error {
		deposits = append(deposits, deposit{id: id, accountID: account, description: description, date: civil(date), amount: amount})
		return nil
	}); err != nil {
		return reviewResult{}, err
	}
	byID := map[string]deposit{}
	for _, d := range deposits {
		byID[d.id] = d
	}
	matchedEntries, rejected, matched := map[string]bool{}, map[string]map[string]bool{}, map[string]paychequeLink{}
	for _, link := range current.Links {
		key := link.EmploymentID + ":" + link.PeriodEnd
		if link.Decision == "matched" {
			matched[key] = link
			for _, entry := range link.EntryIDs {
				matchedEntries[entry] = true
			}
		} else {
			if rejected[key] == nil {
				rejected[key] = map[string]bool{}
			}
			rejected[key][strings.Join(link.EntryIDs, ",")] = true
		}
	}
	result := reviewResult{WalletVersion: version, AnchorDate: anchorDate, Paycheques: []paychequeReview{}}
	for _, e := range current.Employments {
		for _, check := range estimatePaychecks(e, current.Shifts, current.Earnings, current.Statements, through, from) {
			pay := civil(check.PayDate)
			if pay.Before(from) || check.netMinor == 0 && check.Gross == "0.00" {
				continue
			}
			key := e.ID + ":" + check.PeriodEnd
			review := paychequeReview{EmploymentID: e.ID, Employer: e.Name, PeriodStart: check.PeriodStart, PeriodEnd: check.PeriodEnd,
				PayDate: check.PayDate, ExpectedNet: check.Net, Candidates: []depositCandidate{}}
			review.Statement = compareStatement(check, current.Statements)
			if link, ok := matched[key]; ok {
				var actual int64
				for _, entry := range link.EntryIDs {
					actual += byID[entry].amount
				}
				review.Status = "reconciled"
				review.Link = &reviewedLink{ID: link.ID, EntryIDs: link.EntryIDs, Actual: wireMoney(actual), Difference: wireMoney(actual - check.netMinor)}
				result.Paycheques = append(result.Paycheques, review)
				continue
			}
			var nearby []deposit
			for _, d := range deposits {
				if !matchedEntries[d.id] && abs(dayCount(pay, d.date)) <= 5 {
					nearby = append(nearby, d)
				}
			}
			review.Candidates = scoreDeposits(check.netMinor, pay, e.Name, e.AccountID, nearby, rejected[key])
			switch {
			case len(review.Candidates) > 0:
				review.Status = "candidates"
			case pay.After(anchor):
				review.Status = "upcoming"
			case dayCount(pay, anchor) <= 3:
				review.Status = "awaiting"
			default:
				review.Status = "missing"
			}
			result.Paycheques = append(result.Paycheques, review)
		}
	}
	slices.SortStableFunc(result.Paycheques, func(a, b paychequeReview) int { return cmp.Compare(b.PayDate, a.PayDate) })
	return result, nil
}
