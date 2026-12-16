import SwiftUI

/// The forward cash forecast: one trajectory from recorded to projected cash. Every amount comes from the server.
struct FutureView: View {
    let store: WalletStore
    let open: (FutureWorkspace.Mode) -> Void
    @State private var currency = Currency.CAD
    @State private var horizon = 60
    @State private var forecast: Forecast?
    @State private var change: (currency: Currency, version: Int, comparison: Forecast.Comparison)?
    @State private var problem: String?
    @State private var inspecting: Inspection?
    @State private var addingBill = false
    @State private var feedback = 0
    @State private var selected: Trajectory.Point?
    @State private var basis = BasisFilter.all
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Request: Equatable {
        let currency: Currency
        let version: Int?
        let horizon: Int
    }

    private enum BasisFilter: String, CaseIterable, Identifiable {
        case all = "All", confirmed = "Confirmed", estimated = "Estimated", planned = "Planned"
        var id: Self { self }
        func includes(_ basis: Forecast.Basis) -> Bool { self == .all || rawValue == basis.title }
    }

    private enum Inspection: Identifiable {
        case paycheck(Forecast.Paycheck)
        case event(Int)
        var id: String {
            switch self {
            case .paycheck(let check): "p" + check.id
            case .event(let index): "e\(index)"
            }
        }
    }

    var body: some View {
        List {
            Section {
                // Currency matters only to a wallet that holds more than one.
                if Set(store.wallet?.accounts.map(\.currency) ?? []).count > 1 || currency != .CAD {
                    Picker("Currency", selection: $currency) {
                        ForEach(Currency.allCases) { item in Text(item.rawValue).tag(item) }
                    }
                }
                Picker("Horizon", selection: $horizon) {
                    ForEach([30, 60, 120], id: \.self) { Text("\($0) days").tag($0) }
                }
                .pickerStyle(.segmented)
            }
            .orbitalRows()
            if let problem { Text(problem).foregroundStyle(BaryaTokens.negative).orbitalRows() }
            if let forecast, forecast.currency == currency {
                results(forecast)
            } else if problem == nil {
                // A spinner here makes SwiftUI render on its async thread, where the main-actor color tokens trap.
                Pane {
                    Text("Projecting cash").foregroundStyle(BaryaTokens.muted)
                    RoundedRectangle(cornerRadius: 9).fill(BaryaTokens.surfaceRaised).frame(height: 220).accessibilityHidden(true)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        .orbitalList()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add bill", systemImage: Mutation.Kind.obligation.icon) { addingBill = true }
                    .disabled(store.wallet?.accounts.contains { $0.kind != .credit } != true)
            }
        }
        .task(id: Request(currency: currency, version: store.wallet?.version, horizon: horizon)) { await load() }
        .refreshable {
            await store.sync()
            await load()
        }
        .sheet(isPresented: $addingBill) {
            if let wallet = store.wallet {
                ObligationForm(wallet: wallet, currency: currency, save: save).orbitalSheet()
            }
        }
        .sheet(item: $inspecting) { item in
            NavigationStack { inspection(item) }.orbitalSheet()
        }
        .onChange(of: currency) { selected = nil }
        .sensoryFeedback(.success, trigger: feedback)
        .sensoryFeedback(.selection, trigger: selected?.civil)
        // Scrubbing across zero is a threshold worth feeling.
        .sensoryFeedback(.warning, trigger: selected.map { $0.cents < 0 } ?? false) { old, new in new && !old }
    }

    private var markLegend: some View {
        Text("● confirmed  ◆ estimated  ▲ planned")
            .font(.caption2)
            .foregroundStyle(BaryaTokens.instrument)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func results(_ forecast: Forecast) -> some View {
        let trajectory = Trajectory(history: store.wallet?.cashHistory(in: forecast.currency, days: 30) ?? [], forecast: forecast,
                                    code: forecast.currency.rawValue)
        let code = forecast.currency.rawValue
        let shown = selected.flatMap { point in trajectory.all.first { $0.civil == point.civil } } ?? trajectory.projection.first
        Section {
            if store.wallet?.version != forecast.walletVersion {
                Label("The wallet changed since this projection. Pull to refresh.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(BaryaTokens.pending)
            }
            EnamelPane(style: .space, spacing: 10) {
                if let shown {
                    let day = VStack(alignment: .leading, spacing: 2) {
                        Text(shown.civil == forecast.anchorDate ? "Today, \(displayDay(shown.civil))" : displayDay(shown.civil))
                            .font(.subheadline).foregroundStyle(BaryaTokens.instrument)
                        UnitTag(shown.projected ? (shown.civil == forecast.anchorDate ? "Posted" : "Projected") : "Recorded")
                    }
                    let figure = Figure(Int64(shown.cents), code: code, scale: .workspace,
                                        tone: shown.cents < 0 ? BaryaTokens.negative : BaryaTokens.text)
                        .contentTransition(reduceMotion || selected != nil ? .identity : .numericText(value: Double(shown.cents)))
                        .animation(reduceMotion || selected != nil ? nil : .smooth(duration: 0.24), value: shown.cents)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline) { day.fixedSize(); Spacer(); figure }
                        VStack(alignment: .leading, spacing: 6) { day; figure }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("trajectory-readout")
                }
                TrajectoryChart(trajectory: trajectory, height: 220, selection: $selected)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { TrajectoryLegend().fixedSize(); Spacer(); markLegend.fixedSize() }
                    VStack(alignment: .leading, spacing: 6) { TrajectoryLegend(); markLegend }
                }
            }
            .accessibilityHint("Touch and hold the chart, then slide to read any day.")
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            if let shown {
                let dayEvents = forecast.events.enumerated().filter { $0.element.date == shown.civil }
                ForEach(dayEvents, id: \.offset) { index, event in
                    Button { inspect(index, event) } label: { EventLine(event: event, currency: forecast.currency) }
                        .accessibilityHint("Inspects this event")
                }
            }
            readout("Ending, \(displayDay(forecast.points.last?.date ?? forecast.anchorDate))", forecast.endingBalance, code)
            readout("Lowest", forecast.lowestBalance, code)
            if let shortfall = forecast.firstShortfall {
                Label("Cash first falls below zero on \(displayDay(shortfall))", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(BaryaTokens.negative)
            }
            DisclosureGroup {
                LabeledContent("Includes", value: "Cash, chequing and savings in \(code)")
                LabeledContent("Ledger version", value: String(forecast.walletVersion))
                LabeledContent("Rule", value: forecast.calculationVersion)
            } label: {
                Text("Calculation").foregroundStyle(BaryaTokens.text)
            }
        } header: {
            Text("Projected cash balance")
        }
        if let change, change.currency == forecast.currency, change.version == forecast.walletVersion {
            whatChanged(change.comparison, in: forecast)
        }
        if currency == .CAD {
            Section {
                Button(forecast.firstShortfall == nil ? "See milestones in Flight Plan" : "Review shortfall in Flight Plan", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { open(.flightPlan) }
                Button("Trace cash in Gravity", systemImage: "circle.hexagongrid") { open(.gravity) }
                if change?.version == forecast.walletVersion {
                    Button("Explain changes in Black Box", systemImage: "waveform") { open(.blackBox) }
                }
            }.orbitalRows()
        }
        Section {
            Picker("Basis", selection: $basis) {
                ForEach(BasisFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            let rows = forecast.events.enumerated().filter { basis.includes($0.element.basis) }
            if rows.isEmpty {
                Text(forecast.events.isEmpty ? "No dated entries, paycheques or bills in the next \(forecast.points.count) days."
                     : "No \(basis.rawValue.lowercased()) events in this horizon.").foregroundStyle(BaryaTokens.muted)
            }
            ForEach(rows, id: \.offset) { index, event in
                Button { inspect(index, event) } label: {
                    HStack {
                        EventLine(event: event, currency: forecast.currency)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(BaryaTokens.instrument).accessibilityHidden(true)
                    }
                }
                .accessibilityHint(event.paycheck == nil ? "Inspects this event" : "Shows the paycheque breakdown")
            }
        } header: {
            Text("Upcoming events")
        } footer: {
            Text("Confirmed events are posted entries, estimated ones are calculated paycheques, and planned ones are your bills.")
        }
        .orbitalRows()
        bills
        Section("Assumptions") {
            ForEach(forecast.assumptions, id: \.self) { Text($0).font(.footnote).foregroundStyle(BaryaTokens.muted) }
        }
        .orbitalRows()
    }

    private func readout(_ title: String, _ amount: String, _ code: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(BaryaTokens.text)
            Spacer()
            Figure(CostInTime.cents(amount) ?? 0, code: code, scale: .body, tone: amount.hasPrefix("-") ? BaryaTokens.negative : BaryaTokens.text)
        }
        .accessibilityElement(children: .combine)
    }

    private func inspect(_ index: Int, _ event: Forecast.Event) {
        inspecting = event.paycheck.map(Inspection.paycheck) ?? .event(index)
    }

    @ViewBuilder private func inspection(_ item: Inspection) -> some View {
        Form {
            switch item {
            case .paycheck(let check):
                Section {
                    PaycheckBreakdown(paycheck: check, currency: .CAD)
                } footer: {
                    Text("An estimate from recorded shifts, not a payroll statement.")
                }
            case .event(let index):
                if let event = forecast?.events[safe: index], let code = forecast?.currency.rawValue {
                    Section {
                        LabeledContent("Date", value: displayDay(event.date))
                        LabeledContent("Amount") { Figure(CostInTime.cents(event.amount) ?? 0, code: code, scale: .emphasis, signed: true) }
                        LabeledContent("Basis") { Label(event.basis.title, systemImage: event.basis.icon) }
                        LabeledContent("Source", value: event.kind == "obligation" ? "Bill" : event.kind == "entry" ? "Ledger entry" : event.kind.capitalized)
                        LabeledContent("Record") { Text(event.sourceId.uuidString.prefix(8)).font(.footnote.monospaced()) }
                    } header: {
                        Text(event.description)
                    } footer: {
                        Text(event.basis == .confirmed ? "Posted in the ledger, so it is part of confirmed cash."
                             : event.basis == .planned ? "A planned bill. It moves the projection on its due date until you remove it."
                             : "Calculated by Barya; the actual amount may differ.")
                    }
                }
            }
        }
        .navigationTitle(item.id.hasPrefix("p") ? "Estimated paycheque" : "Event")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { inspecting = nil } } }
    }

    @ViewBuilder private var bills: some View {
        let accounts = Dictionary((store.wallet?.accounts ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let retiring = Set(store.local.queue.compactMap { $0.mutation.retire?.id })
        let current = (store.wallet?.plans.obligations ?? []).filter {
            accounts[$0.accountId]?.currency == currency && !retiring.contains($0.id)
        }
        if !current.isEmpty {
            Section {
                ForEach(current) { bill in
                    LabeledContent {
                        Figure(CostInTime.cents(bill.amount) ?? 0, code: currency.rawValue)
                    } label: {
                        Text(bill.name)
                        Text("\(bill.cadence.title) from \(displayDay(bill.firstDue))")
                    }
                    .swipeActions {
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            _ = save(Mutation(kind: .retire, retire: .init(kind: .obligation, id: bill.id)))
                        }
                    }
                }
            } header: {
                Text("Bills")
            } footer: {
                Text("Swipe a bill to remove it from future projections.")
            }
            .orbitalRows()
        }
    }

    /// The diagnostic: the earlier and current ending balance, and each contribution to the difference.
    private func whatChanged(_ comparison: Forecast.Comparison, in forecast: Forecast) -> some View {
        let code = forecast.currency.rawValue
        let opening = CostInTime.cents(comparison.openingChange) ?? 0
        let items = comparison.changes.map { (label: $0.description, date: $0.date, kind: $0.kind, before: $0.before, after: $0.after,
                                              cents: CostInTime.cents($0.change) ?? 0) }
        let scale = max(1, ([opening] + items.map(\.cents)).map { $0.magnitude }.max() ?? 1)
        return Section {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) { endings(comparison, forecast, code) }
                VStack(alignment: .leading, spacing: 8) { endings(comparison, forecast, code) }
            }
            .accessibilityElement(children: .combine)
            if opening != 0 {
                ContributionRow(title: "Today's balance", detail: "Posted since the review", cents: opening, scale: scale, code: code)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let detail = Money.decimal(item.before) == 0 ? "Added, \(displayDay(item.date))"
                    : Money.decimal(item.after) == 0 ? "Removed, \(displayDay(item.date))"
                    : "\(Money.change(item.before, currency: forecast.currency)) to \(Money.change(item.after, currency: forecast.currency)), \(displayDay(item.date))"
                ContributionRow(title: item.label, detail: detail, cents: item.cents, scale: scale, code: code)
            }
            if !comparison.causes.isEmpty {
                DisclosureGroup("What you recorded") {
                    ForEach(comparison.causes, id: \.version) { cause in
                        LabeledContent {
                            Text("Revision \(cause.version)").font(.footnote.monospaced())
                        } label: {
                            Text(Mutation.Kind(rawValue: cause.kind)?.title ?? cause.kind)
                            if !cause.summary.isEmpty { Text(cause.summary) }
                        }
                    }
                }
            }
        } header: {
            Text("What changed since revision \(comparison.fromVersion)")
        } footer: {
            Text("Contributions add up to the change in the ending balance.")
        }
        .orbitalRows()
    }

    @ViewBuilder private func endings(_ comparison: Forecast.Comparison, _ forecast: Forecast, _ code: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            InstrumentLabel("Was")
            Figure(CostInTime.cents(comparison.endingBalance) ?? 0, code: code, scale: .emphasis, tone: BaryaTokens.muted)
        }
        Image(systemName: "arrow.right").foregroundStyle(BaryaTokens.instrument).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
            InstrumentLabel("Now")
            Figure(CostInTime.cents(forecast.endingBalance) ?? 0, code: code, scale: .emphasis)
        }
        Spacer(minLength: 0)
        VStack(alignment: .trailing, spacing: 2) {
            InstrumentLabel("Change")
            Figure(CostInTime.cents(comparison.endingChange) ?? 0, code: code, scale: .emphasis, signed: true)
        }
    }

    private func load() async {
        guard let wallet = store.wallet, let user = store.session?.user.id else { return }
        let key = "forecast-seen-\(user.uuidString)-\(currency.rawValue)"
        let seen = UserDefaults.standard.object(forKey: key) as? Int
        var request = ForecastRequest(currency: currency, anchorDate: ledgerDay(.now), days: horizon)
        if let seen, seen < wallet.version { request.compareVersion = seen }
        do {
            let result: Forecast
            do {
                result = try await store.forecast(request)
            } catch let error as APIError where error.code == "cursor_ahead" && request.compareVersion != nil {
                request.compareVersion = nil
                result = try await store.forecast(request)
            }
            forecast = result
            problem = nil
            if selected.map({ point in !result.points.contains { $0.date == point.civil } && point.projected }) == true { selected = nil }
            if let comparison = result.comparison {
                change = (result.currency, result.walletVersion, comparison)
            }
            UserDefaults.standard.set(result.walletVersion, forKey: key)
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

/// One contribution to a forecast change, drawn as a signed bar against the largest.
private struct ContributionRow: View {
    let title: String
    let detail: String
    let cents: Int64
    let scale: UInt64
    let code: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(BaryaTokens.text)
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(BaryaTokens.instrument)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 4) {
                Figure(cents, code: code, scale: .body, signed: true, tone: cents < 0 ? BaryaTokens.negative : BaryaTokens.positive)
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Rectangle()
                        .fill(cents < 0 ? BaryaTokens.negative : BaryaTokens.positive)
                        .frame(width: max(2, 88 * CGFloat(cents.magnitude) / CGFloat(scale)), height: 4)
                }
                .frame(width: 88)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

struct ObligationForm: View {
    let wallet: Wallet
    let currency: Currency
    let save: (Mutation) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var accountId: UUID?
    @State private var amount = ""
    @State private var cadence = Obligation.Cadence.monthly
    @State private var firstDue = Date.now

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var payers: [Account] { wallet.accounts.filter { $0.kind != .credit } }
    private var account: Account? { payers.first { $0.id == accountId } }
    private var wireAmount: String? { Money.wire(amount, allowNegative: false) }
    private var draft: Obligation? {
        guard isSafeLabel(trimmedName, limit: 80), let account, let wireAmount else { return nil }
        return Obligation(name: trimmedName, accountId: account.id, amount: wireAmount, cadence: cadence, firstDue: ledgerDay(firstDue))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Bill") {
                    TextField("Name", text: $name).accessibilityIdentifier("bill-name")
                    if !trimmedName.isEmpty && !isSafeLabel(trimmedName, limit: 80) {
                        Text("Use up to 80 characters with no control characters.").font(.caption).foregroundStyle(BaryaTokens.negative)
                    }
                    Picker("Paying account", selection: $accountId) {
                        Text("Select account").tag(UUID?.none)
                        ForEach(payers) { account in
                            Text("\(account.name) · \(account.currency.rawValue)").tag(Optional(account.id))
                        }
                    }
                    HStack {
                        TextField("Amount", text: $amount).keyboardType(.decimalPad).monospacedDigit()
                            .accessibilityIdentifier("bill-amount")
                        Text((account?.currency ?? currency).rawValue).font(.caption.monospaced()).foregroundStyle(BaryaTokens.muted)
                    }
                    if !amount.isEmpty && wireAmount == nil {
                        Text("Enter a positive amount with up to 12 whole digits and two decimal places.")
                            .font(.caption).foregroundStyle(BaryaTokens.negative)
                    }
                }
                Section {
                    Picker("Repeats", selection: $cadence) {
                        ForEach(Obligation.Cadence.allCases) { item in Text(item.title).tag(item) }
                    }
                    DatePicker("First due", selection: $firstDue, displayedComponents: .date)
                } footer: {
                    Text("Bills are planned amounts. They appear in the forecast on each due date until you remove them.")
                }
            }
            .navigationTitle(Mutation.Kind.obligation.title)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let draft, save(Mutation(kind: .obligation, obligation: draft)) { dismiss() }
                    }
                    .disabled(draft == nil)
                    .accessibilityIdentifier("save-bill")
                }
            }
            .onAppear { accountId = payers.first { $0.currency == currency }?.id }
        }
    }
}
