import SwiftUI

struct WorkView: View {
    let store: WalletStore
    @State private var sheet: Sheet?
    @State private var forecast: Forecast?
    @State private var problem: String?
    @State private var feedback = 0

    private enum Sheet: Identifiable {
        case employment, shift
        var id: Self { self }
    }

    private var queued: [Mutation] { store.local.queue.map(\.mutation) }

    /// The pending employment draft wins so shifts can be added before it is confirmed.
    // shortcut: the screen manages one employer, add a picker when people track several jobs.
    private var employment: Employment? {
        queued.last { $0.kind == .employment }?.employment ?? store.wallet?.plans.employments.first
    }

    var body: some View {
        Group {
            if let wallet = store.wallet {
                content(wallet)
            } else {
                WalletUnavailable(store: store)
            }
        }
        .navigationTitle("Work")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add shift", systemImage: "plus") { sheet = .shift }
                    .disabled(employment == nil)
            }
        }
        .sheet(item: $sheet) { item in
            Group {
                switch item {
                case .employment:
                    if let wallet = store.wallet { EmploymentForm(wallet: wallet, existing: employment, save: save) }
                case .shift:
                    if let employment { ShiftForm(employment: employment, save: save) }
                }
            }
            .presentationDragIndicator(.visible)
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
                Section("Employment") {
                    LabeledContent(employment.name) {
                        Text("\(Money.label(employment.rate(on: ledgerDay(.now)) ?? "0", currency: .CAD)) per hour").monospacedDigit()
                    }
                    LabeledContent("Pay schedule", value: employment.frequency.title)
                    LabeledContent("Deposits to", value: wallet.accounts.first { $0.id == employment.accountId }?.name ?? "Pending account")
                    Button("Edit employment", systemImage: "pencil") { sheet = .employment }
                }
                shifts(wallet)
                paycheques
            } else {
                Section {
                    Text("Add your employer, pay schedule and hourly rate. Barya estimates each paycheque from the shifts you record.")
                        .foregroundStyle(BaryaTokens.muted)
                    Button("Set up employment", systemImage: Mutation.Kind.employment.icon) { sheet = .employment }
                        .disabled(!wallet.accounts.contains { $0.currency == .CAD && $0.kind != .credit })
                } footer: {
                    Text("Paycheques deposit into a CAD cash, chequing or savings account.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(BaryaTokens.canvas)
    }

    private func shifts(_ wallet: Wallet) -> some View {
        let retiring = Set(queued.compactMap { $0.retire?.id })
        let pending = queued.flatMap { $0.shifts ?? [] }
        let pendingIDs = Set(pending.map(\.id))
        let confirmed = wallet.plans.shifts.filter { !pendingIDs.contains($0.id) && !retiring.contains($0.id) }
        let rows = (confirmed.map { ($0, false) } + pending.map { ($0, true) })
            .sorted { ($0.0.date, $0.0.start) < ($1.0.date, $1.0.start) }
        return Section {
            if rows.isEmpty {
                Text("No shifts recorded").foregroundStyle(BaryaTokens.muted)
            }
            ForEach(rows, id: \.0.id) { shift, isPending in
                ShiftRow(shift: shift, pending: isPending)
                    .swipeActions {
                        if !isPending {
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
    }

    @ViewBuilder private var paycheques: some View {
        let checks = forecast?.events.compactMap(\.paycheck) ?? []
        if let problem {
            Section("Upcoming paycheques") { Text(problem).foregroundStyle(BaryaTokens.negative) }
        } else if forecast == nil {
            // A spinner here makes SwiftUI render on its async thread, where the main-actor color tokens trap.
            Section("Upcoming paycheques") { Text("Estimating paycheques").foregroundStyle(BaryaTokens.muted) }
        } else if checks.isEmpty {
            Section("Upcoming paycheques") {
                Text("No paycheques in the next 60 days. Record shifts to estimate pay.").foregroundStyle(BaryaTokens.muted)
            }
        }
        ForEach(checks) { check in
            Section {
                PaycheckBreakdown(paycheck: check, currency: .CAD)
            } header: {
                Label("Estimated paycheque · \(displayDay(check.payDate))", systemImage: Forecast.Basis.estimated.icon)
            } footer: {
                if check.id == checks.last?.id {
                    Text("Estimates from recorded shifts, not payroll statements. Pending drafts are included after they sync.")
                }
            }
        }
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

private struct ShiftRow: View {
    let shift: Shift
    let pending: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(displayDay(shift.date)).monospacedDigit()
                if pending {
                    Spacer()
                    Label("Pending", systemImage: "clock.arrow.circlepath").font(.caption).foregroundStyle(BaryaTokens.pending)
                }
            }
            Text("\(shift.start) to \(shift.end)\(shift.end <= shift.start ? " next day" : "") · \(shift.breakMinutes) min unpaid break")
                .font(.caption).foregroundStyle(BaryaTokens.muted).monospacedDigit()
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// Server-calculated paycheque lines, shown exactly as received.
struct PaycheckBreakdown: View {
    let paycheck: Forecast.Paycheck
    let currency: Currency

    var body: some View {
        LabeledContent("Pay date", value: paycheck.payDate)
        LabeledContent("Pay period", value: "\(displayDay(paycheck.periodStart)) to \(displayDay(paycheck.periodEnd))")
        LabeledContent("Regular hours", value: hours(paycheck.regularMinutes))
        LabeledContent("Overtime hours", value: hours(paycheck.overtimeMinutes))
        amount("Gross pay", paycheck.gross)
        if Money.decimal(paycheck.vacationPay) != 0 { amount("Includes vacation pay", paycheck.vacationPay) }
        amount("CPP", paycheck.cpp)
        amount("CPP2", paycheck.cpp2)
        amount("EI", paycheck.ei)
        amount("Federal tax", paycheck.federalTax)
        amount("Provincial tax", paycheck.provincialTax)
        LabeledContent {
            Text(Money.label(paycheck.net, currency: currency)).monospacedDigit().fontWeight(.semibold)
        } label: {
            Text("Estimated net pay").fontWeight(.semibold)
        }
        LabeledContent("Payroll rules", value: paycheck.rules == "unsupported" ? "Unpublished, no deductions estimated" : paycheck.rules)
    }

    private func amount(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(Money.label(value, currency: currency)).monospacedDigit() }
    }

    private func hours(_ minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}

struct EmploymentForm: View {
    let wallet: Wallet
    let existing: Employment?
    let save: (Mutation) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var accountId: UUID?
    @State private var rate = ""
    @State private var frequency = Employment.Frequency.biweekly
    @State private var periodEnd = Date.now
    @State private var payDelay = 5
    @State private var vacation = "0"

    private var deposits: [Account] { wallet.accounts.filter { $0.currency == .CAD && $0.kind != .credit } }
    private var wireRate: String? {
        guard let wire = Money.wire(rate, allowNegative: false), let value = Money.decimal(wire), value <= 10_000 else { return nil }
        return wire
    }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var draft: Employment? {
        guard isSafeLabel(trimmedName, limit: 80), let accountId, deposits.contains(where: { $0.id == accountId }),
              let wireRate, let percent = vacationPercent(vacation) else { return nil }
        return Employment(id: existing?.id ?? UUID(), name: trimmedName, accountId: accountId,
                          rates: [.init(from: "2000-01-01", amount: wireRate)],
                          frequency: frequency, periodEnd: ledgerDay(periodEnd), payDelayDays: payDelay,
                          vacation: percent == "0" ? .init() : .init(treatment: .perCheque, percent: percent))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Employer") {
                    TextField("Employer name", text: $name).accessibilityIdentifier("employer-name")
                    if !trimmedName.isEmpty && !isSafeLabel(trimmedName, limit: 80) {
                        Text("Use up to 80 characters with no control characters.").font(.caption).foregroundStyle(BaryaTokens.negative)
                    }
                    Picker("Deposit account", selection: $accountId) {
                        Text("Select account").tag(UUID?.none)
                        ForEach(deposits) { account in Text(account.name).tag(Optional(account.id)) }
                    }
                }
                Section {
                    HStack {
                        TextField("Hourly rate", text: $rate).keyboardType(.decimalPad).monospacedDigit()
                            .accessibilityIdentifier("hourly-rate")
                        Text("CAD").font(.caption.monospaced()).foregroundStyle(BaryaTokens.muted)
                    }
                    if !rate.isEmpty && wireRate == nil {
                        Text("Enter a rate from 0.01 to 10000.00.").font(.caption).foregroundStyle(BaryaTokens.negative)
                    }
                    HStack {
                        TextField("Vacation pay", text: $vacation).keyboardType(.decimalPad).monospacedDigit()
                        Text("%").foregroundStyle(BaryaTokens.muted)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Vacation pay percent")
                    if vacationPercent(vacation) == nil {
                        Text("Enter 0 to 20 percent with up to two decimal places.").font(.caption).foregroundStyle(BaryaTokens.negative)
                    }
                } header: {
                    Text("Pay")
                }
                Section {
                    Picker("Pay frequency", selection: $frequency) {
                        ForEach(Employment.Frequency.allCases) { item in Text(item.title).tag(item) }
                    }
                    DatePicker("Recent period end", selection: $periodEnd, displayedComponents: .date)
                    Stepper(value: $payDelay, in: 0...31) {
                        Text("Paid \(payDelay) days after period end")
                    }
                    LabeledContent("Province", value: "Alberta")
                    LabeledContent("Time zone", value: "America/Edmonton")
                } header: {
                    Text("Schedule")
                } footer: {
                    Text("Choose the last day of any recent pay period. Barya estimates Alberta payroll deductions only.")
                }
            }
            .navigationTitle(Mutation.Kind.employment.title)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let draft, save(Mutation(kind: .employment, employment: draft)) { dismiss() }
                    }
                    .disabled(draft == nil)
                    .accessibilityIdentifier("save-employment")
                }
            }
            .onAppear {
                guard let existing else {
                    accountId = deposits.first?.id
                    return
                }
                name = existing.name
                accountId = existing.accountId
                rate = existing.rate(on: ledgerDay(.now)) ?? ""
                frequency = existing.frequency
                periodEnd = parsedDay(existing.periodEnd) ?? .now
                payDelay = existing.payDelayDays
                vacation = existing.vacation.percent
            }
        }
    }

    private func parsedDay(_ value: String) -> Date? {
        try? Date(value, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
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
