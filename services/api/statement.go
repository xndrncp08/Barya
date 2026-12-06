package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"regexp"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// payStatement holds figures the user reviewed from an earning statement. Empty optional fields were
// not on the statement; they are never filled in from estimates.
type payStatement struct {
	ID              string       `json:"id"`
	EmploymentID    string       `json:"employmentId"`
	DocumentHash    string       `json:"documentHash,omitempty"`
	Source          string       `json:"source"`
	PeriodStart     string       `json:"periodStart,omitempty"`
	PeriodEnd       string       `json:"periodEnd"`
	PayDate         string       `json:"payDate"`
	Employer        string       `json:"employer,omitempty"`
	Hours           string       `json:"hours,omitempty"`
	OvertimeHours   string       `json:"overtimeHours,omitempty"`
	VacationPay     string       `json:"vacationPay,omitempty"`
	HolidayPay      string       `json:"holidayPay,omitempty"`
	Gross           string       `json:"gross"`
	Net             string       `json:"net"`
	CPP             string       `json:"cpp,omitempty"`
	CPP2            string       `json:"cpp2,omitempty"`
	EI              string       `json:"ei,omitempty"`
	FederalTax      string       `json:"federalTax,omitempty"`
	ProvincialTax   string       `json:"provincialTax,omitempty"`
	IncomeTax       string       `json:"incomeTax,omitempty"`
	OtherDeductions string       `json:"otherDeductions,omitempty"`
	YTD             *ytdSnapshot `json:"ytd,omitempty"`
}

var hashPattern = regexp.MustCompile(`^[0-9a-f]{64}$`)

func (p *payStatement) validate() error {
	p.ID, p.EmploymentID, p.DocumentHash = strings.ToLower(p.ID), strings.ToLower(p.EmploymentID), strings.ToLower(p.DocumentHash)
	if !uuidPattern.MatchString(p.ID) || !uuidPattern.MatchString(p.EmploymentID) || (p.DocumentHash != "" && !hashPattern.MatchString(p.DocumentHash)) {
		return errors.New("a statement needs an ID, an employment and an optional SHA-256 document hash")
	}
	if p.Source != "pdf" && p.Source != "image" && p.Source != "manual" {
		return errors.New("statement source must be pdf, image or manual")
	}
	for _, date := range []*string{&p.PeriodStart, &p.PeriodEnd, &p.PayDate} {
		if *date == "" && date == &p.PeriodStart {
			continue
		}
		if _, err := civilDate(*date); err != nil {
			return errors.New("enter the pay date and the period end from the statement")
		}
	}
	p.Employer = strings.TrimSpace(p.Employer)
	if p.Employer != "" && !safeLabel(p.Employer, 120) {
		return errors.New("keep the employer name under 120 characters")
	}
	for _, field := range []*string{&p.Gross, &p.Net, &p.CPP, &p.CPP2, &p.EI, &p.FederalTax, &p.ProvincialTax, &p.IncomeTax, &p.OtherDeductions, &p.Hours,
		&p.OvertimeHours, &p.VacationPay, &p.HolidayPay} {
		if *field == "" && field != &p.Gross && field != &p.Net {
			continue
		}
		amount, ok := amountWithin(*field, 0, 100_000_000_000)
		if !ok {
			return errors.New("statement amounts must be zero or positive with two decimal places")
		}
		*field = wireMoney(amount)
	}
	if must(moneyMinor(p.Net)) > must(moneyMinor(p.Gross)) {
		return errors.New("net pay cannot exceed gross pay")
	}
	if p.YTD != nil {
		p.YTD.AsOf = p.PayDate
		for _, field := range []*string{&p.YTD.Pensionable, &p.YTD.CPP, &p.YTD.CPP2, &p.YTD.EI} {
			amount, ok := amountWithin(*field, 0, 100_000_000_000)
			if !ok {
				return errors.New("year-to-date amounts must be zero or positive")
			}
			*field = wireMoney(amount)
		}
	}
	return nil
}

// Check after mutation replay so retries of already accepted legacy statements still succeed.
func (p *payStatement) reconcile() error {
	if p.IncomeTax != "" && (p.FederalTax != "" || p.ProvincialTax != "") {
		return errors.New("enter income tax either combined or split into federal and provincial, not both")
	}
	// An accepted statement must reconcile: anything between gross and net that is not a listed
	// deduction has to be entered, and confirmed, as other deductions.
	var deducted int64
	for _, field := range []string{p.CPP, p.CPP2, p.EI, p.FederalTax, p.ProvincialTax, p.IncomeTax, p.OtherDeductions} {
		if field != "" {
			deducted += must(moneyMinor(field))
		}
	}
	if gap := must(moneyMinor(p.Gross)) - deducted - must(moneyMinor(p.Net)); gap != 0 {
		return fmt.Errorf("gross minus deductions differs from net pay by %s; correct a value or enter the difference as other deductions", wireMoney(gap))
	}
	return nil
}

func postStatement(ctx context.Context, tx pgx.Tx, userID string, version int64, p *payStatement) error {
	if err := p.reconcile(); err != nil {
		return planError(err.Error())
	}
	var employer bool
	if err := tx.QueryRow(ctx, `select exists (select 1 from barya.employments where user_id = $1 and id = $2 and valid_to is null)`,
		userID, p.EmploymentID).Scan(&employer); err != nil {
		return err
	}
	if !employer {
		return errNotFound
	}
	var duplicate bool
	if err := tx.QueryRow(ctx, `select exists (select 1 from barya.pay_statements where user_id = $1 and valid_to is null and id <> $2
		and ((document_hash = $3 and $3 <> '') or (employment_id = $4 and pay_date = $5::text::date)))`,
		userID, p.ID, p.DocumentHash, p.EmploymentID, p.PayDate).Scan(&duplicate); err != nil {
		return err
	}
	if duplicate {
		return planError("this statement, or another for the same pay date, is already imported")
	}
	figures, _ := jsonText(p)
	var hash *string
	if p.DocumentHash != "" {
		hash = &p.DocumentHash
	}
	return replaceCurrent(ctx, tx, userID, version, "statement", p.ID, `
		insert into barya.pay_statements (user_id, id, valid_from, employment_id, pay_date, document_hash, figures)
		values ($1, $2, $3, $4, $5::text::date, $6, $7::text::jsonb)`,
		userID, p.ID, version, p.EmploymentID, p.PayDate, hash, figures)
}

type statementLine struct {
	Name      string `json:"name"`
	Expected  string `json:"expected"`
	Statement string `json:"statement"`
	Flagged   bool   `json:"flagged"`
}

type statementCompare struct {
	StatementID string          `json:"statementId"`
	Lines       []statementLine `json:"lines"`
}

// compareStatement lines up an estimate with the reviewed statement for the same period. Differences
// beyond $1.00 and 1% are flagged; they point at missing terms (TD1 claims, deductions, hours).
func compareStatement(check paycheck, statements []payStatement) *statementCompare {
	for _, p := range statements {
		if p.EmploymentID != check.EmploymentID || (p.PeriodEnd != check.PeriodEnd && p.PayDate != check.PayDate) {
			continue
		}
		result := &statementCompare{StatementID: p.ID, Lines: []statementLine{}}
		tax := must(moneyMinor(check.FederalTax)) + must(moneyMinor(check.ProvincialTax))
		statementTax := ""
		if p.IncomeTax != "" {
			statementTax = p.IncomeTax
		} else if p.FederalTax != "" && p.ProvincialTax != "" {
			statementTax = wireMoney(must(moneyMinor(p.FederalTax)) + must(moneyMinor(p.ProvincialTax)))
		}
		for _, line := range []struct{ name, expected, actual string }{
			{"Gross pay", check.Gross, p.Gross}, {"CPP", check.CPP, p.CPP}, {"CPP2", check.CPP2, p.CPP2}, {"EI", check.EI, p.EI},
			{"Income tax", wireMoney(tax), statementTax}, {"Net pay", check.Net, p.Net},
		} {
			if line.actual == "" {
				continue
			}
			expected, actual := must(moneyMinor(line.expected)), must(moneyMinor(line.actual))
			difference := abs64(actual - expected)
			result.Lines = append(result.Lines, statementLine{Name: line.name, Expected: line.expected, Statement: line.actual,
				Flagged: difference > 100 && difference*100 > max(expected, actual)})
		}
		return result
	}
	return nil
}

// Parsing ---------------------------------------------------------------------------------------

type parsedField struct {
	Name       string `json:"name"`
	Value      string `json:"value"`
	YTD        string `json:"ytd,omitempty"`
	Confidence string `json:"confidence"`
	Line       int    `json:"line"`
	Source     string `json:"source"`
}

type parsedCheck struct {
	Name   string `json:"name"`
	Passed bool   `json:"passed"`
	Detail string `json:"detail"`
}

type parsedStatement struct {
	Parser     string        `json:"parser"`
	Fields     []parsedField `json:"fields"`
	Deductions []parsedField `json:"deductions"`
	Checks     []parsedCheck `json:"checks"`
}

var (
	amountToken = regexp.MustCompile(`^\$?(?:\d{1,3}(?:,\d{3})+|\d+)\.\d{2}$`)
	labelSets   = []struct {
		name   string
		labels []string
	}{
		{"cpp2", []string{"second additional cpp", "cpp2", "cpp 2", "cpp ii"}},
		{"cpp", []string{"canada pension plan", "cpp contribution", "cpp employee", "cpp"}},
		{"ei", []string{"employment insurance", "ei premium", "ei employee", "ei"}},
		{"federalTax", []string{"federal income tax", "federal tax", "fed income tax", "fed tax", "fit"}},
		{"provincialTax", []string{"provincial income tax", "alberta income tax", "ab income tax", "provincial tax", "prov tax"}},
		{"incomeTax", []string{"income tax", "tax deducted"}},
		{"gross", []string{"total gross", "gross earnings", "gross pay", "total earnings", "gross"}},
		{"net", []string{"net pay", "net amount", "net earnings", "net deposit", "net"}},
		{"hours", []string{"total hours", "hours worked", "regular hours"}},
		{"vacationPay", []string{"vacation pay", "vacation"}},
		{"holidayPay", []string{"general holiday pay", "statutory holiday", "stat holiday", "holiday pay", "stat pay"}},
	}
	// Earnings rows read "label  hours  rate  current  year-to-date".
	earningRows          = []struct{ name, label string }{{"hours", "regular"}, {"overtimeHours", "overtime"}}
	otherDeductionLabels = []string{"union dues", "rrsp", "group rrsp", "pension", "rpp", "benefits", "health", "dental",
		"life insurance", "disability", "parking", "charity", "social club", "garnishment", "loan repayment"}
	employerMark = regexp.MustCompile(`(?i)\b(ltd|inc|corp|corporation|limited|llp|co\.|company)\b|^employer:?`)
	dateLabels   = []struct{ name, label string }{
		{"payDate", "pay date"}, {"payDate", "cheque date"}, {"payDate", "deposit date"}, {"payDate", "advice date"},
		{"periodStart", "period start"}, {"periodStart", "period beginning"}, {"periodEnd", "period end"}, {"periodEnd", "period ending"},
		{"period", "pay period"}, {"period", "period"},
	}
	dateToken = regexp.MustCompile(`(?i)\b(\d{4}-\d{2}-\d{2}|[a-z]{3,9}\.? \d{1,2},? \d{4}|\d{1,2}[- ][a-z]{3}[- ]\d{4}|\d{1,2}/\d{1,2}/\d{4})\b`)
)

// Read whole columns only. A malformed or signed amount invalidates the row so its
// year-to-date figure cannot shift into the current amount column.
func statementAmounts(row string) []string {
	var amounts []string
	for _, token := range strings.Fields(row) {
		if !strings.ContainsAny(token, "0123456789") {
			continue
		}
		if !amountToken.MatchString(token) {
			return nil
		}
		clean := strings.ReplaceAll(strings.TrimPrefix(token, "$"), ",", "")
		minor, ok := amountWithin(clean, 0, 100_000_000_000)
		if !ok {
			return nil
		}
		amounts = append(amounts, wireMoney(minor))
	}
	return amounts
}

// parseDate reads statement dates. Numeric day/month dates are ambiguous in Canada, so they are only
// accepted when the day is above 12, and then marked low confidence.
func parseDate(token string) (string, string, bool) {
	token = strings.TrimSpace(strings.ReplaceAll(token, ".", ""))
	for _, layout := range []string{"2006-01-02", "Jan 2, 2006", "Jan 2 2006", "January 2, 2006", "January 2 2006", "2-Jan-2006", "2 Jan 2006"} {
		if parsed, err := time.Parse(layout, token); err == nil {
			return parsed.Format(time.DateOnly), "high", true
		}
	}
	var a, b, year int
	if _, err := fmt.Sscanf(token, "%d/%d/%d", &a, &b, &year); err == nil {
		switch {
		case a > 12 && b <= 12:
			a, b = b, a
		case b > 12 && a <= 12, a == b:
		default:
			return "", "", false
		}
		parsed := time.Date(year, time.Month(a), b, 0, 0, 0, 0, time.UTC)
		if parsed.Year() != year || int(parsed.Month()) != a || parsed.Day() != b || year == 0 {
			return "", "", false
		}
		return parsed.Format(time.DateOnly), "low", true
	}
	return "", "", false
}

func parseStatementText(text string) parsedStatement {
	result := parsedStatement{Parser: "statement-text-v2", Fields: []parsedField{}, Deductions: []parsedField{}, Checks: []parsedCheck{}}
	found := map[string]parsedField{}
	ambiguous := map[string]bool{}
	record := func(field parsedField) {
		if ambiguous[field.Name] {
			return
		}
		if previous, ok := found[field.Name]; ok {
			if previous.Value != field.Value || previous.YTD != field.YTD {
				delete(found, field.Name)
				ambiguous[field.Name] = true
				result.Checks = append(result.Checks, parsedCheck{Name: "Review " + field.Name, Detail: fmt.Sprintf("Lines %d and %d disagree. Enter the value from the correct pay period.", previous.Line, field.Line)})
			}
			return
		}
		found[field.Name] = field
	}
	for number, raw := range strings.Split(strings.ReplaceAll(text, "\r", ""), "\n") {
		line := strings.TrimSpace(raw)
		lower := strings.ToLower(line)
		if line == "" {
			continue
		}
		for _, item := range dateLabels {
			if !strings.HasPrefix(lower, item.label) {
				continue
			}
			dates := dateToken.FindAllString(line, -1)
			names := []string{item.name}
			if item.name == "period" {
				names = []string{"periodStart", "periodEnd"}
			}
			for i, name := range names {
				if i >= len(dates) {
					continue
				}
				if value, confidence, ok := parseDate(dates[i]); ok {
					record(parsedField{Name: name, Value: value, Confidence: confidence, Line: number + 1, Source: line})
				}
			}
			break
		}
		if found["employer"].Value == "" && number < 8 && employerMark.MatchString(line) && !strings.ContainsAny(line, "$") {
			name := line
			if strings.HasPrefix(lower, "employer:") {
				name = strings.TrimSpace(line[len("employer:"):])
			}
			if safeLabel(name, 120) {
				found["employer"] = parsedField{Name: "employer", Value: name, Confidence: "medium", Line: number + 1, Source: line}
			}
		}
		for _, row := range earningRows {
			if !strings.HasPrefix(lower, row.label+" ") {
				continue
			}
			amounts := statementAmounts(line[len(row.label):])
			if len(amounts) == 3 || len(amounts) == 4 {
				record(parsedField{Name: row.name, Value: amounts[0], Confidence: "medium", Line: number + 1, Source: line})
			}
		}
		for _, label := range otherDeductionLabels {
			if !strings.HasPrefix(lower, label+" ") && !strings.HasPrefix(lower, label+":") {
				continue
			}
			amounts := statementAmounts(line[len(label):])
			if len(amounts) == 1 || len(amounts) == 2 {
				result.Deductions = append(result.Deductions, parsedField{Name: line[:len(label)], Value: amounts[0], Confidence: "medium", Line: number + 1, Source: line})
			}
			break
		}
		for _, set := range labelSets {
			matched := ""
			for _, label := range set.labels {
				if strings.HasPrefix(lower, label+" ") || strings.HasPrefix(lower, label+":") || lower == label {
					matched = label
					break
				}
			}
			if matched == "" {
				continue
			}
			amounts := statementAmounts(line[len(matched):])
			if (set.name == "vacationPay" || set.name == "holidayPay") && len(amounts) == 4 {
				amounts = amounts[2:]
			}
			if len(amounts) == 0 || len(amounts) > 2 {
				continue
			}
			field := parsedField{Name: set.name, Value: amounts[0], Confidence: "medium", Line: number + 1, Source: line}
			if len(amounts) == 2 {
				field.YTD = amounts[1]
				field.Confidence = "high"
			}
			record(field)
			break
		}
	}
	var other int64
	for _, d := range result.Deductions {
		other += must(moneyMinor(d.Value))
	}
	if other > 100_000_000_000 {
		result.Checks = append(result.Checks, parsedCheck{Name: "Review other deductions", Detail: "The extracted total exceeds the supported amount. Review the deduction lines."})
	} else if other > 0 {
		found["otherDeductions"] = parsedField{Name: "otherDeductions", Value: wireMoney(other), Confidence: "medium",
			Line: result.Deductions[0].Line, Source: fmt.Sprintf("%d other deduction lines", len(result.Deductions))}
	}
	for _, name := range []string{"employer", "payDate", "periodStart", "periodEnd", "hours", "overtimeHours", "gross", "vacationPay", "holidayPay",
		"cpp", "cpp2", "ei", "federalTax", "provincialTax", "incomeTax", "otherDeductions", "net"} {
		if field, ok := found[name]; ok {
			result.Fields = append(result.Fields, field)
		}
	}
	gross, net := found["gross"], found["net"]
	if gross.Value != "" && net.Value != "" {
		listed := int64(0)
		for _, name := range []string{"cpp", "cpp2", "ei", "federalTax", "provincialTax", "otherDeductions"} {
			if found[name].Value != "" {
				listed += must(moneyMinor(found[name].Value))
			}
		}
		if found["federalTax"].Value == "" && found["incomeTax"].Value != "" {
			listed += must(moneyMinor(found["incomeTax"].Value))
		}
		unlisted := must(moneyMinor(gross.Value)) - listed - must(moneyMinor(net.Value))
		check := parsedCheck{Name: "Gross minus deductions equals net", Passed: unlisted == 0}
		if found["incomeTax"].Value != "" && (found["provincialTax"].Value != "" || found["federalTax"].Value != "") {
			check.Passed = false
			check.Detail = "Review overlapping tax lines. Keep either combined income tax or the federal and provincial amounts."
		} else if unlisted == 0 {
			check.Detail = "The deductions found account for the whole difference between gross and net."
		} else {
			check.Detail = fmt.Sprintf("%s between gross and net is not explained by the fields found. Correct a misread value or enter it as other deductions; the statement cannot be imported until it reconciles.", wireMoney(unlisted))
		}
		result.Checks = append(result.Checks, check)
	}
	if found["payDate"].Value == "" {
		result.Checks = append(result.Checks, parsedCheck{Name: "Pay date", Detail: "No pay date was found. Enter it before importing."})
	}
	return result
}

func (s server) parseStatement(w http.ResponseWriter, r *http.Request, _ user) {
	var input struct {
		Text string `json:"text"`
	}
	if !readJSON(w, r, &input, 64<<10) {
		return
	}
	if strings.TrimSpace(input.Text) == "" {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "send the text extracted from a statement")
		return
	}
	writeJSON(w, http.StatusOK, parseStatementText(input.Text))
}
