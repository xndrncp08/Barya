import Charts
import SwiftUI

struct Dashboard: View {
    let store: WalletStore
    let showWallet: () -> Void
    let showQueue: () -> Void
    let edit: (Mutation.Kind) -> Void
    let settings: SettingsView
    @State private var selectedCurrency = Currency.CAD
    @State private var forecasts: [Currency: Forecast] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 27) {
                ViewThatFits(in: .horizontal) {
                    HStack { header; Spacer(minLength: 16); SyncStatus(store: store, action: showQueue); settingsLink }
                    VStack(alignment: .leading, spacing: 8) { header; HStack { SyncStatus(store: store, action: showQueue); settingsLink } }
                }
                if let wallet = store.wallet {
                    glance(wallet)
                    if let forecast = forecasts[selectedCurrency] {
                        TodayBriefCard(brief: TodayBrief(forecast), currency: selectedCurrency)
                    }
                    quickActions(wallet)
                    if !wallet.plans.employments.isEmpty {
                        CostInTimeCard(rate: forecasts[.CAD].flatMap { CostInTime.rate($0.events) })
                    }
                    activity(wallet)
                    recent(wallet)
                } else {
                    WalletUnavailable(store: store)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 19)
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
        }
        .background(BaryaTokens.canvas)
        .foregroundStyle(BaryaTokens.text)
        .toolbar(.hidden, for: .navigationBar)
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            await store.sync()
            await loadForecasts()
        }
        .task(id: ForecastKey(version: store.wallet?.version, currency: selectedCurrency)) { await loadForecasts() }
        .onChange(of: availableCurrencies, initial: true) { _, values in
            if !values.contains(selectedCurrency) { selectedCurrency = values[0] }
        }
    }

    private struct ForecastKey: Equatable {
        let version: Int?
        let currency: Currency
    }

    /// The selected currency's forecast for the brief, and CAD paycheques for cost in time.
    private func loadForecasts() async {
        guard store.wallet != nil else { return }
        for currency in Set([selectedCurrency, .CAD]) where currency == selectedCurrency || store.wallet?.plans.employments.isEmpty == false {
            if let result = try? await store.forecast(ForecastRequest(currency: currency, anchorDate: ledgerDay(.now), days: 60)) {
                forecasts[currency] = result
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            OrbitLockup()
            Text("Your overview").font(.system(.largeTitle, design: .serif))
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var availableCurrencies: [Currency] {
        let used = Set(store.wallet?.accounts.map(\.currency) ?? [])
        return used.isEmpty ? [.CAD] : Currency.allCases.filter { used.contains($0) }
    }

    private func glance(_ wallet: Wallet) -> some View {
        let balance = wallet.cashHistory(in: selectedCurrency, days: 1).last?.balance ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { balanceLabel; Spacer(minLength: 12); currencyPicker }
                VStack(alignment: .leading, spacing: 5) { balanceLabel; currencyPicker }
            }
            Text(Money.label(balance, currency: selectedCurrency))
                .font(.system(.largeTitle, design: .default, weight: .medium))
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: balance)
                .accessibilityIdentifier("available-balance")
            Rectangle().fill(BaryaTokens.parchment.opacity(0.28)).frame(height: 1)
            Text("Confirmed cash, chequing and savings")
                .font(.subheadline)
                .foregroundStyle(BaryaTokens.parchment.opacity(0.88))
        }
        .padding(20)
        .foregroundStyle(BaryaTokens.parchment)
        .background(BaryaTokens.forest, in: RoundedRectangle(cornerRadius: 17))
    }

    private var settingsLink: some View {
        NavigationLink { settings } label: {
            Image(systemName: "gearshape").font(.title3).frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Settings")
    }

    private var balanceLabel: some View {
        Label("Cash balance", systemImage: "sparkle")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(BaryaTokens.citron)
    }

    @ViewBuilder private var currencyPicker: some View {
        if availableCurrencies.count < 2 {
            Text(selectedCurrency.rawValue).font(.subheadline.monospaced())
                .accessibilityLabel("Balance currency, \(selectedCurrency.rawValue)")
        } else {
            Menu {
                Picker("Currency", selection: $selectedCurrency) {
                    ForEach(availableCurrencies) { currency in Text(currency.rawValue).tag(currency) }
                }
            } label: {
                Label(selectedCurrency.rawValue, systemImage: "chevron.down")
                    .font(.subheadline.monospaced())
                    .frame(minHeight: 44)
                    .foregroundStyle(BaryaTokens.parchment)
            }
            .accessibilityLabel("Balance currency, \(selectedCurrency.rawValue)")
        }
    }

    private func quickActions(_ wallet: Wallet) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { actionButtons(wallet) }
            VStack(spacing: 10) { actionButtons(wallet) }
        }
    }

    @ViewBuilder private func actionButtons(_ wallet: Wallet) -> some View {
        Button { edit(wallet.accounts.isEmpty ? .account : .expense) } label: {
            Label(wallet.accounts.isEmpty ? "New account" : "Log expense", systemImage: "plus")
        }
        .buttonStyle(PrimaryAction())
        Button(action: showWallet) {
            Label("Wallet", systemImage: "wallet.pass").font(.headline)
                .padding(.horizontal, 16).frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
    }

    private func activity(_ wallet: Wallet) -> some View {
        let days = wallet.activity(in: selectedCurrency)
        return VStack(alignment: .leading, spacing: 10) {
            sectionHeading("Cash flow")
            if days.isEmpty {
                Text("Confirmed income and expenses appear here as you log them.")
                    .font(.subheadline).foregroundStyle(BaryaTokens.muted).padding(.vertical, 8)
            } else {
                Chart(days) { item in
                    BarMark(x: .value("Date", item.date), y: .value("Income", chartValue(item.income)))
                        .foregroundStyle(by: .value("Flow", "Income"))
                        .position(by: .value("Flow", "Income"))
                        .accessibilityLabel(Text("Income on \(item.date)"))
                        .accessibilityValue(Text(Money.label(item.income, currency: selectedCurrency)))
                    BarMark(x: .value("Date", item.date), y: .value("Spending", chartValue(item.spending)))
                        .foregroundStyle(by: .value("Flow", "Spending"))
                        .position(by: .value("Flow", "Spending"))
                        .accessibilityLabel(Text("Spending on \(item.date)"))
                        .accessibilityValue(Text(Money.label(item.spending, currency: selectedCurrency)))
                }
                .chartForegroundStyleScale(["Income": BaryaTokens.chartIncome, "Spending": BaryaTokens.chartExpense])
                .chartXAxis(.hidden)
                .frame(height: 160)
                .accessibilityLabel("Confirmed cash flow in \(selectedCurrency.rawValue)")
                if let first = days.first?.date, let last = days.last?.date {
                    HStack {
                        Text(first)
                        if first != last {
                            Spacer()
                            Text(last)
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(BaryaTokens.muted)
                    .accessibilityHidden(true)
                }
                Text("Latest \(days.count) dates with activity · \(selectedCurrency.rawValue)")
                    .font(.caption).foregroundStyle(BaryaTokens.muted)
            }
        }
        .padding(.top, 2)
    }

    private func recent(_ wallet: Wallet) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack { sectionHeading("Recent ledger entries"); Spacer(minLength: 12); seeAll }
                VStack(alignment: .leading) { sectionHeading("Recent ledger entries"); seeAll }
            }
            if wallet.entries.isEmpty {
                Text("No confirmed entries yet.").font(.subheadline).foregroundStyle(BaryaTokens.muted)
            }
            ForEach(Array(wallet.entries.prefix(4))) { entry in
                EntryRow(entry: entry)
                Divider().overlay(BaryaTokens.border)
            }
        }
    }

    private var seeAll: some View {
        Button("View wallet", action: showWallet).font(.subheadline.weight(.semibold)).frame(minHeight: 44)
    }

    private func sectionHeading(_ label: String) -> some View {
        Text(label).font(.system(.title2, design: .serif)).accessibilityAddTraits(.isHeader)
    }

    private func chartValue(_ amount: Decimal) -> Double {
        NSDecimalNumber(decimal: amount).doubleValue
    }
}

struct WalletUnavailable: View {
    let store: WalletStore

    var body: some View {
        if store.connection == .connecting {
            ProgressView("Loading confirmed wallet").frame(maxWidth: .infinity).padding(30)
        } else {
            ContentUnavailableView {
                Label("Wallet unavailable", systemImage: "tray")
            } description: {
                Text("Connect to load your wallet before saving an offline entry.")
            } actions: {
                Button("Check connection") { Task { await store.sync() } }
                    .disabled(store.connection == .expired)
            }
        }
    }
}
