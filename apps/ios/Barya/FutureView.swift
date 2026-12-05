import Charts
import SwiftUI

/// The forward cash forecast. Every amount shown comes from the server response.
struct FutureView: View {
    let store: WalletStore
    @State private var currency = Currency.CAD
    @State private var forecast: Forecast?
    @State private var change: (currency: Currency, version: Int, comparison: Forecast.Comparison)?
    @State private var problem: String?
    @State private var paycheck: Forecast.Paycheck?
    @State private var addingBill = false
    @State private var feedback = 0

    private struct Request: Equatable {
        let currency: Currency
        let version: Int?
    }

    var body: some View {
        Form {
            Section {
                Picker("Currency", selection: $currency) {
                    ForEach(Currency.allCases) { item in Text(item.rawValue).tag(item) }
                }
                Button("Add bill", systemImage: Mutation.Kind.obligation.icon) { addingBill = true }
                    .disabled(store.wallet?.accounts.contains { $0.kind != .credit } != true)
            }
            if let problem { Text(problem).foregroundStyle(BaryaTokens.negative) }
            if let forecast, forecast.currency == currency {
                results(forecast)
            } else if problem == nil {
                // A spinner here makes SwiftUI render on its async thread, where the main-actor color tokens trap.
                Text("Projecting cash").foregroundStyle(BaryaTokens.muted)
            }
        }
        .scrollContentBackground(.hidden)
        .background(BaryaTokens.canvas)
        .task(id: Request(currency: currency, version: store.wallet?.version)) { await load() }
        .refreshable {
            await store.sync()
            await load()
        }
        .sheet(isPresented: $addingBill) {
            if let wallet = store.wallet {
                ObligationForm(wallet: wallet, currency: currency, save: save).presentationDragIndicator(.visible)
            }
        }
        .sheet(item: $paycheck) { check in
            NavigationStack {
                Form {
                    Section {
                        PaycheckBreakdown(paycheck: check, currency: .CAD)
                    } footer: {
                        Text("An estimate from recorded shifts, not a payroll statement.")
                    }
                }
                .navigationTitle("Estimated paycheque")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { paycheck = nil } } }
            }
            .presentationDragIndicator(.visible)
        }
        .sensoryFeedback(.success, trigger: feedback)
    }

    @ViewBuilder private func results(_ forecast: Forecast) -> some View {
        let byDate = Dictionary(forecast.points.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
        Section {
            if store.wallet?.version != forecast.walletVersion {
                Label("The wallet changed since this projection. Pull to refresh.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(BaryaTokens.pending)
            }
            Chart {
                ForEach(forecast.points) { point in
                    LineMark(x: .value("Date", day(point.date), unit: .day), y: .value("Projected balance", chartValue(point.balance)))
                        .foregroundStyle(BaryaTokens.chartProjection)
                        .accessibilityLabel(Text(displayDay(point.date)))
                        .accessibilityValue(Text(Money.label(point.balance, currency: forecast.currency)))
                }
                ForEach(Array(forecast.events.enumerated()), id: \.offset) { _, event in
                    if let point = byDate[event.date] {
                        PointMark(x: .value("Date", day(point.date), unit: .day), y: .value("Projected balance", chartValue(point.balance)))
                            .foregroundStyle(by: .value("Basis", event.basis.title))
                            .accessibilityHidden(true)
                    }
                }
                if forecast.firstShortfall != nil {
                    RuleMark(y: .value("Zero", 0)).foregroundStyle(BaryaTokens.negative).lineStyle(StrokeStyle(dash: [4, 3]))
                }
            }
            .chartForegroundStyleScale(["Confirmed": BaryaTokens.chartIncome, "Estimated": BaryaTokens.primary,
                                        "Planned": BaryaTokens.chartExpense])
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) {
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            .frame(height: 220)
            .accessibilityLabel("Projected \(forecast.currency.rawValue) balance over \(forecast.points.count) days")
            LabeledContent("Today, \(displayDay(forecast.anchorDate))", value: Money.label(forecast.openingBalance, currency: forecast.currency))
            LabeledContent("Ending, \(forecast.points.last?.date ?? "")", value: Money.label(forecast.endingBalance, currency: forecast.currency))
            LabeledContent("Lowest", value: Money.label(forecast.lowestBalance, currency: forecast.currency))
            if let shortfall = forecast.firstShortfall {
                Label("Cash first falls below zero on \(displayDay(shortfall))", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(BaryaTokens.negative)
            }
        } header: {
            Text("Projected cash balance")
        } footer: {
            Text("Cash, chequing and savings in \(forecast.currency.rawValue). Wallet revision \(forecast.walletVersion) · Rule \(forecast.calculationVersion)")
        }
        if let change, change.currency == forecast.currency, change.version == forecast.walletVersion {
            whatChanged(change.comparison, in: forecast)
        }
        Section("Upcoming events") {
            if forecast.events.isEmpty {
                Text("No dated entries, paycheques or bills in the next 60 days.").foregroundStyle(BaryaTokens.muted)
            }
            ForEach(Array(forecast.events.enumerated()), id: \.offset) { _, event in
                if let check = event.paycheck {
                    Button { paycheck = check } label: { EventRow(event: event, currency: forecast.currency, detail: true) }
                        .accessibilityHint("Shows the paycheque breakdown")
                } else {
                    EventRow(event: event, currency: forecast.currency, detail: false)
                }
            }
        }
        bills
        Section("Assumptions") {
            ForEach(forecast.assumptions, id: \.self) { Text($0).font(.footnote).foregroundStyle(BaryaTokens.muted) }
        }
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
                        Text(Money.label(bill.amount, currency: currency)).monospacedDigit()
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
        }
    }

    private func whatChanged(_ comparison: Forecast.Comparison, in forecast: Forecast) -> some View {
        let label = { (value: String) in Money.label(value, currency: forecast.currency) }
        let signed = { (value: String) in Money.change(value, currency: forecast.currency) }
        return Section {
            Text("Ending balance was \(label(comparison.endingBalance)) and is now \(label(forecast.endingBalance)), a change of \(signed(comparison.endingChange)).")
            if Money.decimal(comparison.openingChange) != 0 {
                Text("Today's balance changed by \(signed(comparison.openingChange)).")
            }
            ForEach(Array(comparison.changes.enumerated()), id: \.offset) { _, item in
                Group {
                    if Money.decimal(item.before) == 0 {
                        Text("Added \(item.description) on \(displayDay(item.date)): \(signed(item.after)).")
                    } else if Money.decimal(item.after) == 0 {
                        Text("Removed \(item.description) on \(displayDay(item.date)), which was \(signed(item.before)).")
                    } else {
                        Text("\(item.description) on \(displayDay(item.date)) moved from \(signed(item.before)) to \(signed(item.after)), a change of \(signed(item.change)).")
                    }
                }
                .monospacedDigit()
            }
            if !comparison.causes.isEmpty {
                DisclosureGroup("What you recorded") {
                    ForEach(comparison.causes, id: \.version) { cause in
                        LabeledContent {
                            Text("Revision \(cause.version)").monospacedDigit()
                        } label: {
                            Text(Mutation.Kind(rawValue: cause.kind)?.title ?? cause.kind)
                            if !cause.summary.isEmpty { Text(cause.summary) }
                        }
                    }
                }
            }
        } header: {
            Text("What changed since revision \(comparison.fromVersion)")
        }
    }

    private func load() async {
        guard let wallet = store.wallet, let user = store.session?.user.id else { return }
        let key = "forecast-seen-\(user.uuidString)-\(currency.rawValue)"
        let seen = UserDefaults.standard.object(forKey: key) as? Int
        var request = ForecastRequest(currency: currency, anchorDate: ledgerDay(.now), days: 60)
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

    private func day(_ value: String) -> Date {
        (try? Date(value, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day())) ?? .distantPast
    }

    private func chartValue(_ amount: String) -> Double {
        NSDecimalNumber(decimal: Money.decimal(amount) ?? 0).doubleValue
    }
}

private struct EventRow: View {
    let event: Forecast.Event
    let currency: Currency
    let detail: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(event.description).foregroundStyle(BaryaTokens.text)
                HStack(spacing: 6) {
                    Text(displayDay(event.date)).monospacedDigit()
                    Label(event.basis.title, systemImage: event.basis.icon)
                }
                .font(.caption).foregroundStyle(BaryaTokens.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(Money.change(event.amount, currency: currency))
                .font(.subheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(event.amount.hasPrefix("-") ? BaryaTokens.text : BaryaTokens.positive)
            if detail {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(BaryaTokens.muted).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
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
