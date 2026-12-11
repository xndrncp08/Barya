import SwiftUI

/// Turns a scenario into planned records, as the web does: recurring costs and purchases become bills, a job an
/// employment, a raise a new rate, a bill change a revised bill. Ledger entries are never produced. Records already
/// in the plan are reported as existing and not created again, so promoting twice, on any device, adds nothing.
struct Promotion {
    var mutations: [Mutation] = []
    var created: [String] = []
    var skipped: [String] = []
    var existing: [String] = []

    static let names: [SavedScenario.Assumption.Kind: String] = [
        .purchase: "One-time purchase", .income: "One-time deposit", .recurring: "Recurring cost or income", .job: "New job",
        .endJob: "Job ends", .raise: "Pay rate change", .extraShifts: "Extra shifts", .fewerShifts: "Fewer shifts",
        .weeklyShifts: "Weekly shift pattern", .loan: "Financed purchase", .billChange: "Bill change",
    ]

    init(scenario: SavedScenario, plans: Plans, accountId: UUID, currency: Currency, id: () -> UUID = UUID.init) {
        var bills: [Obligation] = []
        var shifts: [Shift] = []
        var retired: [UUID] = []
        var jobs = Dictionary(plans.employments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed: [UUID] = []
        let amount = { (value: String) in Money.label(value, currency: currency) }
        let same = { (a: String, b: String) in CostInTime.cents(a) != nil && CostInTime.cents(a) == CostInTime.cents(b) }
        func updateJob(_ job: Employment, _ line: String) {
            jobs[job.id] = job
            if !changed.contains(job.id) { changed.append(job.id) }
            created.append(line)
        }
        func addBill(_ bill: Obligation, _ line: String) {
            let found = plans.obligations.contains { $0.name == bill.name && $0.accountId == bill.accountId && $0.cadence == bill.cadence
                && same($0.amount, bill.amount) && $0.firstDue == bill.firstDue && ($0.endsOn ?? "") == (bill.endsOn ?? "") }
            if found { existing.append(line) } else { bills.append(bill); created.append(line) }
        }

        for change in scenario.changes {
            let trimmed = change.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let label = trimmed.isEmpty ? Self.names[change.kind] ?? change.kind.title : trimmed
            let job = change.employmentId.flatMap(UUID.init(uuidString:)).flatMap { jobs[$0] }
            let missingJob = "\(label): the employment is no longer in your plan."
            switch change.kind {
            case .recurring:
                guard change.direction != "income" else { skipped.append("\(label): recurring income stays hypothetical until it is deposited."); continue }
                guard let value = change.amount, let date = change.date, let cadence = change.cadence.flatMap(Obligation.Cadence.init) else { continue }
                addBill(Obligation(id: id(), name: label, accountId: accountId, amount: value, cadence: cadence, firstDue: date, endsOn: change.until),
                        "Bill “\(label)”: \(amount(value)) \(cadence.rawValue) from \(displayDay(date))" + (change.until.map { " until \(displayDay($0))" } ?? ""))
            case .purchase:
                guard let value = change.amount, let date = change.date else { continue }
                addBill(Obligation(id: id(), name: label, accountId: accountId, amount: value, cadence: .monthly, firstDue: date, endsOn: date),
                        "One-time bill “\(label)”: \(amount(value)) on \(displayDay(date))")
            case .job:
                guard var offer = change.employment else { continue }
                let start = change.date ?? offer.startDate
                let line = "Employment “\(offer.name)”" + (start.map { " starting \(displayDay($0))" } ?? "")
                if plans.employments.contains(where: { $0.id == offer.id }) {
                    existing.append(line)
                } else {
                    if let start { offer.startDate = start }
                    updateJob(offer, line)
                }
                if let start, var replaced = change.replaces.flatMap(UUID.init(uuidString:)).flatMap({ jobs[$0] }) {
                    let end = addingDays(start, -1)
                    let ends = "“\(replaced.name)” ends \(displayDay(end))"
                    if replaced.endDate == end { existing.append(ends) } else { replaced.endDate = end; updateJob(replaced, ends) }
                }
            case .raise:
                guard var job else { skipped.append(missingJob); continue }
                guard let value = change.amount, let date = change.date else { continue }
                let line = "“\(job.name)” pay rate \(amount(value))\(job.payType == .salary ? " a year" : "/h") from \(displayDay(date))"
                if job.rates.contains(where: { $0.from == date && same($0.amount, value) }) { existing.append(line); continue }
                job.rates = (job.rates.filter { $0.from != date } + [.init(from: date, amount: value)]).sorted { $0.from < $1.from }
                updateJob(job, line)
            case .endJob:
                guard var job else { skipped.append(missingJob); continue }
                guard let date = change.date else { continue }
                let end = addingDays(date, -1)
                let ends = "“\(job.name)” ends \(displayDay(end))"
                if job.endDate == end { existing.append(ends) } else { job.endDate = end; updateJob(job, ends) }
            case .billChange:
                guard let bill = plans.obligations.first(where: { $0.id.uuidString.lowercased() == change.obligationId?.lowercased() }) else {
                    skipped.append("\(label): the bill is no longer in your plan."); continue
                }
                guard let from = change.date else { continue }
                if from <= bill.firstDue {
                    if let value = change.amount {
                        var revised = bill
                        revised.amount = value
                        addBill(revised, "Bill “\(bill.name)” becomes \(amount(value))")
                    } else {
                        retired.append(bill.id)
                        created.append("Bill “\(bill.name)” is removed")
                    }
                    continue
                }
                let end = addingDays(from, -1)
                // shortcut: a bill already ended at this change counts as promoted, as on the web; a continuation lost to an interrupted promotion is not recreated.
                if bill.endsOn == end {
                    existing.append(change.amount.map { "Bill “\(bill.name)” changes to \(amount($0))" } ?? "Bill “\(bill.name)” ends \(displayDay(end))")
                    continue
                }
                var ended = bill
                ended.endsOn = end
                bills.append(ended)
                guard let value = change.amount else { created.append("Bill “\(bill.name)” ends \(displayDay(end))"); continue }
                let firstDue = Self.nextDue(bill, onOrAfter: from)
                if bill.endsOn.map({ $0 >= firstDue }) ?? true {
                    var continued = bill
                    continued.id = id()
                    continued.amount = value
                    continued.firstDue = firstDue
                    bills.append(continued)
                }
                created.append("Bill “\(bill.name)” changes to \(amount(value)) from \(displayDay(firstDue))")
            case .extraShifts:
                guard let job else { skipped.append(missingJob); continue }
                let all = change.shifts ?? []
                let planned = all.filter { shift in
                    !plans.shifts.contains { $0.employmentId == job.id && $0.date == shift.date && $0.start == shift.start
                        && $0.end == shift.end && $0.breakMinutes == shift.breakMinutes }
                }
                let count = { (n: Int) in "\(n) planned \(n == 1 ? "shift" : "shifts") at “\(job.name)”" }
                if all.count > planned.count { existing.append(count(all.count - planned.count)) }
                if !planned.isEmpty {
                    shifts += planned.map { Shift(id: id(), employmentId: job.id, date: $0.date, start: $0.start, end: $0.end, breakMinutes: $0.breakMinutes) }
                    created.append(count(planned.count))
                }
            default:
                skipped.append("\(label): \((Self.names[change.kind] ?? change.kind.title).lowercased()) has no planned record; it stays in the scenario.")
            }
        }
        mutations = changed.compactMap { jobs[$0] }.map { Mutation(kind: .employment, employment: $0) }
            + bills.map { Mutation(kind: .obligation, obligation: $0) }
            + retired.map { Mutation(kind: .retire, retire: .init(kind: .obligation, id: $0)) }
            + (shifts.isEmpty ? [] : [Mutation(kind: .shift, shifts: shifts)])
    }

    /// The first occurrence of a bill's schedule on or after a date, matching the server's month-end rule.
    static func nextDue(_ bill: Obligation, onOrAfter: String) -> String {
        guard onOrAfter > bill.firstDue, let first = parsedDay(bill.firstDue), let target = parsedDay(onOrAfter) else { return bill.firstDue }
        if bill.cadence != .monthly {
            let step = bill.cadence == .weekly ? 7 : 14
            let days = Calendar.current.dateComponents([.day], from: first, to: target).day ?? 0
            return addingDays(bill.firstDue, (days + step - 1) / step * step)
        }
        let parts = bill.firstDue.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        for k in 0... {
            let index = parts[1] - 1 + k
            let year = parts[0] + index / 12, month = index % 12 + 1
            let start = calendar.date(from: DateComponents(year: year, month: month, day: 1))!
            let last = calendar.range(of: .day, in: .month, for: start)!.count
            let due = String(format: "%04d-%02d-%02d", year, month, min(parts[2], last))
            if due >= onOrAfter { return due }
        }
        return bill.firstDue
    }
}

/// Shows what promotion creates, what is already planned and what stays hypothetical, and writes only on confirmation.
struct PromoteSheet: View {
    let scenario: SavedScenario
    let store: WalletStore
    let currency: Currency
    let done: () -> Void
    @State private var accountId: UUID?
    @State private var problem: String?
    @State private var confirmed = 0
    @Environment(\.dismiss) private var dismiss

    private var paying: [Account] { (store.wallet?.accounts ?? []).filter { $0.currency == currency && $0.kind != .credit } }
    private var ready: Bool { store.connection == .current && store.local.queue.isEmpty }
    private var needsAccount: Bool { scenario.changes.contains { $0.kind == .purchase || ($0.kind == .recurring && $0.direction != "income") } }
    private var plan: Promotion? {
        guard let plans = store.wallet?.plans, let account = accountId ?? paying.first?.id ?? (needsAccount ? nil : UUID()) else { return nil }
        return Promotion(scenario: scenario, plans: plans, accountId: account, currency: currency)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Promotion turns “\(scenario.name)” into planned records. Plans shape the forecast; nothing is posted to your ledger, and the scenario stays as it is.")
                        .font(.subheadline).foregroundStyle(BaryaTokens.muted)
                }
                if needsAccount {
                    Section {
                        if paying.isEmpty {
                            Text("Add a \(currency.rawValue) account before promoting bills.").foregroundStyle(BaryaTokens.negative)
                        } else {
                            Picker("New bills are paid from", selection: Binding(get: { accountId ?? paying[0].id }, set: { accountId = $0 })) {
                                ForEach(paying) { Text($0.name).tag($0.id) }
                            }
                        }
                    }
                }
                if let plan {
                    lines("Barya will create", plan.created, symbol: "plus.circle", empty: plan.existing.isEmpty
                          ? "Nothing in this scenario becomes a planned record." : "Everything this scenario plans is already in your plan.")
                    if !plan.existing.isEmpty { lines("Already in your plan", plan.existing, symbol: "checkmark.circle") }
                    if !plan.skipped.isEmpty { lines("Stays hypothetical", plan.skipped, symbol: "circle.dashed") }
                }
            }
            // The one action that writes stays in reach, below whatever the preview lists.
            .safeAreaInset(edge: .bottom) {
                let count = plan?.mutations.count ?? 0
                VStack(spacing: 8) {
                    if let problem { Text(problem).font(.footnote).foregroundStyle(BaryaTokens.negative) }
                    if !ready {
                        Label("Sync the wallet to promote. Planned records are worked out from your latest plan, so nothing is created twice.", systemImage: "arrow.triangle.2.circlepath")
                            .font(.footnote).foregroundStyle(BaryaTokens.muted)
                    }
                    Button { confirm() } label: {
                        Label("Confirm and create \(count) \(count == 1 ? "record" : "records")", systemImage: "arrow.up.forward.circle")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ready || count == 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(.bar)
            }
            .navigationTitle("Promote to plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .sensoryFeedback(.success, trigger: confirmed)
        }
    }

    private func lines(_ title: String, _ items: [String], symbol: String, empty: String? = nil) -> some View {
        Section(title) {
            if items.isEmpty, let empty { Text(empty).foregroundStyle(BaryaTokens.muted) }
            ForEach(items, id: \.self) { Label($0, systemImage: symbol).font(.subheadline) }
        }
    }

    private func confirm() {
        // Worked out again at the moment of confirmation, from the synced plan, so a stale preview cannot write.
        guard ready, let plan, !plan.mutations.isEmpty else { return }
        guard store.enqueue(plan.mutations) else {
            problem = store.message ?? "Could not save these planned records on the device."
            return
        }
        confirmed += 1
        Task { await store.sync() }
        dismiss()
        done()
    }
}
