import Charts
import SwiftUI

struct ScenarioView: View {
    let store: WalletStore
    @State private var input = Input()
    @State private var preview: ScenarioPreview?
    @State private var requested: Input?
    @State private var selectedDay: String?
    @State private var calculating = false
    @State private var problem: String?
    @FocusState private var field: Field?

    private enum Field { case name, amount }

    private struct Input: Equatable {
        var currency = Currency.CAD
        var direction = ScenarioRequest.Direction.expense
        var name = ""
        var amount = ""
        var daysFromToday = 7
        var horizon = 30

        func request(now: Date = .now) -> ScenarioRequest? {
            let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, cleaned.unicodeScalars.count <= 80,
                  !cleaned.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  let value = Money.wire(amount, allowNegative: false),
                  (1...horizon).contains(daysFromToday),
                  let date = Calendar.current.date(byAdding: .day, value: daysFromToday, to: now) else { return nil }
            return ScenarioRequest(currency: currency, anchorDate: ledgerDay(now), days: horizon, branches: [
                .init(id: "baseline", name: "Baseline", events: []),
                .init(id: "proposal", name: cleaned, events: [
                    .init(date: ledgerDay(date), description: cleaned, direction: direction, amount: value)
                ])
            ])
        }
    }

    var body: some View {
        Form {
            Section {
                Text("Compare a proposed purchase or income with holding today’s balance. Choose the horizon and date of the event.")
                    .foregroundStyle(BaryaTokens.muted)
            }
            Section {
                Picker("Currency", selection: $input.currency) {
                    ForEach(Currency.allCases) { currency in Text(currency.rawValue).tag(currency) }
                }
                Picker("Type", selection: $input.direction) {
                    ForEach(ScenarioRequest.Direction.allCases) { direction in Text(direction.title).tag(direction) }
                }
                TextField("Description", text: $input.name).focused($field, equals: .name)
                    .accessibilityIdentifier("scenario-name")
                TextField("Amount", text: $input.amount).keyboardType(.decimalPad).monospacedDigit()
                    .focused($field, equals: .amount).accessibilityIdentifier("scenario-amount")
                Stepper(value: $input.daysFromToday, in: 1...input.horizon) {
                    Text("\(input.daysFromToday) days from today")
                }
                Picker("Time horizon", selection: $input.horizon) {
                    ForEach([7, 30, 60, 90], id: \.self) { days in Text("\(days) days").tag(days) }
                }
                .onChange(of: input.horizon) { _, horizon in
                    input.daysFromToday = min(input.daysFromToday, horizon)
                }
                Button(calculating ? "Calculating" : "Compare scenarios") {
                    field = nil
                    Task { await calculate() }
                }
                    .disabled(calculating || input.request() == nil || store.connection == .expired)
            } header: {
                Text("Proposed change")
            } footer: {
                Text("Only the event above changes future cash in this comparison.")
            }
            if let problem { Text(problem).foregroundStyle(BaryaTokens.negative) }
            if let preview, requested == input {
                results(preview)
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(BaryaTokens.canvas)
        .navigationTitle("Multiverse")
        .onChange(of: input) { _, _ in problem = nil }
    }

    private func calculate() async {
        guard let request = input.request(), !calculating else { return }
        let calculatingInput = input
        calculating = true
        problem = nil
        defer { calculating = false }
        do {
            let result = try await store.previewScenario(request)
            if input == calculatingInput {
                requested = calculatingInput
                preview = result
                selectedDay = nil
            }
        } catch {
            if input == calculatingInput && !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    @ViewBuilder private func results(_ result: ScenarioPreview) -> some View {
        Section {
            LabeledContent("Opening balance", value: Money.label(result.openingBalance, currency: result.currency))
            if store.wallet?.version != result.walletVersion {
                Label("The wallet has changed since this calculation. Compare again for current amounts.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(BaryaTokens.pending)
            }
            Chart(result.branches) { branch in
                ForEach(branch.points) { point in
                    LineMark(x: .value("Date", point.date), y: .value("Projected balance", chartValue(point.balance)))
                        .foregroundStyle(by: .value("Scenario", branch.id))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: branch.id == "baseline" ? [4, 3] : []))
                        .accessibilityLabel(Text("\(branch.name) on \(point.date)"))
                        .accessibilityValue(Text(Money.label(point.balance, currency: result.currency)))
                }
                if let selectedDay, let point = branch.points.first(where: { $0.date == selectedDay }) {
                    PointMark(x: .value("Date", point.date), y: .value("Projected balance", chartValue(point.balance)))
                        .foregroundStyle(by: .value("Scenario", branch.id))
                        .accessibilityHidden(true)
                }
            }
            .chartForegroundStyleScale(domain: result.branches.map(\.id), range: [BaryaTokens.chartIncome, BaryaTokens.chartProjection])
            .chartLegend(.hidden)
            .chartXSelection(value: $selectedDay)
            .chartXAxis {
                AxisMarks(values: [result.branches.first?.points.first?.date, result.branches.first?.points.last?.date].compactMap { $0 }) { tick in
                    AxisValueLabel {
                        if let date = tick.as(String.self) { Text(String(date.suffix(5))) }
                    }
                }
            }
            .frame(height: 190)
            .accessibilityLabel("Projected balances over \(result.branches.first?.points.count ?? 0) days")
            if let selectedDay {
                ForEach(result.branches) { branch in
                    if let point = branch.points.first(where: { $0.date == selectedDay }) {
                        LabeledContent("\(branch.name) on \(point.date)", value: Money.label(point.balance, currency: result.currency))
                    }
                }
            }
        } header: {
            Text("Projected balances")
        } footer: {
            Text("Wallet revision \(result.walletVersion) · Rule \(result.calculationVersion)")
        }
        ForEach(result.branches) { branch in
            Section(branch.name) {
                LabeledContent("Closing balance", value: Money.label(branch.endingBalance, currency: result.currency))
                LabeledContent("Lowest balance", value: Money.label(branch.lowestBalance, currency: result.currency))
                if let date = branch.firstShortfall { LabeledContent("First shortfall", value: date) }
            }
        }
    }

    private func chartValue(_ amount: String) -> Double {
        NSDecimalNumber(decimal: Money.decimal(amount) ?? 0).doubleValue
    }
}
