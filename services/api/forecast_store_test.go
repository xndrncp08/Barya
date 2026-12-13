package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"reflect"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestShiftChangesPropagateToForecast(t *testing.T) {
	databaseURL := os.Getenv("BARYA_TEST_DATABASE_URL")
	if databaseURL == "" {
		t.Skip("run supabase/tests/local-postgres.sh for the isolated database tests")
	}
	config, err := pgxpool.ParseConfig(databaseURL)
	if err != nil {
		t.Fatal("invalid test database configuration")
	}
	config.ConnConfig.DefaultQueryExecMode = pgx.QueryExecModeExec
	pool, err := pgxpool.NewWithConfig(context.Background(), config)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Header.Get("Authorization") {
		case "Bearer worker":
			fmt.Fprintf(w, `{"id":%q}`, testID(701))
		case "Bearer intruder":
			fmt.Fprintf(w, `{"id":%q}`, testID(702))
		default:
			w.WriteHeader(http.StatusUnauthorized)
		}
	}))
	t.Cleanup(remote.Close)
	auth, err := newAuthenticator(remote.URL, "test-key", "")
	if err != nil {
		t.Fatal(err)
	}
	h := server{auth: auth, store: walletStore{pool: pool}}.handler()
	submit := func(token string, id int, version int64, operation string) *httptest.ResponseRecorder {
		t.Helper()
		body := fmt.Sprintf(`{"id":%q,"expectedVersion":%d,%s}`, testID(id), version, operation)
		return perform(h, http.MethodPost, "/v1/wallet/mutations", token, body)
	}
	ok := func(response *httptest.ResponseRecorder) {
		t.Helper()
		if response.Code != http.StatusOK {
			t.Fatalf("status %d: %s", response.Code, response.Body.String())
		}
	}
	forecast := func(compare string) forecastResult {
		t.Helper()
		response := perform(h, http.MethodPost, "/v1/forecast", "worker",
			`{"currency":"CAD","anchorDate":"2026-12-04","days":30`+compare+`}`)
		ok(response)
		var result forecastResult
		if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}

	account, job := testID(710), testID(711)
	ok(submit("worker", 710, 0, `"kind":"account","accountKind":"chequing","name":"Pay","amount":"500.00","date":"2026-12-01"`))
	employment := fmt.Sprintf(`"kind":"employment","employment":{"id":%q,"name":"Synthetic Grocer","accountId":%q,
		"hourlyRate":"20","frequency":"biweekly","periodEnd":"2026-11-28","payDelayDays":6,"vacationPayPercent":"0"}`, job, account)
	ok(submit("worker", 711, 1, employment))
	shift := func(id int, date string) string {
		return fmt.Sprintf(`{"id":%q,"employmentId":%q,"date":%q,"start":"09:00","end":"17:30","breakMinutes":30}`, testID(id), job, date)
	}
	ok(submit("worker", 712, 2, `"kind":"shift","shifts":[`+shift(720, "2026-11-30")+","+shift(721, "2026-12-01")+","+shift(722, "2026-12-02")+`]`))
	ok(submit("worker", 713, 3, fmt.Sprintf(`"kind":"obligation","obligation":{"id":%q,"name":"Phone","accountId":%q,
		"amount":"65.00","cadence":"monthly","firstDue":"2026-10-15"}`, testID(730), account)))

	before := forecast("")
	if before.WalletVersion != 4 || before.OpeningBalance != "500.00" {
		t.Fatalf("forecast header %+v", before)
	}
	var pay forecastEvent
	for _, event := range before.Events {
		if event.Kind == "paycheck" {
			pay = event
		}
	}
	if pay.Date != "2026-12-18" || pay.Paycheck == nil || pay.Paycheck.Gross != "480.00" || pay.Basis != "estimated" || pay.Paycheck.Rules != "ca-ab-2026-01" {
		t.Fatalf("expected paycheque %+v %+v", pay, pay.Paycheck)
	}
	net, _ := moneyMinor(pay.Amount)
	if want := wireMoney(50000 + net - 6500); before.EndingBalance != want {
		t.Fatalf("ending %s, want %s", before.EndingBalance, want)
	}

	roadmap := func(token string) flightPlan {
		t.Helper()
		r := perform(h, http.MethodPost, "/v1/flight-plan", token, `{"anchorDate":"2026-12-04"}`)
		ok(r)
		var result flightPlan
		if err := json.Unmarshal(r.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	firstPlan := roadmap("worker")
	if firstPlan.WalletVersion != 4 || len(firstPlan.Points) != 91 || firstPlan.Points[30].Balance != before.EndingBalance {
		t.Fatal("roadmap diverged from forecast")
	}
	if other := roadmap("intruder"); other.WalletVersion != 0 || len(other.Milestones) != 1 || other.Milestones[0].ID != "start" {
		t.Fatal("roadmap leaked across tenants")
	}

	// The intruder can neither see nor remove the worker's shift.
	if response := submit("intruder", 740, 0, fmt.Sprintf(`"kind":"retire","retire":{"kind":"shift","id":%q}`, testID(722))); response.Code != http.StatusNotFound {
		t.Fatalf("cross-tenant removal %d %s", response.Code, response.Body.String())
	}
	removal := fmt.Sprintf(`"kind":"retire","retire":{"kind":"shift","id":%q}`, testID(722))
	ok(submit("worker", 714, 4, removal))
	ok(submit("worker", 714, 4, removal)) // an interrupted retry replays without a second version

	after := forecast(`,"compareVersion":4`)
	if revised := roadmap("worker"); revised.WalletVersion != 5 || revised.Points[30].Balance != after.EndingBalance || revised.Points[30].Balance == firstPlan.Points[30].Balance {
		t.Fatal("roadmap did not follow the shift change")
	}
	c := after.Comparison
	if after.WalletVersion != 5 || c == nil || c.FromVersion != 4 || c.OpeningChange != "0.00" || len(c.Changes) != 1 || len(c.Causes) != 1 {
		t.Fatalf("comparison %+v", c)
	}
	if c.Changes[0].Kind != "paycheck" || !strings.HasPrefix(c.Changes[0].Change, "-") || c.Causes[0].Summary != "Shift on 2026-12-02" || c.Causes[0].Kind != "retire" {
		t.Fatalf("explanation %+v", c)
	}
	if c.EndingChange != c.Changes[0].Change {
		t.Fatalf("ending change %s should equal the paycheque change %s", c.EndingChange, c.Changes[0].Change)
	}
	// Recomputing the earlier version reproduces the earlier result exactly.
	if c.EndingBalance != before.EndingBalance {
		t.Fatalf("reproduced %s, originally %s", c.EndingBalance, before.EndingBalance)
	}

	record := func(token string, from, to int64) *httptest.ResponseRecorder {
		t.Helper()
		return perform(h, http.MethodPost, "/v1/black-box", token, fmt.Sprintf(`{"anchorDate":"2026-12-04","fromVersion":%d,"toVersion":%d}`, from, to))
	}
	replay := func(from, to int64) recording {
		t.Helper()
		r := record("worker", from, to)
		ok(r)
		var result recording
		if err := json.Unmarshal(r.Body.Bytes(), &result); err != nil || int64(len(result.Events)) != to-from {
			t.Fatal(err, r.Body.String())
		}
		return result
	}
	recorded := replay(0, 5)
	openingEvent, shiftEvent := recorded.Events[0], recorded.Events[4]
	if openingEvent.Impacts[0].After != "500.00" || openingEvent.Impacts[0].Before != "0.00" || openingEvent.SubmittedAt.IsZero() || shiftEvent.Forecast.Change != c.EndingChange || shiftEvent.Impacts[1].Before != pay.Amount || !strings.Contains(shiftEvent.Impacts[1].Detail, pay.Paycheck.Rules) || len(shiftEvent.Records) != 1 || !strings.Contains(shiftEvent.Records[0], testID(722)) || strings.Join(shiftEvent.Path[:min(3, len(shiftEvent.Path))], "/") != "Shifts/Income/Forecast" {
		t.Fatal(openingEvent, shiftEvent)
	}
	if record("intruder", 0, 5).Code != http.StatusConflict || record("worker", 0, 9).Code != http.StatusBadRequest || record("worker", 5, 5).Code != http.StatusBadRequest {
		t.Fatal("invalid revision range accepted")
	}

	ok(submit("intruder", 840, 0, `"kind":"account","accountKind":"chequing","name":"Other wallet","currency":"USD","amount":"71.20","date":"2026-12-01"`))
	otherRecording := record("intruder", 0, 1)
	ok(otherRecording)
	var foreign recording
	if err := json.Unmarshal(otherRecording.Body.Bytes(), &foreign); err != nil || len(foreign.Events) != 1 || foreign.Events[0].Forecast.Change != "0.00" || foreign.Events[0].Impacts[0].Currency != "USD" {
		t.Fatal("non-CAD entry influenced CAD cash", foreign, err)
	}
	if !strings.Contains(otherRecording.Body.String(), "71.20") || strings.Contains(otherRecording.Body.String(), openingEvent.ID) || strings.Contains(otherRecording.Body.String(), "500.00") {
		t.Fatal("same-version history crossed wallets")
	}
	if again := replay(0, 1); again.Events[0].Forecast != openingEvent.Forecast || again.Events[0].ID != openingEvent.ID {
		t.Fatal("historical comparison drifted")
	}
	feed := perform(h, http.MethodGet, "/v1/wallet/feed?after=4", "worker", "")
	var page walletFeed
	if err := json.Unmarshal(feed.Body.Bytes(), &page); err != nil || page.Plans == nil || page.PlanChanges != 1 || len(page.Plans.Shifts) != 2 || len(page.Plans.Obligations) != 1 {
		t.Fatalf("feed plans %d %s", feed.Code, feed.Body.String())
	}
	quiet := perform(h, http.MethodGet, "/v1/wallet/feed?after=0&limit=1", "worker", "")
	if strings.Contains(quiet.Body.String(), `"plans"`) {
		t.Fatalf("a ledger-only page should not carry plans: %s", quiet.Body.String())
	}
	if response := submit("worker", 715, 5, fmt.Sprintf(`"kind":"employment","employment":{"id":%q,"name":"USD job","accountId":%q,
		"hourlyRate":"20","frequency":"weekly","periodEnd":"2026-11-28","payDelayDays":0}`, testID(716), testID(799))); response.Code != http.StatusNotFound {
		t.Fatalf("unknown deposit account %d", response.Code)
	}
	if response := submit("worker", 716, 5, `"kind":"shift","shift":{}`); response.Code != http.StatusBadRequest {
		t.Fatalf("unknown field %d", response.Code)
	}

	// A salaried second employer with claim code 0 and a bonus pays independently into the same account.
	second := testID(750)
	ok(submit("worker", 751, 5, fmt.Sprintf(`"kind":"employment","employment":{"id":%q,"name":"Weekend Studio","accountId":%q,
		"payType":"salary","rates":[{"from":"2026-01-01","amount":"26000"}],"weeklyHours":"10","frequency":"semimonthly",
		"periodEnd":"2026-11-30","payDelayDays":0,"payDateRule":"previous_business_day","federalClaim":"0","provincialClaim":"0",
		"vacation":{"treatment":"none","percent":"0"},"holiday":{"eligible":false,"normalDays":[]},"deductions":[]}`, second, account)))
	ok(submit("worker", 752, 6, fmt.Sprintf(`"kind":"earning","earning":{"id":%q,"employmentId":%q,"payDate":"2026-12-15",
		"kind":"bonus","amount":"500","description":"Holiday bonus"}`, testID(753), second)))
	multi := forecast(`,"compareVersion":5`)
	var studio []forecastEvent
	for _, event := range multi.Events {
		if event.Kind == "paycheck" && event.SourceID == second {
			studio = append(studio, event)
		}
	}
	// Semimonthly cheques on Dec 15 (a Tuesday) and Dec 31; the bonus rides on the Dec 15 cheque.
	if len(studio) != 2 || studio[0].Date != "2026-12-15" || studio[0].Paycheck.Bonus != "500.00" ||
		studio[0].Paycheck.Gross != "1583.33" || studio[1].Paycheck.Bonus != "0.00" {
		t.Fatalf("second employer %+v", studio)
	}
	if causes := multi.Comparison.Causes; len(causes) != 2 || causes[0].Summary != "Bonus on 2026-12-15" || causes[1].Summary != "Weekend Studio" {
		t.Fatalf("causes %+v", causes)
	}

	// The Dec 18 deposit arrives: it is offered as a strong match, never applied automatically.
	var expected forecastEvent
	for _, event := range multi.Events {
		if event.Kind == "paycheck" && event.SourceID == job && event.Date == "2026-12-18" {
			expected = event
		}
	}
	deposit := testID(760)
	ok(submit("worker", 760, 7, fmt.Sprintf(`"kind":"income","accountId":%q,"description":"PAYROLL SYNTHETIC GROCER","amount":%q,"date":"2026-12-18"`,
		account, expected.Amount)))
	review := func() reviewResult {
		t.Helper()
		response := perform(h, http.MethodPost, "/v1/paycheques/review", "worker", `{"anchorDate":"2026-12-04"}`)
		ok(response)
		var result reviewResult
		if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	find := func(r reviewResult) paychequeReview {
		for _, p := range r.Paycheques {
			if p.EmploymentID == job && p.PayDate == "2026-12-18" {
				return p
			}
		}
		t.Fatalf("no Dec 18 paycheque in review %+v", r)
		return paychequeReview{}
	}
	candidate := find(review())
	if candidate.Status != "candidates" || candidate.Candidates[0].Confidence != "strong" || candidate.Candidates[0].EntryIDs[0] != deposit {
		t.Fatalf("candidate %+v", candidate)
	}
	beforeLink := forecast("")
	link := fmt.Sprintf(`"kind":"reconciliation","reconciliation":{"id":%q,"employmentId":%q,"periodEnd":%q,"decision":"matched","entryIds":[%q]}`,
		testID(761), job, candidate.PeriodEnd, deposit)
	ok(submit("worker", 761, 8, link))
	if reviewed := find(review()); reviewed.Status != "reconciled" || reviewed.Link.Difference != "0.00" {
		t.Fatalf("reconciled %+v", reviewed)
	}
	// The posted deposit stays as confirmed income and the estimate leaves the forecast: no double counting.
	afterLink := forecast("")
	for _, event := range afterLink.Events {
		if event.Kind == "paycheck" && event.SourceID == job && event.Date == "2026-12-18" {
			t.Fatalf("reconciled paycheque still forecast %+v", event)
		}
	}
	if net, _ := moneyMinor(expected.Amount); must(moneyMinor(beforeLink.EndingBalance))-must(moneyMinor(afterLink.EndingBalance)) != net {
		t.Fatalf("ending %s → %s should drop by the double-counted %s", beforeLink.EndingBalance, afterLink.EndingBalance, expected.Amount)
	}
	duplicate := strings.Replace(strings.Replace(link, testID(761), testID(762), 1), candidate.PeriodEnd, "2026-12-26", 1)
	if response := submit("worker", 762, 9, duplicate); response.Code != http.StatusBadRequest || !strings.Contains(response.Body.String(), "already reconciled") {
		t.Fatalf("deposit matched twice: %d %s", response.Code, response.Body.String())
	}

	// A reviewed statement is stored once; its year-to-date figures supersede estimates for later cheques.
	statement := fmt.Sprintf(`"kind":"statement","statement":{"id":%q,"employmentId":%q,"documentHash":%q,"source":"pdf",
		"periodEnd":"2026-12-12","payDate":"2026-12-18","gross":"320.00","net":%q,"cpp":"10.99","otherDeductions":%q,
		"ytd":{"asOf":"2026-12-18","pensionable":"80000.00","cpp":"4230.45","cpp2":"200.00","ei":"1123.07"}}`,
		testID(763), job, strings.Repeat("ab", 32), expected.Amount, wireMoney(32000-must(moneyMinor(expected.Amount))-1099))
	ok(submit("worker", 763, 9, statement))
	again := strings.Replace(statement, testID(763), testID(764), 1)
	if response := submit("worker", 764, 10, again); response.Code != http.StatusBadRequest {
		t.Fatalf("duplicate statement %d", response.Code)
	}
	reviewed := find(review())
	if reviewed.Statement == nil || reviewed.Statement.Lines[0].Name != "Gross pay" || reviewed.Statement.Lines[0].Flagged {
		t.Fatalf("statement comparison %+v", reviewed.Statement)
	}
	for _, event := range forecast("").Events {
		if event.Kind == "paycheck" && event.SourceID == job && event.Date > "2026-12-18" && event.Paycheck.CPP != "0.00" {
			t.Fatalf("CPP after a maximum statement %+v", event.Paycheck)
		}
	}

	// Multiverse: a pinned scenario keeps its baseline; a live one follows new records. Neither writes.
	current := func() wallet {
		var w wallet
		_ = json.Unmarshal(perform(h, http.MethodGet, "/v1/wallet", "worker", "").Body.Bytes(), &w)
		return w
	}
	start := current()
	scenario := func(id int, name, refresh string, base int64) string {
		return fmt.Sprintf(`"kind":"scenario","scenario":{"id":%q,"name":%q,"refresh":%q,"baseVersion":%d,"changes":[
			{"kind":"purchase","date":"2026-12-20","amount":"800","description":"Laptop"},
			{"kind":"loan","date":"2026-12-22","amount":"20000","downPayment":"2000","annualRate":"6.00","termMonths":60,"description":"Car"}]}`,
			testID(id), name, refresh, base)
	}
	ok(submit("worker", 770, start.Version, scenario(770, "Pinned car", "pinned", start.Version)))
	ok(submit("worker", 771, start.Version+1, scenario(771, "Live car", "live", start.Version)))
	evaluate := func() multiverseResult {
		t.Helper()
		response := perform(h, http.MethodPost, "/v1/multiverse/evaluate", "worker",
			fmt.Sprintf(`{"currency":"CAD","anchorDate":"2026-12-04","days":365,"scenarioIds":[%q,%q]}`, testID(770), testID(771)))
		ok(response)
		var result multiverseResult
		if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	initial := evaluate()
	pinned, live := initial.Branches[0], initial.Branches[1]
	if pinned.EvaluatedAt != start.Version || live.EvaluatedAt != start.Version+2 || pinned.Metrics.Debt == "0.00" ||
		len(pinned.Events) != 2+11 { // purchase, down payment and eleven car payments before the horizon ends
		t.Fatalf("branches %+v %+v", pinned.Metrics, len(pinned.Events))
	}
	ok(submit("worker", 772, start.Version+2, fmt.Sprintf(`"kind":"income","accountId":%q,"description":"Gift","amount":"100.00","date":"2026-12-01"`, account)))
	later := evaluate()
	if later.Branches[0].Metrics.EndingBalance != pinned.Metrics.EndingBalance {
		t.Fatalf("pinned scenario drifted: %s → %s", pinned.Metrics.EndingBalance, later.Branches[0].Metrics.EndingBalance)
	}
	if must(moneyMinor(later.Branches[1].Metrics.EndingBalance))-must(moneyMinor(live.Metrics.EndingBalance)) != 10000 {
		t.Fatalf("live scenario did not follow the new deposit: %s → %s", live.Metrics.EndingBalance, later.Branches[1].Metrics.EndingBalance)
	}
	finished := current()
	if len(finished.Entries) != len(start.Entries)+1 || len(finished.Plans.Scenarios) != 2 {
		t.Fatalf("scenarios changed the ledger: %d → %d entries", len(start.Entries), len(finished.Entries))
	}

	// Decision Lab: financing versus paying cash for the same car, from the same projection.
	response := perform(h, http.MethodPost, "/v1/decisions/evaluate", "worker", `{"currency":"CAD","anchorDate":"2026-12-04",
		"monthlyCosts":"150","decision":{"kind":"loan","date":"2026-12-22","amount":"20000","downPayment":"2000","annualRate":"6.00","termMonths":60,"description":"Car"}}`)
	ok(response)
	var decision decisionResult
	if err := json.Unmarshal(response.Body.Bytes(), &decision); err != nil {
		t.Fatal(err)
	}
	finance, cash := decision.Options[0], decision.Options[1]
	if finance.Name != "Finance" || cash.Name != "Pay cash" || cash.Impact.Immediate != "-20150.00" || finance.Impact.Immediate != "-2150.00" {
		t.Fatalf("decision options %+v / %+v", finance.Impact, cash.Impact)
	}
	if finance.Branch.Metrics.Debt == "0.00" || cash.Branch.Metrics.Debt != "0.00" || finance.Impact.WorkMinutes <= 0 {
		t.Fatalf("decision metrics %+v %+v", finance.Branch.Metrics, finance.Impact)
	}

	// Inbox and Sentinel: a possible duplicate appears once, a dismissal syncs, and a new revision
	// reruns only the rules that read the changed kind of record.
	inbox := func() inboxResult {
		t.Helper()
		response := perform(h, http.MethodPost, "/v1/inbox", "worker", `{"anchorDate":"2026-12-04"}`)
		ok(response)
		var result inboxResult
		if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	v := current().Version
	charge := func(id int, version int64, date string) {
		ok(submit("worker", id, version, fmt.Sprintf(`"kind":"expense","accountId":%q,"description":"Corner Café","amount":"6.25","date":%q`, account, date)))
	}
	charge(780, v, "2026-12-02")
	charge(781, v+1, "2026-12-03")
	duplicateOf := func(r inboxResult) *finding {
		for i := range r.Findings {
			if r.Findings[i].Rule == "duplicate_charge" {
				return &r.Findings[i]
			}
		}
		return nil
	}
	found := duplicateOf(inbox())
	if found == nil || found.Status != "open" || len(found.Records) != 2 || found.Confidence != "possible" {
		t.Fatalf("duplicate finding %+v", found)
	}
	runs := sentinelResults.runs
	if again := inbox(); duplicateOf(again) == nil || sentinelResults.runs != runs {
		t.Fatalf("an unchanged wallet reran %d rules", sentinelResults.runs-runs)
	}
	ok(submit("worker", 782, v+2, fmt.Sprintf(`"kind":"alert","alert":{"fingerprint":%q,"status":"dismissed"}`, found.Fingerprint)))
	if dismissed := duplicateOf(inbox()); dismissed == nil || dismissed.Status != "dismissed" {
		t.Fatalf("dismissal %+v", dismissed)
	}
	// The alert decision is a settings change: no rule reads it, so no rule reran.
	if sentinelResults.runs != runs {
		t.Fatalf("a dismissal reran %d rules", sentinelResults.runs-runs)
	}
	ok(submit("worker", 783, v+3, `"kind":"shift","shifts":[`+shift(784, "2026-12-07")+`]`))
	inbox()
	if reran := sentinelResults.runs - runs; reran != 5 {
		t.Fatalf("a shift change reran %d rules, want the 5 that read plans", reran)
	}

	// Autopilot: a dry run previews, a real run writes once, and reruns from any device do nothing.
	autopilot := func(dry bool) autopilotResult {
		t.Helper()
		response := perform(h, http.MethodPost, "/v1/autopilot/run", "worker", fmt.Sprintf(`{"anchorDate":"2026-12-04","dryRun":%t}`, dry))
		ok(response)
		var result autopilotResult
		if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	v = current().Version
	ok(submit("worker", 790, v, fmt.Sprintf(`"kind":"automation","automation":{"id":%q,"name":"Payday split","enabled":true,
		"trigger":{"kind":"paycheque_reconciled"},"conditions":[],"actions":[
		{"kind":"allocate","envelope":"Emergency fund","mode":"percent","amount":"10"},{"kind":"summary"}]}`, testID(790))))
	ok(submit("worker", 791, v+1, fmt.Sprintf(`"kind":"automation","automation":{"id":%q,"name":"Coffee","enabled":true,
		"trigger":{"kind":"transaction_recorded"},"conditions":[{"field":"description","op":"contains","value":"corner cafe"}],
		"actions":[{"kind":"categorize","category":"Coffee"}]}`, testID(791))))
	preview := autopilot(true)
	if len(preview.Runs) != 3 || current().Version != v+2 {
		t.Fatalf("dry run %+v wrote or missed runs", preview.Runs)
	}
	done := autopilot(false)
	if len(done.Runs) != 3 || len(done.History) != 3 || done.WalletVersion != v+3 {
		t.Fatalf("run %+v", done)
	}
	var allocated string
	for _, e := range done.Envelopes {
		if e.Name == "Emergency fund" {
			allocated = e.Amount
		}
	}
	if want := wireMoney((must(moneyMinor(expected.Amount)) + 5) / 10); allocated != want {
		t.Fatalf("envelope %s, want 10%% of the deposit %s", allocated, want)
	}
	if again := autopilot(false); len(again.Runs) != 0 || again.WalletVersion != v+3 {
		t.Fatalf("rerun executed %d runs", len(again.Runs))
	}
	// Categorizing writes no ledger entry, so the transaction rule cannot trigger itself.
	if len(current().Entries) != len(start.Entries)+3 {
		t.Fatalf("Autopilot created ledger entries")
	}
	// A disabled rule can be previewed by name but never runs.
	ok(submit("worker", 793, v+3, fmt.Sprintf(`"kind":"automation","automation":{"id":%q,"name":"Draft","enabled":false,
		"trigger":{"kind":"transaction_recorded"},"conditions":[],"actions":[{"kind":"inbox_item","title":"Recorded"}]}`, testID(793))))
	named := perform(h, http.MethodPost, "/v1/autopilot/run", "worker", fmt.Sprintf(`{"anchorDate":"2026-12-04","dryRun":true,"automationId":%q}`, testID(793)))
	var draftPreview autopilotResult
	_ = json.Unmarshal(named.Body.Bytes(), &draftPreview)
	if len(draftPreview.Runs) == 0 || len(autopilot(false).Runs) != 0 {
		t.Fatalf("disabled rule preview %d runs", len(draftPreview.Runs))
	}
	v++
	forged := `"kind":"autopilot","runs":[{"id":"x","automationId":"y","status":"succeeded","records":[]}]`
	if response := submit("worker", 792, v+3, forged); response.Code != http.StatusBadRequest {
		t.Fatalf("a client wrote Autopilot runs directly: %d", response.Code)
	}
	var autopilotPage walletFeed
	_ = json.Unmarshal(perform(h, http.MethodGet, fmt.Sprintf("/v1/wallet/feed?after=%d", v), "worker", "").Body.Bytes(), &autopilotPage)
	if autopilotPage.PlanChanges != 3 {
		t.Fatalf("feed accounted %d of 3 Autopilot and automation revisions", autopilotPage.PlanChanges)
	}
	beforePostings := current()
	base := beforePostings.Version
	ok(submit("worker", 820, base, `"kind":"account","accountKind":"savings","name":"Reserve","amount":"0.00"`))
	ok(submit("worker", 821, base+1, fmt.Sprintf(`"kind":"transfer","accountId":%q,"counterpartyId":%q,"amount":"7.31","date":"2026-12-04","description":"Move"`, account, testID(820))))
	ok(submit("worker", 822, base+2, fmt.Sprintf(`"kind":"expense","accountId":%q,"amount":"1.09","date":"2026-12-04","description":"Lunch"`, account)))
	ok(submit("worker", 823, base+3, fmt.Sprintf(`"kind":"reverse","entryId":%q,"date":"2026-12-04"`, testID(822))))
	ok(submit("worker", 824, base+4, fmt.Sprintf(`"kind":"goal","goal":{"id":%q,"name":"Buffer","target":"20.00","startDate":"2026-12-04","deadline":"2027-01-30","priority":1,"strategy":"weekly","amount":"10.00"}`, testID(824))))
	afterPostings := current()
	sequence := replay(base, base+5).Events
	if sequence[1].Forecast.Change != "0.00" || sequence[1].Impacts[0].Change != "-7.31" || sequence[1].Impacts[1].Change != "7.31" || sequence[2].Forecast.Change != "-1.09" || sequence[3].Forecast.Change != "1.09" || sequence[4].Forecast.Change != "0.00" || sequence[4].Impacts[len(sequence[4].Impacts)-1].After != "20.00" || current().Version != afterPostings.Version {
		t.Fatal(sequence)
	}
	pulse := func(token string) pulseResult {
		t.Helper()
		response := perform(h, http.MethodPost, "/v1/pulse", token, `{"anchorDate":"2026-12-04"}`)
		ok(response)
		var data pulseResult
		if err := json.Unmarshal(response.Body.Bytes(), &data); err != nil || len(data.Indicators) != 7 || data.GeneratedAt.IsZero() {
			t.Fatal(err, response.Body.String())
		}
		return data
	}
	report := pulse("worker")
	liquid := report.Indicators[0].Points
	if report.WalletVersion != afterPostings.Version || len(liquid) != 8 || liquid[4].Value != liquid[6].Value || liquid[5].Value != sequence[2].Impacts[1].After || report.Indicators[5].Points[7].Value != "20.00" || current().Version != afterPostings.Version {
		t.Fatal(liquid, report.Indicators[5])
	}
	otherPulse := pulse("intruder")
	if otherPulse.WalletVersion != 1 || otherPulse.Indicators[0].Points[1].Value != "" || otherPulse.Indicators[5].MilestoneID != "" {
		t.Fatal("tenant or currency leak", otherPulse)
	}
	ok(submit("intruder", 841, 1, `"kind":"account","accountKind":"cash","name":"Cash","amount":"10.00","date":"2026-09-06"`))
	ok(submit("intruder", 842, 2, `"kind":"account","accountKind":"credit","name":"Card","amount":"-9.99","date":"2026-10-01"`))
	ok(submit("intruder", 843, 3, `"kind":"account","accountKind":"credit","name":"Prepaid","amount":"50.00","date":"2026-10-02"`))
	for i, date := range []string{"2026-09-06", "2026-10-06", "2026-11-05"} {
		ok(submit("intruder", 844+i, int64(4+i), fmt.Sprintf(`"kind":"income","accountId":%q,"amount":"10.00","date":%q,"description":"Pay"`, testID(841), date)))
	}
	ok(submit("intruder", 847, 7, fmt.Sprintf(`"kind":"expense","accountId":%q,"amount":"9.91","date":"2026-12-03","description":"Food"`, testID(842))))
	ok(submit("intruder", 848, 8, fmt.Sprintf(`"kind":"reverse","entryId":%q,"date":"2026-12-04"`, testID(847))))
	m := pulse("intruder").Indicators
	if m[2].Points[7].Value != "0.00" || m[2].Points[7].State != "healthy" || m[3].Points[6].Value != "9.91" || m[3].Points[6].State != "caution" || m[3].Points[7].Value != "0.00" || m[4].Points[6].Value != "19.90" || m[4].Points[7].Value != "9.99" {
		t.Fatal(m[2:5])
	}
	readReplay := func(token, req string) replayPage {
		t.Helper()
		response := perform(h, http.MethodPost, "/v1/replay", token, req)
		ok(response)
		var data replayPage
		if err := json.Unmarshal(response.Body.Bytes(), &data); err != nil {
			t.Fatal(err)
		}
		return data
	}
	latest := readReplay("worker", "{}")
	if latest.WalletVersion != afterPostings.Version || len(latest.Frames) != 8 {
		t.Fatal("missing revisions")
	}
	purchase := latest.Frames[5]
	if purchase.Event.Forecast.Change != "-1.09" || purchase.Values["cash"] != purchase.Indicators[0].Points[0].Value || purchase.Values["forecast"] != purchase.Event.Forecast.After || purchase.Actual != "" || len(purchase.Nodes) == 0 || len(purchase.Milestones) == 0 {
		t.Fatal("inconsistent position", purchase.Values, purchase.Event.Forecast)
	}
	req := fmt.Sprintf(`{"toVersion":%d}`, base+3)
	if perform(h, http.MethodPost, "/v1/replay", "intruder", req).Code != http.StatusConflict || perform(h, http.MethodPost, "/v1/replay", "worker", `{"throughDate":"2026-01-01","toVersion":2}`).Code != 400 {
		t.Fatal("invalid replay range accepted")
	}
	for _, invalid := range []string{`{"toVersion":0}`, `{"throughDate":"9999-12-31"}`, `{"throughDate":"2026-02-29"}`} {
		if perform(h, http.MethodPost, "/v1/replay", "worker", invalid).Code != http.StatusBadRequest {
			t.Fatal("invalid replay cursor", invalid)
		}
	}
	other := readReplay("intruder", "{}")
	if other.WalletVersion != 9 || other.Frames[6].Values["debt"] != "19.90" || other.Frames[7].Values["debt"] != "9.99" || len(readReplay("worker", `{"throughDate":"2000-01-01"}`).Frames) != 0 || current().Version != afterPostings.Version {
		t.Fatal("unexpected history or write")
	}
	// A later backdated deposit must not enter a previously reconstructed estimate.
	ok(submit("worker", 850, afterPostings.Version, fmt.Sprintf(`"kind":"income","accountId":%q,"amount":"17.42","date":"2026-12-02","description":"Late import"`, account)))
	againPage := readReplay("worker", req)
	if !reflect.DeepEqual(againPage.Frames[7], purchase) {
		t.Fatal("past position changed")
	}
	ctx := context.Background()
	tx, err := (walletStore{pool: pool}).begin(ctx, testID(701), pgx.TxOptions{AccessMode: pgx.ReadOnly})
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	if seen, err := observedCash(ctx, tx, testID(701), afterPostings.Version, againPage.WalletVersion, "2026-12-02"); err != nil || seen != "" {
		t.Fatal("late entry leaked into observation", seen, err)
	}
	if seen, err := observedCash(ctx, tx, testID(701), afterPostings.Version, againPage.WalletVersion, purchase.Date); err != nil || seen != readReplay("worker", "{}").Frames[7].Values["cash"] {
		t.Fatal("wrong observed cash", seen, err)
	}
}
