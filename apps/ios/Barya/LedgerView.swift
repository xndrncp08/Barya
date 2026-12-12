import Charts
import SwiftUI

/// Money pairs an account overview with the searchable ledger.
struct LedgerView: View {
    let store: WalletStore
    let showQueue: () -> Void
    let edit: (Mutation.Kind) -> Void
    @Binding var showAutopilot: Bool
    @State private var search = ""
    @State private var reversing: Entry?
    @State private var feedback = 0

    var body: some View {
        Group {
            if let wallet = store.wallet {
                ledger(wallet)
                    .searchable(text: $search, prompt: "Search ledger")
            } else {
                WalletUnavailable(store: store)
            }
        }
        .navigationTitle("Money")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Autopilot", systemImage: "flowchart") { showAutopilot = true }.disabled(store.wallet == nil)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    IfWalletActions(wallet: store.wallet, edit: edit)
                } label: {
                    Label("Add to wallet", systemImage: "plus")
                }
                .disabled(store.wallet == nil)
                .accessibilityIdentifier("wallet-add")
            }
        }
        .refreshable { await store.sync() }
        .navigationDestination(isPresented: $showAutopilot) { AutopilotView(store: store) }
        .confirmationDialog("Reverse this entry?", isPresented: Binding(get: { reversing != nil }, set: { if !$0 { reversing = nil } }),
                            titleVisibility: .visible, presenting: reversing) { entry in
            Button("Queue reversal", role: .destructive) { reverse(entry) }
        } message: { entry in
            Text("\(entry.description) stays in the ledger and an offsetting entry is added.")
        }
        .sensoryFeedback(.success, trigger: feedback)
    }

    private func ledger(_ wallet: Wallet) -> some View {
        let accounts = Dictionary(wallet.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let visible = search.isEmpty ? wallet.entries : wallet.entries.filter { entry in
            [entry.description, entry.kind.title, accounts[entry.accountId] ?? "", entry.date]
                .contains { $0.localizedStandardContains(search) }
        }
        return List {
            if search.isEmpty && !wallet.accounts.isEmpty {
                Section {
                    PositionReadout(accounts: wallet.accounts, sync: SyncStatus(store: store, action: showQueue))
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            } else {
                Section { SyncStatus(store: store, action: showQueue) }.orbitalRows()
            }
            if search.isEmpty {
                Section {
                    if wallet.accounts.isEmpty {
                        Button("Add an account", systemImage: "plus.circle") { edit(.account) }
                    }
                    ForEach(wallet.accounts) { account in
                        NavigationLink {
                            ReconciliationView(account: account, store: store)
                        } label: {
                            AccountRow(account: account)
                        }
                    }
                } header: {
                    Text("Accounts")
                } footer: {
                    Text("Select an account to compare it with a statement.")
                }
                .orbitalRows()
                let days = wallet.activity(in: .CAD)
                if !days.isEmpty {
                    Section {
                        CashFlowChart(days: days)
                    } header: {
                        Text("Cash flow")
                    } footer: {
                        Text("Confirmed income and spending on the latest \(days.count) dates with activity, CAD.")
                    }
                    .orbitalRows()
                }
            }
            Section {
                if visible.isEmpty {
                    Text(search.isEmpty ? "No confirmed entries" : "No entries match your search")
                        .foregroundStyle(BaryaTokens.muted)
                }
                ForEach(visible) { entry in
                    NavigationLink {
                        EntryDetail(entry: entry, store: store)
                    } label: { EntryRow(entry: entry, accountName: accounts[entry.accountId]) }
                    .swipeActions {
                        if isReversible(entry, in: wallet) {
                            Button("Reverse", systemImage: Entry.Kind.reversal.icon, role: .destructive) { reversing = entry }
                        }
                    }
                }
            } header: {
                Text("Confirmed ledger")
            } footer: {
                if search.isEmpty && !visible.isEmpty { Text("Swipe an entry to reverse it. Reversals keep the original.") }
            }
            .orbitalRows()
        }
        .orbitalList()
    }

    private func isReversible(_ entry: Entry, in wallet: Wallet) -> Bool {
        entry.kind != .reversal && !wallet.entries.contains { $0.reversalOf == entry.id }
            && !store.local.queue.contains { $0.mutation.entryId == entry.id }
    }

    private func reverse(_ entry: Entry) {
        if store.enqueue(Mutation(kind: .reverse, date: max(entry.date, ledgerDay(.now)), entryId: entry.id)) {
            feedback += 1
            Task { await store.sync() }
        }
    }
}

/// Totals per currency: cash, chequing and savings against card balances, in exact cents.
private struct PositionReadout: View {
    let accounts: [Account]
    let sync: SyncStatus
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let currencies = Currency.allCases.filter { code in accounts.contains { $0.currency == code } }
        let header = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 8))
        return Pane(spacing: 12) {
            header {
                HStack(spacing: 8) {
                    Image(systemName: "wallet.bifold").foregroundStyle(BaryaTokens.focus).accessibilityHidden(true)
                    Text("Wallet position")
                        .accessibilityAddTraits(.isHeader)
                }
                .font(.headline)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                sync
            }
            ForEach(currencies) { code in
                let held = accounts.filter { $0.currency == code }
                let cash = held.filter { $0.kind != .credit }.reduce(Int64(0)) { $0 + (CostInTime.cents($1.balance) ?? 0) }
                let credit = held.filter { $0.kind == .credit }.reduce(Int64(0)) { $0 + (CostInTime.cents($1.balance) ?? 0) }
                VStack(alignment: .leading, spacing: 8) {
                    InstrumentLabel("Net · \(code.rawValue)")
                    Figure(cash + credit, code: code.rawValue, scale: .workspace)
                    header {
                        cell("Cash", cash, code)
                        cell("Cards", credit, code, tone: credit < 0 ? BaryaTokens.negative : BaryaTokens.text)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func cell(_ title: String, _ cents: Int64, _ code: Currency, tone: Color = BaryaTokens.text) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            InstrumentLabel(title)
            Text(FigureText.plain(cents, code: code.rawValue))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tone)
                .accessibilityLabel(FigureText.spoken(cents, code: code.rawValue))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(BaryaTokens.surfaceRaised, in: .rect(cornerRadius: 10))
    }
}

private struct AccountRow: View {
    let account: Account
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            if !typeSize.isAccessibilitySize {
                Image(systemName: account.kind.icon).foregroundStyle(BaryaTokens.focus)
                    .frame(width: 34, height: 34)
                    .background(BaryaTokens.surfaceRaised, in: .rect(cornerRadius: 9))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name).foregroundStyle(BaryaTokens.text)
                Text("\(account.kind.title) · \(account.currency.rawValue)").font(.caption.monospaced()).foregroundStyle(BaryaTokens.instrument)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Figure(CostInTime.cents(account.balance) ?? 0, code: account.currency.rawValue, scale: .body,
                   tone: account.balance.hasPrefix("-") ? BaryaTokens.negative : BaryaTokens.text)
        }
    }
}

private struct CashFlowChart: View {
    let days: [DailyActivity]

    var body: some View {
        Chart(days) { item in
            BarMark(x: .value("Date", item.date), y: .value("Income", Trajectory.cents(item.income)))
                .foregroundStyle(by: .value("Flow", "Income"))
                .position(by: .value("Flow", "Income"))
                .accessibilityLabel(Text("Income on \(item.date)"))
                .accessibilityValue(Text(Money.label(item.income, currency: .CAD)))
            BarMark(x: .value("Date", item.date), y: .value("Spending", Trajectory.cents(item.spending)))
                .foregroundStyle(by: .value("Flow", "Spending"))
                .position(by: .value("Flow", "Spending"))
                .accessibilityLabel(Text("Spending on \(item.date)"))
                .accessibilityValue(Text(Money.label(item.spending, currency: .CAD)))
        }
        .chartForegroundStyleScale(["Income": BaryaTokens.chartIncome, "Spending": BaryaTokens.chartExpense])
        .chartLegend(position: .top, alignment: .leading)
        .chartXAxis(.hidden)
        .centsAxis("CAD")
        .frame(height: 140)
        .padding(.vertical, 6)
        .accessibilityLabel("Confirmed cash flow in CAD")
    }
}

private struct IfWalletActions: View {
    let wallet: Wallet?
    let edit: (Mutation.Kind) -> Void

    var body: some View {
        ForEach([Mutation.Kind.account, .expense, .income, .transfer]) { kind in
            Button(kind.title, systemImage: kind.icon) { edit(kind) }
                .disabled(isUnavailable(kind))
        }
    }

    private func isUnavailable(_ kind: Mutation.Kind) -> Bool {
        guard let wallet else { return true }
        if kind == .account { return false }
        if kind == .transfer {
            return !Dictionary(grouping: wallet.accounts, by: \.currency).values.contains { $0.count >= 2 }
        }
        return wallet.accounts.isEmpty
    }
}

/// A dense ledger row: date column, description over kind and account, and a signed tabular amount.
struct EntryRow: View {
    let entry: Entry
    var accountName: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var sign: Int64 {
        switch entry.kind {
        case .expense: -1
        case .income: 1
        default: 0
        }
    }

    var body: some View {
        let cents = CostInTime.cents(entry.amount) ?? 0
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        layout {
            Text(shortDay(entry.date)).font(.caption.monospaced()).foregroundStyle(BaryaTokens.instrument)
                .frame(minWidth: typeSize.isAccessibilitySize ? nil : 48, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.description).foregroundStyle(BaryaTokens.text).lineLimit(2)
                HStack(spacing: 4) {
                    Image(systemName: entry.kind.icon).accessibilityHidden(true)
                    Text([entry.kind.title, accountName].compactMap { $0 }.joined(separator: " · "))
                }
                .font(.caption).foregroundStyle(BaryaTokens.instrument)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Figure(sign == 0 ? cents : sign * cents, code: entry.currency.rawValue, scale: .body, signed: sign != 0,
                   tone: sign > 0 ? BaryaTokens.positive : BaryaTokens.text)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct EntryDetail: View {
    let entry: Entry
    let store: WalletStore
    @State private var confirmReversal = false

    private var reversalStatus: String? {
        if entry.kind == .reversal { return "This entry reverses a previous entry." }
        if store.wallet?.entries.contains(where: { $0.reversalOf == entry.id }) == true { return "This entry has been reversed." }
        if store.local.queue.contains(where: { $0.mutation.entryId == entry.id }) { return "Reversal pending." }
        return nil
    }

    var body: some View {
        Form {
            Section("Confirmed entry") {
                LabeledContent("Amount", value: Money.label(entry.amount, currency: entry.currency))
                LabeledContent("Type", value: entry.kind.title)
                LabeledContent("Date", value: entry.date)
                if let account = store.wallet?.accounts.first(where: { $0.id == entry.accountId }) {
                    LabeledContent(entry.kind == .transfer ? "From" : "Account", value: account.name)
                }
                if let other = store.wallet?.accounts.first(where: { $0.id == entry.counterpartyId }) {
                    LabeledContent("To", value: other.name)
                }
            }
            Section(footer: Text("Reversals add an offsetting entry to the ledger and preserve the original.")) {
                if let reversalStatus { Text(reversalStatus) } else {
                    Button("Reverse entry", role: .destructive) { confirmReversal = true }
                }
            }
        }
        .navigationTitle(entry.description)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Reverse this entry?", isPresented: $confirmReversal, titleVisibility: .visible) {
            Button("Queue reversal", role: .destructive) {
                let date = max(entry.date, ledgerDay(.now))
                if store.enqueue(Mutation(kind: .reverse, date: date, entryId: entry.id)) {
                    Task { await store.sync() }
                }
            }
        }
    }
}
