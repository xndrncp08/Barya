package main

import (
	"errors"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

const maxVersion = 9_007_199_254_740_991

var (
	uuidPattern  = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)
	moneyPattern = regexp.MustCompile(`^-?[0-9]{1,12}(\.[0-9]{1,2})?$`)
)

type wallet struct {
	Version  int64     `json:"version"`
	Accounts []account `json:"accounts"`
	Entries  []entry   `json:"entries"`
	Plans    plans     `json:"plans"`
}

type account struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Kind     string `json:"kind"`
	Currency string `json:"currency"`
	Balance  string `json:"balance"`
}

type entry struct {
	ID             string `json:"id"`
	Kind           string `json:"kind"`
	Description    string `json:"description"`
	Date           string `json:"date"`
	Currency       string `json:"currency"`
	Amount         string `json:"amount"`
	AccountID      string `json:"accountId"`
	CounterpartyID string `json:"counterpartyId,omitempty"`
	ReversalOf     string `json:"reversalOf,omitempty"`
}

type mutation struct {
	ID              string               `json:"id"`
	ExpectedVersion *int64               `json:"expectedVersion"`
	Kind            string               `json:"kind"`
	Name            string               `json:"name,omitempty"`
	AccountKind     string               `json:"accountKind,omitempty"`
	Currency        string               `json:"currency,omitempty"`
	Amount          string               `json:"amount,omitempty"`
	Description     string               `json:"description,omitempty"`
	Date            string               `json:"date,omitempty"`
	AccountID       string               `json:"accountId,omitempty"`
	CounterpartyID  string               `json:"counterpartyId,omitempty"`
	EntryID         string               `json:"entryId,omitempty"`
	Employment      *employment          `json:"employment,omitempty"`
	Shifts          []shift              `json:"shifts,omitempty"`
	Obligation      *obligation          `json:"obligation,omitempty"`
	Earning         *earning             `json:"earning,omitempty"`
	Reconciliation  *paychequeLink       `json:"reconciliation,omitempty"`
	Statement       *payStatement        `json:"statement,omitempty"`
	Goal            *savingsGoal         `json:"goal,omitempty"`
	Scenario        *savedScenario       `json:"scenario,omitempty"`
	Alert           *alertState          `json:"alert,omitempty"`
	Preferences     *sentinelPreferences `json:"preferences,omitempty"`
	Automation      *automation          `json:"automation,omitempty"`
	Runs            []autopilotRun       `json:"runs,omitempty"`
	Retire          *retirement          `json:"retire,omitempty"`
}

func moneyMinor(value string) (int64, error) {
	if !moneyPattern.MatchString(value) {
		return 0, errors.New("enter an amount with up to 12 whole digits and two decimal places")
	}
	unsigned := strings.TrimPrefix(value, "-")
	whole, fraction, _ := strings.Cut(unsigned, ".")
	parts := whole + (fraction + "00")[:2]
	minor, err := strconv.ParseInt(parts, 10, 64)
	if strings.HasPrefix(value, "-") {
		minor = -minor
	}
	return minor, err
}

func wireMoney(minor int64) string {
	digits := strconv.FormatInt(minor, 10)
	sign := ""
	if strings.HasPrefix(digits, "-") {
		sign, digits = "-", digits[1:]
	}
	padded := "00" + digits
	whole := strings.TrimLeft(padded[:len(padded)-2], "0")
	if whole == "" {
		whole = "0"
	}
	return sign + whole + "." + padded[len(padded)-2:]
}

func civilDate(value string) (time.Time, error) {
	date, err := time.Parse(time.DateOnly, value)
	if err != nil || date.Year() == 0 || date.Format(time.DateOnly) != value {
		return time.Time{}, errors.New("use a valid date in YYYY-MM-DD format")
	}
	return date, nil
}

// latestCivilDate is today in the furthest-ahead zone (UTC+14), so a client's local "today" is never
// rejected as future-dated.
func latestCivilDate() string {
	return time.Now().UTC().Add(14 * time.Hour).Format(time.DateOnly)
}

func isCurrency(currency string) bool {
	switch currency {
	case "CAD", "USD", "EUR", "GBP", "PHP":
		return true
	default:
		return false
	}
}

func isWalletAccount(kind string) bool {
	switch kind {
	case "cash", "chequing", "savings", "credit":
		return true
	default:
		return false
	}
}

func safeLabel(value string, maxLength int) bool {
	return value != "" && utf8.RuneCountInString(value) <= maxLength &&
		strings.IndexFunc(value, unicode.IsControl) < 0
}

func (m *mutation) validate() (int64, error) {
	if !uuidPattern.MatchString(m.ID) || m.ExpectedVersion == nil || *m.ExpectedVersion < 0 || *m.ExpectedVersion > maxVersion {
		return 0, errors.New("a mutation UUID and a valid expected version are required")
	}
	m.ID = strings.ToLower(m.ID)
	m.AccountID = strings.ToLower(m.AccountID)
	m.CounterpartyID = strings.ToLower(m.CounterpartyID)
	m.EntryID = strings.ToLower(m.EntryID)
	m.Name = strings.TrimSpace(m.Name)
	m.Description = strings.TrimSpace(m.Description)
	m.Amount = strings.TrimSpace(m.Amount)
	if m.Date != "" {
		if _, err := civilDate(m.Date); err != nil {
			return 0, err
		}
	}
	if m.Currency != "" && !isCurrency(m.Currency) {
		return 0, errors.New("currency must be CAD, USD, EUR, GBP, or PHP")
	}

	nested := 0
	for _, present := range []bool{m.Employment != nil, m.Shifts != nil, m.Obligation != nil, m.Earning != nil, m.Reconciliation != nil, m.Statement != nil, m.Scenario != nil, m.Goal != nil, m.Alert != nil, m.Preferences != nil, m.Automation != nil, m.Runs != nil, m.Retire != nil} {
		if present {
			nested++
		}
	}
	plan := planTables[m.Kind] != "" || m.Kind == "retire" || m.Kind == "alert" || m.Kind == "preferences"
	if plan != (nested == 1) || nested > 1 {
		return 0, errors.New("send exactly the record that matches the operation")
	}

	var amount int64
	if m.Amount != "" {
		var err error
		amount, err = moneyMinor(m.Amount)
		if err != nil {
			return 0, err
		}
		m.Amount = wireMoney(amount)
	}

	switch m.Kind {
	case "account":
		if m.Currency == "" {
			m.Currency = "CAD"
		}
		if !safeLabel(m.Name, 80) || !isWalletAccount(m.AccountKind) {
			return 0, errors.New("enter an account name and choose an account type")
		}
		if amount != 0 && m.Date == "" {
			return 0, errors.New("an opening balance requires a date")
		}
	case "expense", "income", "transfer":
		if !safeLabel(m.Description, 160) || amount <= 0 || m.Date == "" || !uuidPattern.MatchString(m.AccountID) {
			return 0, errors.New("enter a description, positive amount, date, and account")
		}
		if m.Kind == "transfer" && (!uuidPattern.MatchString(m.CounterpartyID) || m.AccountID == m.CounterpartyID) {
			return 0, errors.New("choose two different accounts for the transfer")
		}
	case "reverse":
		if !uuidPattern.MatchString(m.EntryID) || (m.Description != "" && !safeLabel(m.Description, 160)) {
			return 0, errors.New("choose a journal entry and use a valid description")
		}
	case "employment":
		if m.Employment == nil {
			return 0, errors.New("send the employment details")
		}
		return 0, m.Employment.validate()
	case "shift":
		if len(m.Shifts) < 1 || len(m.Shifts) > 100 {
			return 0, errors.New("send between 1 and 100 shifts")
		}
		seen := map[string]bool{}
		for i := range m.Shifts {
			if err := m.Shifts[i].validate(); err != nil {
				return 0, err
			}
			if seen[m.Shifts[i].ID] {
				return 0, errors.New("each shift in a batch needs its own ID")
			}
			seen[m.Shifts[i].ID] = true
		}
	case "obligation":
		if m.Obligation == nil {
			return 0, errors.New("send the obligation details")
		}
		return 0, m.Obligation.validate()
	case "earning":
		if m.Earning == nil {
			return 0, errors.New("send the earning details")
		}
		return 0, m.Earning.validate()
	case "reconciliation":
		if m.Reconciliation == nil {
			return 0, errors.New("send the paycheque decision")
		}
		return 0, m.Reconciliation.validate()
	case "statement":
		if m.Statement == nil {
			return 0, errors.New("send the reviewed statement")
		}
		return 0, m.Statement.validate()
	case "goal":
		if m.Goal == nil {
			return 0, errors.New("send the savings goal")
		}
		return 0, m.Goal.validate()
	case "scenario":
		if m.Scenario == nil {
			return 0, errors.New("send the scenario")
		}
		return 0, m.Scenario.validate()
	case "alert":
		if m.Alert == nil {
			return 0, errors.New("send the finding decision")
		}
		return 0, m.Alert.validate()
	case "automation":
		if m.Automation == nil {
			return 0, errors.New("send the automation")
		}
		return 0, m.Automation.validate()
	case "preferences":
		if m.Preferences == nil {
			return 0, errors.New("send the Sentinel preferences")
		}
		return 0, m.Preferences.validate()
	case "retire":
		if m.Retire == nil {
			return 0, errors.New("choose a record to remove")
		}
		return 0, m.Retire.validate()
	default:
		return 0, errors.New("unknown wallet operation")
	}
	return amount, nil
}
