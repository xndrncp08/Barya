import Charts
import SwiftUI

struct ChronosView: View {
    let store: WalletStore
    @State private var currency = Currency.CAD
    @State private var days = 30
    @State private var offset = 0.0
    @State private var showFuture = false

    var body: some View {
        Group {
            if let wallet = store.wallet {
                if showFuture { FutureView(store: store) } else { history(wallet) }
            } else {
                WalletUnavailable(store: store)
            }
        }
        .navigationTitle("Chronos")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Timeline", selection: $showFuture) {
                    Text("History").tag(false)
                    Text("Future").tag(true)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
    }

    private func history(_ wallet: Wallet) -> some View {
        let points = wallet.cashHistory(in: currency, days: days)
        let selected = points[max(0, points.count - 1 - Int(offset))]
        return Form {
            Section {
                Picker("Currency", selection: $currency) {
                    ForEach(Currency.allCases) { item in Text(item.rawValue).tag(item) }
                }
                Picker("History", selection: $days) {
                    ForEach([7, 30, 90], id: \.self) { day in Text("\(day) days").tag(day) }
                }
                .onChange(of: days) { _, _ in offset = 0 }
            }
            Section {
                LabeledContent(selected.date) {
                    Text(Money.label(selected.balance, currency: currency)).monospacedDigit().fontWeight(.semibold)
                }
                Chart(points) { point in
                    LineMark(x: .value("Date", point.date), y: .value("Balance", chartValue(point.balance)))
                        .foregroundStyle(BaryaTokens.chartIncome)
                        .accessibilityLabel(Text(point.date))
                        .accessibilityValue(Text(Money.label(point.balance, currency: currency)))
                    if point.id == selected.id {
                        PointMark(x: .value("Date", point.date), y: .value("Balance", chartValue(point.balance)))
                            .foregroundStyle(BaryaTokens.chartIncome)
                            .accessibilityHidden(true)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: [points.first?.date, points.last?.date].compactMap { $0 }) { tick in
                        AxisValueLabel {
                            if let date = tick.as(String.self) { Text(String(date.suffix(5))) }
                        }
                    }
                }
                .frame(height: 220)
                Slider(value: $offset, in: 0...Double(days - 1), step: 1) {
                    Text("Explore earlier days")
                }
                .accessibilityValue(Text("\(selected.date), \(Money.label(selected.balance, currency: currency))"))
            } header: {
                Text("Historical cash balance")
            } footer: {
                Text("Includes posted cash, chequing and savings activity through the selected day.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(BaryaTokens.canvas)
    }

    private func chartValue(_ amount: Decimal) -> Double {
        NSDecimalNumber(decimal: amount).doubleValue
    }
}
