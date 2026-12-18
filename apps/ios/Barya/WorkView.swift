import SwiftUI

struct WorkView: View {
    let store: WalletStore
    @Binding var route: WorkRoute?
    @State private var selectedID: UUID?
    @State private var sheet: Sheet?
    @State private var removing: Employment?
    @State private var forecast: Forecast?
    @State private var problem: String?
    @State private var feedback = 0

    private enum Sheet: Identifiable {
        case newEmployment, editEmployment, shift, earning
        var id: Self { self }
    }

    private var employments: [Employment] { store.local.effectiveEmployments }
    private var employment: Employment? { employments.first { $0.id == selectedID } ?? employments.first }
    private var pending: Set<UUID> { store.local.pendingRecordIDs }

    var body: some View {
        Group {
            if let wallet = store.wallet {
                content(wallet)
            } else {
                WalletUnavailable(store: store)
            }
        }
        .navigationTitle("Work")
        .navigationDestination(item: $route) { route in
            switch route {
            case .review: PaychequeReviewView(store: store)
            case .calendar: CalendarImportView(store: store, employmentId: employment?.id)
            case .statement(let file): StatementImportView(store: store, sharedFile: file)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add shift", systemImage: "plus") { sheet = .shift }
                    .disabled(employment == nil)
            }
        }
        .sheet(item: $sheet) { item in
            Group {
                switch item {
                case .newEmployment, .editEmployment:
                    if let wallet = store.wallet {
                        EmploymentForm(wallet: wallet, existing: item == .editEmployment ? employment : nil) { mutation in
                            let saved = save(mutation)
                            if saved { selectedID = mutation.employment?.id }
                            return saved
                        }
                    }
                case .shift:
                    if let employment { ShiftForm(employment: employment, save: save) }
                case .earning:
                    if let employment { EarningForm(employment: employment, save: save) }
                }
            }
            .orbitalSheet()
        }
        .confirmationDialog("Remove \(removing?.name ?? "employer")?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { job in
            Button("Remove employer", role: .destructive) {
                _ = save(Mutation(kind: .retire, retire: .init(kind: .employment, id: job.id)))
                if selectedID == job.id { selectedID = nil }
            }
        } message: { _ in
            Text("Its paycheques leave your forecast. Earlier wallet revisions keep its history.")
        }
        .sensoryFeedback(.success, trigger: feedback)
        .task(id: store.wallet?.version) { await loadPaycheques() }
        .refreshable {
            await store.sync()
            await loadPaycheques()
        }
    }

    private func content(_ wallet: Wallet) -> some View {
        List {
            if let employment {
                payPeriod(employment)
                Section {
                    WorkSessionPanel(store: store, employment: employment)
                } header: {
                    Text("Work session")
                }
                .orbitalRows()
                Section {
                    DisclosureGroup("Cost in time") {
                        CostInTimeCard(rate: forecast.flatMap { CostInTime.rate($0.events) }, prominent: true)
                            .padding(.vertical, 4)
                    }
                }
                .orbitalRows()
                employers
                terms(employment, wallet)
                shifts(employment)
                earnings(employment)
                paycheques(employment)
                Section("Pay records") {
                    Button("Review paycheques", systemImage: "checklist") { route = .review }
                    Button("Import pay statement", systemImage: "doc.text.viewfinder") { route = .statement(nil) }
                    Button("Import from Calendar", systemImage: "calendar.badge.plus") { route = .calendar }
                }
                .orbitalRows()
            } else {
                Section {
                    Text("Add your employer, pay schedule and rate. Barya estimates each paycheque from the shifts you record.")
                        .foregroundStyle(BaryaTokens.muted)
                    Button("Set up employment", systemImage: Mutation.Kind.employment.icon) { sheet = .newEmployment }
                        .disabled(!wallet.accounts.contains { $0.currency == .CAD && $0.kind != .credit })
                } footer: {
                    Text("Paycheques deposit into a CAD cash, chequing or savings account.")
                }
                .orbitalRows()
            }
        }
        .orbitalList()
    }

    /// The selected employer's current pay period: the track, then hours, gross, deductions and net.
    private func payPeriod(_ job: Employment) -> some View {
        let check = forecast?.events.compactMap(\.paycheck).first { $0.employmentId == job.id }
        return Section {
            EnamelPane(style: .copper, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(job.name).font(.title2.weight(.semibold)).tracking(-0.6)
                        Text(rateSummary(job)).font(.caption.monospacedDigit()).foregroundStyle(BaryaTokens.enamelInstrument)
                    }
                    Spacer()
                    // The frame and shape sit inside the label: a borderless button hit-tests its label, not frames around it.
                    Button { sheet = .editEmployment } label: {
                        Label("Edit employment", systemImage: "pencil").labelStyle(.iconOnly)
                            .frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .buttonStyle(.borderless)
                    .background(BaryaTokens.surfaceRaised, in: Circle())
                }
                if let check {
                    PayPeriodTrack(paycheck: check, shifts: store.local.effectiveShifts.filter { $0.employmentId == job.id },
                                   zone: TimeZone(identifier: job.timezone) ?? .current, now: .now)
                    Divider()
                    PayReadout(paycheck: check)
                } else if let problem {
                    Text(problem).foregroundStyle(BaryaTokens.negative)
                } else {
                    Text(forecast == nil ? "Estimating this pay period" : "No paycheque in the next 60 days. Record shifts to estimate pay.")
                        .foregroundStyle(BaryaTokens.muted)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } header: {
            HStack(spacing: 6) {
                Text("This pay period")
                if check != nil { UnitTag("Est") }
            }
        }
    }

    private var employers: some View {
        Section {
            ForEach(employments) { job in
                Button {
                    selectedID = job.id
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.name).foregroundStyle(BaryaTokens.text)
                            Text(rateSummary(job)).font(.caption).foregroundStyle(BaryaTokens.muted).monospacedDigit()
                        }
                        Spacer()
                        if pending.contains(job.id) { PendingBadge() }
                        if job.id == employment?.id {
                            Image(systemName: "checkmark").foregroundStyle(BaryaTokens.primary).accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityAddTraits(job.id == employment?.id ? .isSelected : [])
                .swipeActions {
                    Button("Remove", systemImage: "trash", role: .destructive) { removing = job }
                }
            }
            Button("Add employer", systemImage: "plus.circle") { sheet = .newEmployment }
        } header: {
            Text("Employers")
        } footer: {
            Text("Select an employer to see its shifts and paycheques.")
        }
        .orbitalRows()
    }

    private func terms(_ job: Employment, _ wallet: Wallet) -> some View {
        let today = ledgerDay(.now)
        let upcoming = job.rates.first { $0.from > today }
        return Section("Terms") {
            LabeledContent(job.payType == .hourly ? "Hourly rate" : "Annual salary") {
                Figure(CostInTime.cents(job.rate(on: today) ?? "0") ?? 0)
            }
            if let upcoming {
                LabeledContent("From \(displayDay(upcoming.from))") { Figure(CostInTime.cents(upcoming.amount) ?? 0) }
            }
            LabeledContent("Pay schedule", value: "\(job.frequency.title), paid \(job.payDelayDays) days after period end")
            LabeledContent("Vacation pay", value: job.vacation.treatment == .none ? "None"
                           : "\(job.vacation.percent)% \(job.vacation.treatment == .perCheque ? "on each cheque" : "accrued")")
            LabeledContent("Tax claim", value: claimSummary(job))
            if !job.deductions.isEmpty {
                LabeledContent("Deductions", value: job.deductions.map(\.name).formatted(.list(type: .and)))
            }
            LabeledContent("Deposits to", value: wallet.accounts.first { $0.id == job.accountId }?.name ?? "Account not yet synced")
        }
        .orbitalRows()
    }

    private func shifts(_ job: Employment) -> some View {
        let rows = store.local.effectiveShifts.filter { $0.employmentId == job.id }.sorted { ($0.date, $0.start) < ($1.date, $1.start) }
        return Section {
            if rows.isEmpty {
                Text("No shifts recorded").foregroundStyle(BaryaTokens.muted)
            }
            ForEach(rows) { shift in
                ShiftRow(shift: shift, pending: pending.contains(shift.id))
                    .swipeActions {
                        if !pending.contains(shift.id) {
                            Button("Remove", systemImage: "trash", role: .destructive) {
                                _ = save(Mutation(kind: .retire, retire: .init(kind: .shift, id: shift.id)))
                            }
                        }
                    }
            }
            Button("Add shift", systemImage: "plus.circle") { sheet = .shift }
        } header: {
            Text("Shifts")
        } footer: {
            Text("Swipe a confirmed shift to remove it.")
        }
        .orbitalRows()
    }

    private func earnings(_ job: Employment) -> some View {
        let rows = store.local.effectiveEarnings.filter { $0.employmentId == job.id }.sorted { $0.payDate < $1.payDate }
        return Section {
            ForEach(rows) { earning in
                LabeledContent {
                    Figure(CostInTime.cents(earning.amount) ?? 0)
                } label: {
                    HStack {
                        Text(earning.description.flatMap { $0.isEmpty ? nil : $0 } ?? earning.kind.title)
                        if pending.contains(earning.id) { PendingBadge() }
                    }
                    Text("\(earning.kind.title) · paid with the cheque on or after \(displayDay(earning.payDate))")
                }
                .swipeActions {
                    if !pending.contains(earning.id) {
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            _ = save(Mutation(kind: .retire, retire: .init(kind: .earning, id: earning.id)))
                        }
                    }
                }
            }
            Button("Add bonus", systemImage: Mutation.Kind.earning.icon) { sheet = .earning }
        } header: {
            Text("Bonuses and other pay")
        } footer: {
            Text("Taxed with the CRA bonus method on the next cheque. Swipe to remove.")
        }
        .orbitalRows()
    }

    @ViewBuilder private func paycheques(_ job: Employment) -> some View {
        let checks = forecast?.events.compactMap(\.paycheck).filter { $0.employmentId == job.id } ?? []
        Section {
            if let problem {
                Text(problem).foregroundStyle(BaryaTokens.negative)
            } else if forecast == nil {
                // A spinner here makes SwiftUI render on its async thread, where the main-actor color tokens trap.
                Text("Estimating paycheques").foregroundStyle(BaryaTokens.muted)
            } else if checks.isEmpty {
                Text("No paycheques in the next 60 days. Record shifts to estimate pay.").foregroundStyle(BaryaTokens.muted)
            }
            ForEach(checks) { check in
                NavigationLink {
                    PaychequeDetail(paycheck: check, employer: job.name)
                } label: {
                    LabeledContent {
                        Figure(CostInTime.cents(check.net) ?? 0, scale: .emphasis)
                    } label: {
                        Text(displayDay(check.payDate))
                        Label("Estimated net pay", systemImage: Forecast.Basis.estimated.icon)
                    }
                }
                .accessibilityIdentifier("paycheque-row")
            }
        } header: {
            Text("Upcoming paycheques")
        } footer: {
            Text("Estimated from your shifts and terms, not payroll statements.")
        }
        .orbitalRows()
    }

    private func rateSummary(_ job: Employment) -> String {
        let rate = Money.label(job.rate(on: ledgerDay(.now)) ?? "0", currency: .CAD)
        return job.payType == .hourly ? "\(rate) per hour" : "\(rate) per year"
    }

    private func claimSummary(_ job: Employment) -> String {
        if job.federalClaim.flatMap(Money.decimal) == 0 { return "Claim code 0" }
        return job.federalClaim == nil && job.provincialClaim == nil ? "Basic personal amount" : "Custom TD1 amounts"
    }

    private func loadPaycheques() async {
        guard store.wallet?.plans.employments.isEmpty == false else { return }
        do {
            forecast = try await store.forecast(ForecastRequest(currency: .CAD, anchorDate: ledgerDay(.now), days: 60))
            problem = nil
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func save(_ mutation: Mutation) -> Bool {
        guard store.enqueue(mutation) else { return false }
        feedback += 1
        Task { await store.sync() }
        return true
    }
}

/// Destinations inside Work, reachable from its rows and from other parts of the app.
enum WorkRoute: Hashable {
    case review, calendar
    case statement(URL?)
}

struct PendingBadge: View {
    var body: some View {
        Label("Pending", systemImage: "clock.arrow.circlepath").font(.caption).foregroundStyle(BaryaTokens.pending)
    }
}

private struct ShiftRow: View {
    let shift: Shift
    let pending: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(displayDay(shift.date)).monospacedDigit()
                if shift.source != "manual" {
                    Image(systemName: "calendar").font(.caption).foregroundStyle(BaryaTokens.muted).accessibilityLabel("Imported")
                }
                if pending {
                    Spacer()
                    PendingBadge()
                }
            }
            Text("\(shift.start) to \(shift.end)\(shift.end <= shift.start ? " next day" : "") · \(shift.breakMinutes) min unpaid break")
                .font(.caption).foregroundStyle(BaryaTokens.muted).monospacedDigit()
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

struct PaychequeDetail: View {
    let paycheck: Forecast.Paycheck
    let employer: String

    var body: some View {
        Form {
            Section {
                Label("Estimate, not a payroll statement", systemImage: Forecast.Basis.estimated.icon)
                    .foregroundStyle(BaryaTokens.pending)
                PaycheckBreakdown(paycheck: paycheck, currency: .CAD)
            } header: {
                Text(employer)
            } footer: {
                Text("Compare it with your statement in Review paycheques.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(BaryaTokens.canvas)
        .navigationTitle("Estimated paycheque")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Every server-calculated paycheque line, shown exactly as received.
struct PaycheckBreakdown: View {
    let paycheck: Forecast.Paycheck
    let currency: Currency

    var body: some View {
        LabeledContent("Pay date", value: displayDay(paycheck.payDate))
        if paycheck.scheduledPayDate != paycheck.payDate {
            LabeledContent("Scheduled for", value: displayDay(paycheck.scheduledPayDate))
        }
        LabeledContent("Pay period", value: "\(displayDay(paycheck.periodStart)) to \(displayDay(paycheck.periodEnd))")
        LabeledContent("Shifts", value: String(paycheck.shiftCount))
        LabeledContent("Regular hours", value: hours(paycheck.regularMinutes))
        LabeledContent("Overtime hours", value: hours(paycheck.overtimeMinutes))
        LabeledContent("Hours on general holidays", value: hours(paycheck.holidayMinutes))
        amount("Wages", paycheck.wages)
        amount("General holiday pay", paycheck.holidayPay)
        amount("Vacation pay", paycheck.vacationPay)
        amount("Bonus and other pay", paycheck.bonus)
        amount("Gross pay", paycheck.gross)
        amount("CPP", paycheck.cpp)
        amount("CPP2", paycheck.cpp2)
        amount("EI", paycheck.ei)
        amount("Federal tax", paycheck.federalTax)
        amount("Provincial tax", paycheck.provincialTax)
        ForEach(Array(paycheck.deductions.enumerated()), id: \.offset) { _, line in
            amount("\(line.name) (\(line.timing.title.lowercased()))", line.amount)
        }
        LabeledContent {
            Text(Money.label(paycheck.net, currency: currency)).monospacedDigit().fontWeight(.semibold)
        } label: {
            Text("Estimated net pay").fontWeight(.semibold)
        }
        amount("Vacation pay accrued, not paid", paycheck.vacationAccrued)
        if !paycheck.holidays.isEmpty {
            LabeledContent("General holidays", value: paycheck.holidays.map(displayDay).formatted(.list(type: .and)))
        }
        LabeledContent("Payroll rules", value: paycheck.rules == "unsupported" ? "Unpublished, no deductions estimated" : paycheck.rules)
    }

    private func amount(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(Money.label(value, currency: currency)).monospacedDigit() }
    }

    private func hours(_ minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, zeroValueUnits: .show(length: 1)))
    }
}

/// The employment terms editor. Validation mirrors the API so a draft is not rejected after it leaves the device.
struct EmploymentForm: View {
    let wallet: Wallet
    let existing: Employment?
    let save: (Mutation) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var accountId: UUID?
    @State private var payType = Employment.PayType.hourly
    @State private var rates = [RateRow(amount: "", from: Calendar.current.date(
        from: DateComponents(year: Calendar.current.component(.year, from: .now), month: 1, day: 1)) ?? .now)]
    @State private var weeklyHours = ""
    @State private var frequency = Employment.Frequency.biweekly
    @State private var periodEnd = Date.now
    @State private var payDelay = 5
    @State private var payDateRule = Employment.PayDateRule.exact
    @State private var vacationTreatment = Employment.Vacation.Treatment.none
    @State private var vacation = "4"
    @State private var holidayEligible = false
    @State private var normalDays: Set<Int> = []
    @State private var federalClaim = ""
    @State private var provincialClaim = ""
    @State private var deductions: [DeductionRow] = []

    struct RateRow: Identifiable {
        let id = UUID()
        var amount: String
        var from: Date
    }

    struct DeductionRow: Identifiable {
        let id = UUID()
        var name = ""
        var kind = Employment.Deduction.Kind.fixed
        var amount = ""
        var timing = Employment.Deduction.Timing.pretax
    }

    private var deposits: [Account] { wallet.accounts.filter { $0.currency == .CAD && $0.kind != .credit } }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let result = EmploymentDraft.build(
            id: existing?.id, name: trimmedName, accountId: deposits.contains { $0.id == accountId } ? accountId : nil,
            payType: payType, rates: rates.map { ($0.amount, ledgerDay($0.from)) }, weeklyHours: weeklyHours,
            frequency: frequency, periodEnd: ledgerDay(periodEnd), payDelay: payDelay, payDateRule: payDateRule,
            vacation: vacationTreatment, percent: vacation, holidayEligible: holidayEligible, normalDays: normalDays,
            federalClaim: federalClaim, provincialClaim: provincialClaim,
            deductions: deductions.map { ($0.name, $0.kind, $0.amount, $0.timing) }, keeping: existing)
        NavigationStack {
            Form {
                Section("Employer") {
                    TextField("Employer name", text: $name).accessibilityIdentifier("employer-name")
                    Picker("Deposit account", selection: $accountId) {
                        Text("Select account").tag(UUID?.none)
                        ForEach(deposits) { account in Text(account.name).tag(Optional(account.id)) }
                    }
                }
                pay
                schedule
                vacationAndHolidays
                taxClaims
                deductionRows
                if case .failure(let problem) = result, !name.isEmpty {
                    Section {
                        Label(problem.message, systemImage: "exclamationmark.circle").foregroundStyle(BaryaTokens.negative)
                    }
                }
            }
            .navigationTitle(existing == nil ? Mutation.Kind.employment.title : "Edit employment")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if case .success(let employment) = result, save(Mutation(kind: .employment, employment: employment)) { dismiss() }
                    }
                    .disabled((try? result.get()) == nil)
                    .accessibilityIdentifier("save-employment")
                }
            }
            .onAppear(perform: load)
        }
    }

    private var pay: some View {
        Section {
            Picker("Pay type", selection: $payType) {
                ForEach(Employment.PayType.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            ForEach($rates) { $row in
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent(payType == .hourly ? "Hourly rate" : "Annual salary") {
                        HStack {
                            TextField("0.00", text: $row.amount)
                                .keyboardType(.decimalPad).monospacedDigit().multilineTextAlignment(.trailing)
                                .accessibilityIdentifier(row.id == rates.first?.id ? "hourly-rate" : "rate-change")
                            Text("CAD").font(.caption.monospaced()).foregroundStyle(BaryaTokens.muted)
                        }
                    }
                    DatePicker(row.id == rates.first?.id ? "In effect from" : "New rate from", selection: $row.from, displayedComponents: .date)
                        .font(.subheadline)
                }
            }
            .onDelete { offsets in if rates.count > offsets.count { rates.remove(atOffsets: offsets) } }
            if rates.count < 50 {
                Button("Add rate change", systemImage: "plus.circle") {
                    rates.append(RateRow(amount: "", from: Calendar.current.date(byAdding: .day, value: 14, to: .now) ?? .now))
                }
            }
            LabeledContent("Weekly hours") {
                HStack {
                    TextField(payType == .salary ? "Required" : "Optional", text: $weeklyHours)
                        .keyboardType(.decimalPad).monospacedDigit().multilineTextAlignment(.trailing)
                    Text("h").foregroundStyle(BaryaTokens.muted)
                }
            }
        } header: {
            Text("Pay")
        } footer: {
            Text(payType == .hourly
                 ? "Hourly pay uses the rate in effect on each worked day. Swipe a rate to remove it."
                 : "Salary uses the rate in effect on each period end. Weekly hours measure time for overtime and holiday pay.")
        }
    }

    private var schedule: some View {
        Section {
            Picker("Pay frequency", selection: $frequency) {
                ForEach(Employment.Frequency.allCases) { Text($0.title).tag($0) }
            }
            DatePicker("Recent period end", selection: $periodEnd, displayedComponents: .date)
            Stepper(value: $payDelay, in: 0...31) { Text("Paid \(payDelay) days after period end") }
            Picker("Weekend or holiday pay date", selection: $payDateRule) {
                ForEach(Employment.PayDateRule.allCases) { Text($0.title).tag($0) }
            }
            LabeledContent("Province", value: "Alberta")
        } header: {
            Text("Schedule")
        } footer: {
            Text("Choose the last day of any recent pay period, and how your employer moves a pay date that falls on a weekend or Alberta general holiday.")
        }
    }

    private var vacationAndHolidays: some View {
        Section {
            Picker("Vacation pay", selection: $vacationTreatment) {
                ForEach(Employment.Vacation.Treatment.allCases) { Text($0.title).tag($0) }
            }
            if vacationTreatment != .none {
                LabeledContent("Percent of wages") {
                    HStack {
                        TextField("4", text: $vacation).keyboardType(.decimalPad).monospacedDigit().multilineTextAlignment(.trailing)
                            .accessibilityLabel("Vacation pay percent")
                        Text("%").foregroundStyle(BaryaTokens.muted)
                    }
                }
            }
            Toggle("Eligible for general holiday pay", isOn: $holidayEligible)
            if holidayEligible {
                DisclosureGroup {
                    ForEach(0..<7, id: \.self) { day in
                        Toggle(Calendar.current.weekdaySymbols[day], isOn: Binding(
                            get: { normalDays.contains(day) },
                            set: { on in if on { normalDays.insert(day) } else { normalDays.remove(day) } }
                        ))
                    }
                } label: {
                    LabeledContent("Normal work days", value: normalDays.isEmpty ? "None"
                                   : normalDays.sorted().map { Calendar.current.shortWeekdaySymbols[$0] }.joined(separator: ", "))
                }
            }
        } header: {
            Text("Vacation and holidays")
        } footer: {
            Text("Vacation pay is a percentage of wages including general holiday pay. A general holiday on a normal work day earns an average daily wage.")
        }
    }

    private var taxClaims: some View {
        Section {
            LabeledContent("Federal TD1") {
                TextField("Basic amount", text: $federalClaim).keyboardType(.decimalPad).monospacedDigit()
                    .multilineTextAlignment(.trailing).accessibilityIdentifier("federal-claim")
                    .accessibilityLabel("Federal TD1 claim amount")
            }
            LabeledContent("Alberta TD1AB") {
                TextField("Basic amount", text: $provincialClaim).keyboardType(.decimalPad).monospacedDigit()
                    .multilineTextAlignment(.trailing).accessibilityLabel("Alberta TD1AB claim amount")
            }
            Button("This is a second job (claim code 0)", systemImage: "person.2") {
                federalClaim = "0"
                provincialClaim = "0"
            }
        } header: {
            Text("Tax claims (TD1)")
        } footer: {
            Text("Leave blank to use the basic personal amounts (claim code 1). If another employer already applies your personal amounts, your TD1 for this job is usually claim code 0: enter 0 so tax is withheld from all of this pay. Otherwise enter the total claim from your forms.")
        }
    }

    private var deductionRows: some View {
        Section {
            ForEach($deductions) { $row in
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Deduction name", text: $row.name)
                    Picker("Kind", selection: $row.kind) {
                        ForEach(Employment.Deduction.Kind.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    LabeledContent(row.kind == .fixed ? "Per cheque" : "Of gross pay") {
                        HStack {
                            TextField("0.00", text: $row.amount).keyboardType(.decimalPad).monospacedDigit().multilineTextAlignment(.trailing)
                            Text(row.kind == .fixed ? "CAD" : "%").font(.caption.monospaced()).foregroundStyle(BaryaTokens.muted)
                        }
                    }
                    Picker("Timing", selection: $row.timing) {
                        ForEach(Employment.Deduction.Timing.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 4)
            }
            .onDelete { deductions.remove(atOffsets: $0) }
            if deductions.count < 10 {
                Button("Add deduction", systemImage: "plus.circle") { deductions.append(DeductionRow()) }
            }
        } header: {
            Text("Deductions")
        } footer: {
            Text("Before-tax deductions, such as a pension or union dues, reduce taxable income. Swipe a deduction to remove it.")
        }
    }

    private func load() {
        guard let existing else {
            accountId = deposits.first?.id
            return
        }
        name = existing.name
        accountId = existing.accountId
        payType = existing.payType
        rates = existing.rates.map { RateRow(amount: $0.amount, from: parsedDay($0.from) ?? .now) }
        weeklyHours = existing.weeklyHours ?? ""
        frequency = existing.frequency
        periodEnd = parsedDay(existing.periodEnd) ?? .now
        payDelay = existing.payDelayDays
        payDateRule = existing.payDateRule
        vacationTreatment = existing.vacation.treatment
        if existing.vacation.treatment != .none { vacation = existing.vacation.percent }
        holidayEligible = existing.holiday.eligible
        normalDays = Set(existing.holiday.normalDays)
        federalClaim = existing.federalClaim ?? ""
        provincialClaim = existing.provincialClaim ?? ""
        deductions = existing.deductions.map { DeductionRow(name: $0.name, kind: $0.kind, amount: $0.amount, timing: $0.timing) }
    }
}

struct DraftProblem: Error, Equatable {
    let message: String
}

/// Builds employment terms from form input with the API's limits, so a draft is not rejected after it leaves the device.
enum EmploymentDraft {
    static func build(
        id: UUID?, name: String, accountId: UUID?, payType: Employment.PayType, rates: [(amount: String, from: String)],
        weeklyHours: String, frequency: Employment.Frequency, periodEnd: String, payDelay: Int, payDateRule: Employment.PayDateRule,
        vacation: Employment.Vacation.Treatment, percent: String, holidayEligible: Bool, normalDays: Set<Int>,
        federalClaim: String, provincialClaim: String,
        deductions: [(name: String, kind: Employment.Deduction.Kind, amount: String, timing: Employment.Deduction.Timing)],
        keeping existing: Employment? = nil, locale: Locale = .current
    ) -> Result<Employment, DraftProblem> {
        func fail(_ message: String) -> Result<Employment, DraftProblem> { .failure(DraftProblem(message: message)) }
        func wire(_ value: String, max: Decimal, allowZero: Bool = false) -> String? {
            guard let wire = Money.wire(value, locale: locale, allowNegative: allowZero), let amount = Money.decimal(wire),
                  amount <= max, allowZero ? amount >= 0 : amount > 0 else { return nil }
            return wire
        }
        guard isSafeLabel(name, limit: 80) else { return fail("Enter an employer name of up to 80 characters.") }
        guard let accountId else { return fail("Choose a CAD deposit account.") }
        guard !rates.isEmpty, rates.count <= 50 else { return fail("Enter between one and fifty pay rates.") }
        var wireRates: [Employment.Rate] = []
        for row in rates.sorted(by: { $0.from < $1.from }) {
            guard let amount = wire(row.amount, max: payType == .hourly ? 10_000 : 100_000_000) else {
                return fail(payType == .hourly ? "Enter each hourly rate from 0.01 to 10000.00."
                            : "Enter each annual salary from 0.01 to 100000000.00.")
            }
            guard row.from >= "2000-01-01", wireRates.last.map({ $0.from < row.from }) ?? true else {
                return fail("Give each rate its own effective date in 2000 or later.")
            }
            wireRates.append(.init(from: row.from, amount: amount))
        }
        let hours = weeklyHours.trimmingCharacters(in: .whitespaces)
        let wireHours = hours.isEmpty ? nil : wire(hours, max: 168)
        if (payType == .salary || !hours.isEmpty) && wireHours == nil { return fail("Enter standard weekly hours from 0.01 to 168.") }
        var terms = Employment.Vacation()
        if vacation != .none {
            guard let percent = vacationPercent(percent, locale: locale),
                  (Decimal(string: percent, locale: Money.wireLocale) ?? 0) > 0 else {
                return fail("Enter vacation pay from 0.01 to 20 percent.")
            }
            terms = .init(treatment: vacation, percent: percent)
        }
        var claims: [String?] = []
        for claim in [federalClaim, provincialClaim] {
            let trimmed = claim.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                claims.append(nil)
                continue
            }
            guard let amount = wire(trimmed, max: 100_000, allowZero: true) else { return fail("Enter TD1 claim amounts from 0 to 100000.00.") }
            claims.append(amount)
        }
        guard deductions.count <= 10 else { return fail("Use up to ten deductions.") }
        var lines: [Employment.Deduction] = []
        for row in deductions {
            let label = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeLabel(label, limit: 60), let amount = wire(row.amount, max: row.kind == .percent ? 100 : 100_000) else {
                return fail("Give each deduction a name and an amount, or a percentage up to 100.")
            }
            lines.append(.init(name: label, kind: row.kind, amount: amount, timing: row.timing))
        }
        var job = Employment(id: id ?? UUID(), name: name, accountId: accountId, payType: payType, rates: wireRates,
                             weeklyHours: wireHours, frequency: frequency, periodEnd: periodEnd, payDelayDays: payDelay,
                             payDateRule: payDateRule, vacation: terms,
                             holiday: .init(eligible: holidayEligible, normalDays: holidayEligible ? normalDays.sorted() : []),
                             federalClaim: claims[0], provincialClaim: claims[1], deductions: lines)
        // Terms this editor does not show stay as they were.
        if let existing {
            job.startDate = existing.startDate
            job.endDate = existing.endDate
            job.ytd = existing.ytd
            job.province = existing.province
            job.timezone = existing.timezone
        }
        return .success(job)
    }
}

func parsedDay(_ value: String) -> Date? {
    try? Date(value, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
}

struct EarningForm: View {
    let employment: Employment
    let save: (Mutation) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var kind = Earning.Kind.bonus
    @State private var amount = ""
    @State private var payDate = Date.now
    @State private var label = ""

    private var earning: Earning? {
        let description = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let wire = Money.wire(amount, allowNegative: false), description.isEmpty || isSafeLabel(description, limit: 80) else { return nil }
        return Earning(employmentId: employment.id, payDate: ledgerDay(payDate), kind: kind, amount: wire,
                       description: description.isEmpty ? nil : description)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Employer", value: employment.name)
                    Picker("Kind", selection: $kind) {
                        ForEach(Earning.Kind.allCases) { Text($0.title).tag($0) }
                    }
                    LabeledContent("Gross amount") {
                        HStack {
                            TextField("0.00", text: $amount).keyboardType(.decimalPad).monospacedDigit().multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("earning-amount")
                            Text("CAD").font(.caption.monospaced()).foregroundStyle(BaryaTokens.muted)
                        }
                    }
                    if !amount.isEmpty && Money.wire(amount, allowNegative: false) == nil {
                        Text("Enter a positive amount with up to two decimal places.").font(.caption).foregroundStyle(BaryaTokens.negative)
                    }
                    DatePicker("Paid on or after", selection: $payDate, displayedComponents: .date)
                    TextField("Description (optional)", text: $label).accessibilityIdentifier("earning-description")
                } footer: {
                    Text("Barya adds this to the first cheque paid on or after the date and estimates its tax with the CRA bonus method.")
                }
            }
            .navigationTitle(Mutation.Kind.earning.title)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let earning, save(Mutation(kind: .earning, earning: earning)) { dismiss() }
                    }
                    .disabled(earning == nil)
                    .accessibilityIdentifier("save-earning")
                }
            }
        }
    }
}

struct ShiftForm: View {
    let employment: Employment
    let save: (Mutation) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date.now
    @State private var start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: .now) ?? .now
    @State private var end = Calendar.current.date(bySettingHour: 17, minute: 0, second: 0, of: .now) ?? .now
    @State private var breakMinutes = 30

    private var shift: Shift? {
        let from = clockTime(start), to = clockTime(end)
        guard from != to else { return nil }
        return Shift(employmentId: employment.id, date: ledgerDay(date), start: from, end: to, breakMinutes: breakMinutes)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Employer", value: employment.name)
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                    DatePicker("Start", selection: $start, displayedComponents: .hourAndMinute)
                    DatePicker("End", selection: $end, displayedComponents: .hourAndMinute)
                    Stepper(value: $breakMinutes, in: 0...720, step: 5) {
                        Text("Unpaid break: \(breakMinutes) min")
                    }
                } footer: {
                    if shift == nil {
                        Text("Start and end times must differ.").foregroundStyle(BaryaTokens.negative)
                    } else if clockTime(end) < clockTime(start) {
                        Text("Ends the next day. The whole shift counts on its start date.")
                    }
                }
            }
            .navigationTitle("Add shift")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let shift, save(Mutation(kind: .shift, shifts: [shift])) { dismiss() }
                    }
                    .disabled(shift == nil)
                    .accessibilityIdentifier("save-shift")
                }
            }
        }
    }
}
