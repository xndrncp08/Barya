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
	Hours           string       `json:"hours,omitempty"`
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
	for _, field := range []*string{&p.Gross, &p.Net, &p.CPP, &p.CPP2, &p.EI, &p.FederalTax, &p.ProvincialTax, &p.IncomeTax, &p.OtherDeductions, &p.Hours} {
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

func postStatement(ctx context.Context, tx pgx.Tx, userID string, version int64, p *payStatement) error {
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
	Parser string        `json:"parser"`
	Fields []parsedField `json:"fields"`
	Checks []parsedCheck `json:"checks"`
}

var (
	amountToken = regexp.MustCompile(`\(?-?\$?\d{1,3}(?:,\d{3})*(?:\.\d{2})\)?|\(?-?\$?\d+\.\d{2}\)?`)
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
	}
	dateLabels = []struct{ name, label string }{
		{"payDate", "pay date"}, {"payDate", "cheque date"}, {"payDate", "deposit date"}, {"payDate", "advice date"},
		{"periodStart", "period start"}, {"periodStart", "period beginning"}, {"periodEnd", "period end"}, {"periodEnd", "period ending"},
		{"period", "pay period"}, {"period", "period"},
	}
	dateToken = regexp.MustCompile(`(?i)\b(\d{4}-\d{2}-\d{2}|[a-z]{3,9}\.? \d{1,2},? \d{4}|\d{1,2}[- ][a-z]{3}[- ]\d{4}|\d{1,2}/\d{1,2}/\d{4})\b`)
)

func parseAmount(token string) (string, bool) {
	negative := strings.HasPrefix(token, "(") || strings.Contains(token, "-")
	clean := strings.NewReplacer("(", "", ")", "", "$", "", ",", "", "-", "").Replace(token)
	minor, err := moneyMinor(clean)
	if err != nil {
		return "", false
	}
	if negative {
		minor = -minor
	}
	return wireMoney(abs64(minor)), true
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
		return parsed.Format(time.DateOnly), "low", true
	}
	return "", "", false
}

func parseStatementText(text string) parsedStatement {
	result := parsedStatement{Parser: "statement-text-v1", Fields: []parsedField{}, Checks: []parsedCheck{}}
	found := map[string]parsedField{}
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
				if i >= len(dates) || found[name].Value != "" {
					continue
				}
				if value, confidence, ok := parseDate(dates[i]); ok {
					found[name] = parsedField{Name: name, Value: value, Confidence: confidence, Line: number + 1, Source: line}
				}
			}
			break
		}
		for _, set := range labelSets {
			matched := false
			for _, label := range set.labels {
				if strings.HasPrefix(lower, label+" ") || strings.HasPrefix(lower, label+":") || lower == label {
					matched = true
					break
				}
			}
			if !matched || found[set.name].Value != "" {
				continue
			}
			amounts := amountToken.FindAllString(line, -1)
			if len(amounts) == 0 {
				continue
			}
			field := parsedField{Name: set.name, Confidence: "medium", Line: number + 1, Source: line}
			// Statement rows end with "current" and "year to date" columns; earlier numbers are rates and hours.
			field.Value, _ = parseAmount(amounts[max(0, len(amounts)-2)])
			if len(amounts) >= 2 {
				field.YTD, _ = parseAmount(amounts[len(amounts)-1])
				field.Confidence = "high"
			} else {
				field.Value, _ = parseAmount(amounts[0])
			}
			found[set.name] = field
			break
		}
	}
	for _, name := range []string{"payDate", "periodStart", "periodEnd", "hours", "gross", "cpp", "cpp2", "ei", "federalTax", "provincialTax", "incomeTax", "net"} {
		if field, ok := found[name]; ok {
			result.Fields = append(result.Fields, field)
		}
	}
	gross, net := found["gross"], found["net"]
	if gross.Value != "" && net.Value != "" {
		listed := int64(0)
		for _, name := range []string{"cpp", "cpp2", "ei", "federalTax", "provincialTax"} {
			if found[name].Value != "" {
				listed += must(moneyMinor(found[name].Value))
			}
		}
		if found["federalTax"].Value == "" && found["incomeTax"].Value != "" {
			listed += must(moneyMinor(found["incomeTax"].Value))
		}
		unlisted := must(moneyMinor(gross.Value)) - listed - must(moneyMinor(net.Value))
		check := parsedCheck{Name: "Gross minus deductions equals net", Passed: unlisted == 0}
		if unlisted == 0 {
			check.Detail = "The statutory deductions found account for the whole difference between gross and net."
		} else {
			check.Detail = fmt.Sprintf("%s between gross and net is not explained by the fields found. It may be other deductions or a misread value.", wireMoney(unlisted))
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
