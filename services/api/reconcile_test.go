package main

import (
	"strings"
	"testing"
)

func TestDepositScoringExplainsEveryCandidate(t *testing.T) {
	pay := civil("2026-12-18")
	deposits := []deposit{
		{id: testID(1), accountID: testID(9), description: "PAYROLL RIVERSIDE GROCERY", date: civil("2026-12-18"), amount: 161473},
		{id: testID(2), accountID: testID(9), description: "e-Transfer", date: civil("2026-12-17"), amount: 80000},
		{id: testID(3), accountID: testID(8), description: "Deposit", date: civil("2026-12-19"), amount: 81473},
		{id: testID(4), accountID: testID(9), description: "Refund", date: civil("2026-12-18"), amount: 9999},
	}
	got := scoreDeposits(161473, pay, "Riverside Grocery", testID(9), deposits, nil)
	if len(got) == 0 || got[0].EntryIDs[0] != testID(1) || got[0].Confidence != "strong" || got[0].Difference != "0.00" {
		t.Fatalf("best candidate %+v", got)
	}
	if !strings.Contains(strings.Join(got[0].Reasons, "|"), "Description names the employer") {
		t.Fatalf("reasons %v", got[0].Reasons)
	}
	// The split payment is offered as a pair, but never as strong.
	var pair *depositCandidate
	for i := range got {
		if len(got[i].EntryIDs) == 2 {
			pair = &got[i]
		}
	}
	if pair == nil || pair.Confidence != "possible" || pair.Actual != "1614.73" {
		t.Fatalf("split candidate %+v", got)
	}
	// A rejected pairing is not suggested again, and distant amounts are never candidates.
	rejected := map[string]bool{testID(1): true}
	for _, c := range scoreDeposits(161473, pay, "Riverside Grocery", testID(9), deposits[:1], rejected) {
		t.Fatalf("rejected deposit suggested %+v", c)
	}
	if none := scoreDeposits(161473, pay, "Riverside Grocery", testID(9), deposits[3:], nil); none == nil || len(none) != 0 {
		t.Fatal("a $99.99 refund matched a $1,614.73 paycheque")
	}
}

const dayforceStatement = `Riverside Grocery Ltd.
Earnings Statement
Pay Period: Nov 29, 2026 - Dec 12, 2026
Pay Date: Dec 18, 2026
Earnings                Hours    Rate      Current      YTD
Regular                 80.00    21.50     1,720.00     39,560.00
Vacation Pay                               68.80        1,582.40
Gross Pay                                  1,788.80     41,142.40
Deductions                                 Current      YTD
CPP                                        98.35        2,262.05
EI                                         29.16        670.62
Federal Income Tax                         140.17       3,223.91
Provincial Income Tax                      65.48        1,506.04
Net Pay                                    1,455.64     33,479.78`

func TestStatementParsingRecordsProvenanceAndChecks(t *testing.T) {
	parsed := parseStatementText(dayforceStatement)
	fields := map[string]parsedField{}
	for _, f := range parsed.Fields {
		fields[f.Name] = f
	}
	for name, want := range map[string][2]string{
		"payDate": {"2026-12-18", ""}, "periodStart": {"2026-11-29", ""}, "periodEnd": {"2026-12-12", ""},
		"gross": {"1788.80", "41142.40"}, "cpp": {"98.35", "2262.05"}, "ei": {"29.16", "670.62"},
		"federalTax": {"140.17", "3223.91"}, "provincialTax": {"65.48", "1506.04"}, "net": {"1455.64", "33479.78"},
	} {
		if f := fields[name]; f.Value != want[0] || f.YTD != want[1] || f.Line == 0 || f.Source == "" {
			t.Errorf("%s parsed as %+v", name, f)
		}
	}
	if fields["gross"].Confidence != "high" || len(parsed.Checks) != 1 || !parsed.Checks[0].Passed {
		t.Fatalf("checks %+v", parsed.Checks)
	}
	generic := parseStatementText("Pay date 2026-12-15\nPeriod ending 12/12/2026\nGross earnings $2,000.00\nCanada Pension Plan 110.99\nEmployment Insurance 32.60\nIncome tax 241.68\nUnion dues 25.00\nNet pay $1,589.73")
	got := map[string]parsedField{}
	for _, f := range generic.Fields {
		got[f.Name] = f
	}
	if got["periodEnd"].Value != "2026-12-12" || got["periodEnd"].Confidence != "low" || got["incomeTax"].Value != "241.68" || got["gross"].Confidence != "medium" {
		t.Fatalf("generic statement %+v", generic.Fields)
	}
	if !generic.Checks[0].Passed || len(generic.Deductions) != 1 || generic.Deductions[0].Value != "25.00" {
		t.Fatalf("named deduction %+v %+v", generic.Checks, generic.Deductions)
	}
	gap := parseStatementText("Pay date 2026-12-15\nGross pay 2,000.00\nCPP 110.99\nEI 32.60\nIncome tax 241.68\nNet pay 1,589.73")
	if gap.Checks[0].Passed || !strings.HasPrefix(gap.Checks[0].Detail, "25.00") {
		t.Fatalf("unexplained difference %+v", gap.Checks)
	}
	rich := parseStatementText(`Riverside Grocery Ltd.
Pay Period: Nov 29, 2026 - Dec 12, 2026
Pay Date: Dec 18, 2026
Regular            76.00    21.50    1,634.00    38,000.00
Overtime            4.00    32.25      129.00     1,290.00
Stat Holiday                            172.00       344.00
Vacation Pay                             77.40     1,585.36
Gross Pay                             2,012.40    41,219.36
CPP                                     111.73     2,300.11
EI                                       32.80       671.88
Federal Income Tax                      164.44     3,301.20
Provincial Income Tax                    79.02     1,560.02
Union Dues                               20.00       480.00
Group RRSP                               50.00     1,200.00
Net Pay                               1,554.41    31,606.15`)
	values := map[string]string{}
	for _, f := range rich.Fields {
		values[f.Name] = f.Value
	}
	if values["employer"] != "Riverside Grocery Ltd." || values["hours"] != "76.00" || values["overtimeHours"] != "4.00" ||
		values["holidayPay"] != "172.00" || values["vacationPay"] != "77.40" || values["otherDeductions"] != "70.00" || !rich.Checks[0].Passed {
		t.Fatalf("rich statement %v %+v", values, rich.Checks)
	}
	if ambiguous, _, ok := parseDate("05/06/2026"); ok {
		t.Fatalf("ambiguous day/month accepted as %s", ambiguous)
	}
}

func TestStatementImportMustReconcile(t *testing.T) {
	base := payStatement{ID: testID(1), EmploymentID: testID(2), Source: "manual", PeriodEnd: "2026-12-12", PayDate: "2026-12-18",
		Gross: "2000.00", Net: "1589.73", CPP: "110.99", EI: "32.60", IncomeTax: "241.68"}
	if err := base.reconcile(); err == nil || !strings.Contains(err.Error(), "25.00") {
		t.Fatalf("an unreconciled statement was accepted: %v", err)
	}
	base.OtherDeductions = "25.00"
	if err := base.reconcile(); err != nil {
		t.Fatalf("reconciled statement rejected: %v", err)
	}
	both := base
	both.FederalTax = "163.23"
	if err := both.reconcile(); err == nil {
		t.Fatal("combined and split income tax together must be rejected")
	}
}

func TestUnusableStatementColumnsNeedReview(t *testing.T) {
	for _, row := range []string{"CPP 20.001 50.00", "CPP (20.00) 50.00", "CPP 2,00.00 50.00", "CPP 12345678901234.56 50.00", "Pay Date 31/02/2026", "Gross pay 90.00\nGross pay 60.00\nGross pay 90.00"} {
		if got := parseStatementText(row); len(got.Fields) != 0 {
			t.Fatalf("accepted %s: %+v", row, got.Fields)
		}
	}
}
