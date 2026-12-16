import Charts
import SwiftUI

struct DecisionRequest: Encodable, Equatable {
    let currency: Currency
    let anchorDate: String
    let decision: SavedScenario.Assumption
    var monthlyCosts: String?
    var deposit: String?
    var goal: SavingsGoal?
}

struct DecisionResult: Decodable {
    let walletVersion: Int
    let baseline: MultiverseResult.Branch
    let options: [Option]
    let notes: [String]

    struct Option: Decodable, Identifiable {
        let name: String
        let changes: [SavedScenario.Assumption]
        let branch: MultiverseResult.Branch
        let impact: Impact
        var id: String { name }
    }

    struct Impact: Decodable, Equatable {
        let immediate, beforePayday, day30, day90, day365: String
        let paydayDate: String?
        let workMinutes: Int
        let shortfallBefore, shortfallAfter: String?
        let shortfallDays, runwayDaysBefore, runwayDaysAfter: Int
    }

    /// Differences between two branches of one Multiverse evaluation, measured as the server measures a decision.
    /// Used for a job offer, which needs a shift pattern as well as the job and so runs as a Multiverse draft.
    static func impact(baseline: MultiverseResult.Branch, option: MultiverseResult.Branch, anchor: String, payday: String?) -> Impact {
        func balance(_ points: [ScenarioPreview.Point], _ date: String) -> Int64 {
            points.last { $0.date <= date }.flatMap { CostInTime.cents($0.balance) } ?? 0
        }
        func diff(_ date: String) -> String { wireCents(balance(option.points, date) - balance(baseline.points, date)) }
        let first = option.points.indices.first { i in
            i >= baseline.points.count || option.points[i].balance != baseline.points[i].balance
        }.map { option.points[$0].date } ?? addingDays(anchor, 1)
        return Impact(immediate: diff(first), beforePayday: payday.map { diff(addingDays($0, -1)) } ?? "0.00",
                      day30: diff(addingDays(anchor, 30)), day90: diff(addingDays(anchor, 90)), day365: diff(addingDays(anchor, 365)),
                      paydayDate: payday, workMinutes: 0,
                      shortfallBefore: baseline.metrics.firstShortfall, shortfallAfter: option.metrics.firstShortfall,
                      shortfallDays: option.metrics.shortfallDays - baseline.metrics.shortfallDays,
                      runwayDaysBefore: baseline.metrics.runwayDays, runwayDaysAfter: option.metrics.runwayDays)
    }
}

func wireCents(_ minor: Int64) -> String {
    (minor < 0 ? "-" : "") + "\(minor.magnitude / 100)." + String(format: "%02d", minor.magnitude % 100)
}

func addingDays(_ day: String, _ count: Int) -> String {
    guard let date = parsedDay(day), let moved = Calendar(identifier: .gregorian).date(byAdding: .day, value: count, to: date) else { return day }
    return ledgerDay(moved)
}

enum DecisionTemplate: String, CaseIterable, Identifiable {
    case purchase, job, move, vehicle, fewer, extra
    var id: Self { self }
    var title: String {
        switch self {
        case .purchase: "Can I afford this purchase?"
        case .job: "Accept a job offer"
        case .move: "Move out"
        case .vehicle: "Finance or pay cash for a vehicle"
        case .fewer: "Work fewer hours"
        case .extra: "Take an extra shift"
        }
    }
    var blurb: String {
        switch self {
        case .purchase: "A one-time cost on a date"
        case .job: "Pay, shifts and a start date"
        case .move: "Rent, deposit and running costs"
        case .vehicle: "Financing against paying cash"
        case .fewer: "Drop weekdays from a job"
        case .extra: "One more shift and its pay"
        }
    }
    var symbol: String {
        switch self {
        case .purchase: "cart"
        case .job: "briefcase"
        case .move: "house"
        case .vehicle: "car"
        case .fewer: "clock.badge.xmark"
        case .extra: "clock.badge.checkmark"
        }
    }
}

/// The Decision Lab inputs, turned into the same request the web builds for each template.
struct DecisionForm: Equatable {
    typealias Assumption = SavedScenario.Assumption
    var date: String
    var template = DecisionTemplate.purchase
    var what = "", price = "", down = "", rate = "6.49", term = 60, costs = "", rent = "", deposit = ""
    var job = "", start = "09:00", end = "17:00", breakMinutes = 30
    var employer = "", salary = false, pay = "", hours = "40", account = "", replaces = ""
    var weekdays = [1, 3, 5]

    enum Plan: Equatable {
        case decision(DecisionRequest)
        case offer(MultiverseRequest)
        case missing(String)
    }

    func plan(currency: Currency, today: String, offerId: UUID, goal: SavingsGoal? = nil) -> Plan {
        let positive = { (text: String) in Money.wire(text, allowNegative: false) }
        // Optional amounts are omitted when blank and rejected when malformed.
        func optional(_ text: String) -> String?? { text.isEmpty ? .some(nil) : positive(text).map { .some($0) } }
        let label = { (text: String, fallback: String) in text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func request(_ decision: Assumption, costs: String? = nil, deposit: String? = nil) -> Plan {
            .decision(DecisionRequest(currency: currency, anchorDate: today, decision: decision, monthlyCosts: costs, deposit: deposit, goal: goal))
        }
        switch template {
        case .purchase:
            guard let amount = positive(price) else { return .missing("Enter the price.") }
            return request(Assumption(kind: .purchase, description: label(what, "Purchase"), date: date, amount: amount))
        case .vehicle:
            guard let amount = positive(price), let annual = Money.wire(rate, allowNegative: true), !annual.hasPrefix("-"),
                  let downPayment = optional(down), let running = optional(costs) else { return .missing("Enter the price and the annual rate.") }
            return request(Assumption(kind: .loan, description: label(what, "Vehicle"), date: date, amount: amount,
                                      downPayment: downPayment, annualRate: annual, termMonths: term), costs: running)
        case .move:
            guard let amount = positive(rent), let held = optional(deposit), let running = optional(costs) else { return .missing("Enter the monthly rent.") }
            return request(Assumption(kind: .recurring, description: label(what, "Rent"), date: date, amount: amount, direction: "expense", cadence: "monthly"),
                           costs: running, deposit: held)
        case .fewer:
            guard !job.isEmpty, !weekdays.isEmpty else { return .missing("Choose the job and the days you would stop working.") }
            return request(Assumption(kind: .fewerShifts, description: "Fewer shifts", date: date, employmentId: job, weekdays: weekdays))
        case .extra:
            guard let employment = UUID(uuidString: job) else { return .missing("Choose the job.") }
            return request(Assumption(kind: .extraShifts, description: "Extra shift", employmentId: job,
                                      shifts: [Shift(employmentId: employment, date: date, start: start, end: end, breakMinutes: breakMinutes)]))
        case .job:
            let name = employer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeLabel(name, limit: 80), let amount = positive(pay), let accountId = UUID(uuidString: account) else {
                return .missing("Enter the employer, the pay and the account it is paid into.")
            }
            guard salary || !weekdays.isEmpty else { return .missing("Choose the days you would work.") }
            guard !salary || positive(hours) != nil else { return .missing("Enter the weekly hours.") }
            var employment = Employment(id: offerId, name: name, accountId: accountId, payType: salary ? .salary : .hourly,
                                        rates: [.init(from: date, amount: amount)], weeklyHours: salary ? positive(hours) : nil,
                                        frequency: .biweekly, periodEnd: addingDays(date, 13), payDelayDays: 5)
            employment.startDate = date
            // An hourly offer pays only for worked shifts, so the offer includes its weekly pattern.
            var changes = [Assumption(kind: .job, description: "Job at \(name)", date: date, employment: employment, replaces: replaces.isEmpty ? nil : replaces)]
            if !salary {
                changes.append(Assumption(kind: .weeklyShifts, description: "\(name) shifts", date: date, employmentId: offerId.uuidString.lowercased(),
                                          weekdays: weekdays, start: start, end: end, breakMinutes: breakMinutes))
            }
            let draft = SavedScenario(id: offerId, name: String("Accept \(name)".unicodeScalars.prefix(80)), baseVersion: 0, changes: changes)
            var draftWithGoal = draft
            draftWithGoal.goal = goal
            return .offer(MultiverseRequest(currency: currency, anchorDate: today, days: 365, draft: draftWithGoal))
        }
    }
}

struct DecisionLabView: View {
    let store: WalletStore
    @State private var form = DecisionForm(date: addingDays(ledgerDay(.now), 7))
    @State private var currency = Currency.CAD
    @State private var strategy: UUID?
    @State private var offerId = UUID()  // The hypothetical employer's identity for this session
    @State private var outcome: DecisionResult?
    @State private var evaluated: DecisionForm.Plan?
    @State private var baseline: MultiverseResult.Branch?
    @State private var problem: String?
    @State private var saved: Set<String> = []
    @State private var savedCount = 0
    @State private var showQueue = false
    @State private var selectedDay: String?
    @ScaledMetric(relativeTo: .subheadline) private var cardWidth: CGFloat = 150
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var today: String { ledgerDay(.now) }
    private var alternatives: [SavedScenario] {
        currency == .CAD ? (store.wallet?.plans.scenarios ?? []).filter { !$0.archived && $0.goal != nil } : []
    }
    private var plan: DecisionForm.Plan {
        form.plan(currency: currency, today: today, offerId: offerId, goal: alternatives.first { $0.id == strategy }?.goal)
    }
    private var ready: Bool { store.connection == .current && store.local.queue.isEmpty }
    private var jobs: [Employment] { store.wallet?.plans.employments ?? [] }
    private var paying: [Account] { (store.wallet?.accounts ?? []).filter { $0.currency == .CAD && $0.kind != .credit } }

    var body: some View {
        List {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(DecisionTemplate.allCases) { template in templateCard(template) }
                    }
                    .padding(.vertical, 4)
                }
                .scrollClipDisabled()
            }
            .listRowBackground(Color.clear)
            Section(form.template.title) {
                fields
                if !alternatives.isEmpty {
                    Picker("Savings strategy", selection: $strategy) {
                        Text("Current goals").tag(nil as UUID?)
                        ForEach(alternatives) { item in Text(item.name).tag(Optional(item.id)) }
                    }
                }
            }
                .orbitalRows()
            Section("Impact") {
                chart
                if !ready {
                    Text(store.connection == .current ? "Sync the wallet to evaluate decisions." : "Reconnect to evaluate decisions. They run on Barya’s server so every device agrees.")
                        .foregroundStyle(BaryaTokens.muted)
                } else if case .missing(let hint) = plan {
                    Text(outcome == nil ? "The line is your current plan for the next year. " + hint : hint).foregroundStyle(BaryaTokens.muted)
                } else if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(BaryaTokens.negative)
                } else if outcome == nil {
                    Label("Evaluating against your plan…", systemImage: "hourglass").foregroundStyle(BaryaTokens.muted)
                } else if evaluated != plan {
                    Label("Recalculating…", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(BaryaTokens.muted)
                }
                SyncStatus(store: store) { showQueue = true }
            }
            .orbitalRows()
            // Results stay while a saved option syncs, so the list keeps its place.
            if let outcome, store.connection == .current {
                ForEach(outcome.options) { option in
                    if evaluated == plan && ready {
                        GravityLink(baseline: outcome.baseline, branch: option.branch, currency: currency)
                    }
                    impact(option, version: outcome.walletVersion)
                }
                Section {
                    DisclosureGroup("Assumptions and notes") {
                        let extra = outcome.options.first?.branch.assumptions.filter { !outcome.baseline.assumptions.contains($0) } ?? []
                        ForEach(outcome.notes + outcome.baseline.assumptions + extra, id: \.self) { Text($0).font(.footnote) }
                    }
                    Text("Estimated · Wallet v\(outcome.walletVersion) · multiverse-v1").font(.caption).foregroundStyle(BaryaTokens.muted)
                }
                .orbitalRows()
            }
        }
        .headerProminence(.increased)
        .scrollDismissesKeyboard(.immediately)
        .animation(reduceMotion ? nil : .snappy, value: outcome?.walletVersion)
        .animation(reduceMotion ? nil : .snappy, value: form.template)
        .sensoryFeedback(.selection, trigger: form.template)
        .sensoryFeedback(.success, trigger: savedCount)
        .refreshable { await store.sync() }
        .task(id: BaseKey(currency: currency, version: store.wallet?.version, ready: ready)) { await loadBaseline() }
        .task(id: EvaluationKey(plan: plan, version: store.wallet?.version, ready: ready)) {
            // Recalculate a moment after typing stops; the previous result stays visible meanwhile.
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled { await evaluate() }
        }
        .sheet(isPresented: $showQueue) { QueueView(store: store) }
        .onChange(of: store.wallet?.version, initial: true) {
            if form.job.isEmpty { form.job = jobs.first?.id.uuidString.lowercased() ?? "" }
            if form.account.isEmpty { form.account = paying.first?.id.uuidString ?? "" }
        }
    }

    private struct BaseKey: Equatable { let currency: Currency; let version: Int?; let ready: Bool }
    private struct EvaluationKey: Equatable { let plan: DecisionForm.Plan; let version: Int?; let ready: Bool }

    private func templateCard(_ template: DecisionTemplate) -> some View {
        let selected = form.template == template
        return Button {
            form.template = template
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: template.symbol).font(.title3).symbolEffect(.bounce, value: selected)
                Text(template.title).font(.subheadline.weight(.semibold)).lineLimit(3, reservesSpace: true)
                Text(template.blurb).font(.caption).foregroundStyle(BaryaTokens.muted).lineLimit(3, reservesSpace: true)
            }
            // Cards widen with the text size so titles wrap instead of truncating.
            .frame(width: min(cardWidth, 300), alignment: .leading)
            .padding(12)
            .background(BaryaTokens.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? BaryaTokens.focus : BaryaTokens.border, lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var fields: some View {
        let code = currency.rawValue
        switch form.template {
        case .purchase:
            currencyPicker
            labeled("What", $form.what, prompt: "e.g. Laptop")
            amount("Price (\(code))", $form.price)
            day("When")
        case .vehicle:
            currencyPicker
            labeled("Vehicle", $form.what, prompt: "e.g. Used hatchback")
            amount("Price (\(code))", $form.price)
            amount("Down payment (\(code))", $form.down)
            amount("Annual rate (%)", $form.rate)
            Stepper("Term: \(form.term) months", value: $form.term, in: 1...120)
            amount("Insurance, fuel and upkeep per month (\(code))", $form.costs)
            day("Buy on")
        case .move:
            currencyPicker
            labeled("Place", $form.what, prompt: "e.g. Apartment downtown")
            amount("Monthly rent (\(code))", $form.rent)
            amount("Deposit (\(code))", $form.deposit)
            amount("Utilities and other monthly costs (\(code))", $form.costs)
            day("Move on")
        case .fewer:
            if jobs.isEmpty { Text("Add a job in Work first.").foregroundStyle(BaryaTokens.muted) } else {
                jobPicker
                day("Starting")
                weekdayPicker("Stop working on")
            }
        case .extra:
            if jobs.isEmpty { Text("Add a job in Work first.").foregroundStyle(BaryaTokens.muted) } else {
                jobPicker
                day("Date")
                shiftTimes
            }
        case .job:
            labeled("Employer", $form.employer, prompt: "Employer name")
            Picker("Pay", selection: $form.salary) {
                Text("Hourly").tag(false)
                Text("Salary").tag(true)
            }
            .pickerStyle(.segmented)
            amount(form.salary ? "Annual salary (CAD)" : "Hourly rate (CAD)", $form.pay)
            if form.salary { amount("Weekly hours", $form.hours) }
            day("Start date")
            Picker("Paid into", selection: $form.account) {
                ForEach(paying) { Text($0.name).tag($0.id.uuidString) }
            }
            Picker("Replaces", selection: $form.replaces) {
                Text("Keep current jobs").tag("")
                ForEach(jobs) { Text($0.name).tag($0.id.uuidString.lowercased()) }
            }
            if !form.salary {
                weekdayPicker("Weekly shifts on")
                shiftTimes
            }
            Text("Estimated as an Alberta job paid every two weeks, five days after each period, with basic TD1 claims.")
                .font(.footnote).foregroundStyle(BaryaTokens.muted)
        }
    }

    private var currencyPicker: some View {
        Picker("Currency", selection: $currency) {
            ForEach(Currency.allCases) { Text($0.rawValue).tag($0) }
        }
    }

    private var jobPicker: some View {
        Picker("Job", selection: $form.job) {
            ForEach(jobs) { Text($0.name).tag($0.id.uuidString.lowercased()) }
        }
    }

    @ViewBuilder private var shiftTimes: some View {
        time("Start", $form.start)
        time("End", $form.end)
        Stepper("Unpaid break: \(form.breakMinutes) min", value: $form.breakMinutes, in: 0...720, step: 15)
    }

    private func amount(_ label: String, _ text: Binding<String>) -> some View {
        labeled(label, text, prompt: "0.00").keyboardType(.decimalPad).monospacedDigit()
    }

    /// A field whose label stays visible after it is filled in.
    private func labeled(_ label: String, _ text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(BaryaTokens.muted).accessibilityHidden(true)
            TextField(label, text: text, prompt: Text(prompt)).accessibilityLabel(label)
        }
    }

    private func day(_ label: String) -> some View {
        DatePicker(label, selection: Binding(get: { parsedDay(form.date) ?? .now }, set: { form.date = ledgerDay($0) }), displayedComponents: .date)
    }

    private func time(_ label: String, _ text: Binding<String>) -> some View {
        DatePicker(label, selection: Binding(get: {
            Calendar.current.date(bySettingHour: Int(text.wrappedValue.prefix(2)) ?? 9, minute: Int(text.wrappedValue.suffix(2)) ?? 0, second: 0, of: .now) ?? .now
        }, set: { text.wrappedValue = clockTime($0) }), displayedComponents: .hourAndMinute)
    }

    private func weekdayPicker(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline)
            HStack(spacing: 6) {
                ForEach(0..<7, id: \.self) { day in
                    let on = form.weekdays.contains(day)
                    Button(Calendar.current.veryShortWeekdaySymbols[day]) {
                        form.weekdays = on ? form.weekdays.filter { $0 != day } : (form.weekdays + [day]).sorted()
                    }
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(on ? BaryaTokens.onAccent : BaryaTokens.text)
                    .background(on ? BaryaTokens.accent : BaryaTokens.surfaceRaised, in: Capsule())
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Calendar.current.weekdaySymbols[day])
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .sensoryFeedback(.selection, trigger: form.weekdays)
        }
    }

    /// The current plan for a year, dashed; each evaluated option is a dotted hypothetical branch over it.
    @ViewBuilder private var chart: some View {
        if let base = outcome?.baseline ?? baseline {
            let branches = [base] + (outcome?.options.map(\.branch) ?? [])
            let names = ["Current plan"] + (outcome?.options.map(\.name) ?? [])
            let day = selectedDay ?? base.points.last?.date
            VStack(alignment: .leading, spacing: 6) {
                if let day {
                    Text(displayDay(day)).font(.caption.monospacedDigit()).foregroundStyle(BaryaTokens.muted)
                    ForEach(Array(branches.enumerated()), id: \.offset) { index, branch in
                        if let point = branch.points.last(where: { $0.date <= day }) {
                            LabeledContent(names[index], value: Money.label(point.balance, currency: currency))
                                .font(.footnote.monospacedDigit()).foregroundStyle(palette[index])
                                .contentTransition(.numericText())
                        }
                    }
                }
                Chart {
                    ForEach(Array(branches.enumerated()), id: \.offset) { index, branch in
                        ForEach(branch.points) { point in
                            if let cents = CostInTime.cents(point.balance) {
                                LineMark(x: .value("Day", point.date), y: .value("Cash", cents), series: .value("Branch", names[index]))
                                    .foregroundStyle(palette[index])
                                    .lineStyle(StrokeStyle(lineWidth: index == 0 ? 1.5 : 2, dash: index == 0 ? [6, 4] : [1.5, 3]))
                            }
                        }
                    }
                    if let selectedDay { RuleMark(x: .value("Day", selectedDay)).foregroundStyle(BaryaTokens.border) }
                }
                .chartXAxis { AxisMarks(values: [base.points.first?.date, base.points.last?.date].compactMap { $0 }) }
                .centsAxis(currency.rawValue)
                .chartXSelection(value: $selectedDay)
                .frame(height: 200)
                .sensoryFeedback(.selection, trigger: selectedDay)
                .accessibilityLabel("Current plan and options over the next year")
            }
        } else if ready {
            Label("Projecting your current plan…", systemImage: "hourglass").foregroundStyle(BaryaTokens.muted)
        }
    }

    private var palette: [Color] { [BaryaTokens.instrument, BaryaTokens.chartProjection, BaryaTokens.chartIncome] }

    private func impact(_ option: DecisionResult.Option, version: Int) -> some View {
        let impact = option.impact
        let metrics = option.branch.metrics
        let isSaved = saved.contains(option.name)
        return Section {
            change("Immediately", impact.immediate)
            if let payday = impact.paydayDate { change("Before payday (\(payday))", impact.beforePayday) }
            else { LabeledContent("Before payday", value: "No paycheque ahead") }
            change("In 30 days", impact.day30)
            change("In 90 days", impact.day90)
            change("In a year", impact.day365)
            LabeledContent("Working time (first 30 days)", value: impact.workMinutes > 0 ? "\(impact.workMinutes / 60)h \(impact.workMinutes % 60)m" : "Not available")
            LabeledContent("Days below zero", value: (impact.shortfallDays > 0 ? "+" : "") + "\(impact.shortfallDays)" + (impact.shortfallAfter.map { " · from \($0)" } ?? ""))
            LabeledContent("Runway", value: "\(impact.runwayDaysBefore) → \(impact.runwayDaysAfter) days")
            ForEach(option.branch.goals ?? []) { goal in LabeledContent(goal.name, value: goal.outcome) }
            Text("Ending cash \(Money.label(metrics.endingBalance, currency: currency)) · lowest \(Money.label(metrics.lowestBalance, currency: currency))"
                 + ((CostInTime.cents(metrics.debt) ?? 0) > 0 ? " · debt \(Money.label(metrics.debt, currency: currency)) at a year" : ""))
                .font(.footnote).foregroundStyle(BaryaTokens.muted)
            ForEach(Array(option.changes.enumerated()), id: \.offset) { _, change in
                Label(change.description ?? change.kind.title, systemImage: "arrow.triangle.branch").font(.footnote)
            }
            Button(isSaved ? "Saved as scenario" : "Save as scenario", systemImage: isSaved ? "checkmark.circle.fill" : "square.and.arrow.down") {
                save(option, version: version)
            }
            .disabled(isSaved || evaluated != plan)
            .accessibilityIdentifier("Save \(option.name)")
        } header: {
            HStack {
                Text(option.name)
                Spacer()
                Text("What-if").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(Capsule().stroke(BaryaTokens.chartProjection))
            }
        }
        .orbitalRows()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(option.name)
    }

    private func change(_ title: String, _ amount: String) -> some View {
        let cents = CostInTime.cents(amount) ?? 0
        return LabeledContent(title) {
            Text(Money.change(amount, currency: currency))
                .foregroundStyle(cents < 0 ? BaryaTokens.negative : cents > 0 ? BaryaTokens.positive : BaryaTokens.text)
                .monospacedDigit().contentTransition(.numericText())
        }
    }

    private func loadBaseline() async {
        guard ready else { return }
        baseline = try? await store.compare(MultiverseRequest(currency: currency, anchorDate: today, days: 365)).baseline
    }

    private func evaluate() async {
        let input = plan
        guard ready else { return }
        if case .missing = input { outcome = nil; evaluated = nil; return }
        problem = nil
        do {
            let result: DecisionResult
            switch input {
            case .decision(let request):
                result = try await store.decide(request)
            case .offer(let request):
                // The payday comes from the current forecast, as on the web.
                let multiverse = try await store.compare(request)
                let forecast = try? await store.forecast(ForecastRequest(currency: currency, anchorDate: today, days: 60))
                let payday = forecast?.events.first(where: { $0.kind == "paycheck" })?.date
                guard let branch = multiverse.branches.first, let draft = request.draft else { throw URLError(.badServerResponse) }
                result = DecisionResult(walletVersion: multiverse.walletVersion, baseline: multiverse.baseline, options: [
                    .init(name: draft.name, changes: draft.changes, branch: branch,
                          impact: DecisionResult.impact(baseline: multiverse.baseline, option: branch, anchor: today, payday: payday))
                ], notes: ["Results compare the same 365-day projection with and without the offer. Nothing is saved until you keep it as a scenario."])
            case .missing:
                return
            }
            guard !Task.isCancelled, input == plan else { return }
            if evaluated != input { saved = [] }
            outcome = result
            evaluated = input
        } catch {
            if !Task.isCancelled, input == plan { problem = error.localizedDescription }
        }
    }

    private func save(_ option: DecisionResult.Option, version: Int) {
        let scenario = SavedScenario(name: String(option.name.unicodeScalars.prefix(80)), baseVersion: version, changes: option.changes, goal: option.branch.goalOverride)
        guard store.enqueue(Mutation(kind: .scenario, scenario: scenario)) else {
            problem = store.message ?? "Could not save this scenario on the device."
            return
        }
        saved.insert(option.name)
        savedCount += 1
        Task { await store.sync() }
    }
}
