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
    @State private var openedAccount: UUID?
    @Namespace private var cards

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
        .navigationDestination(item: $openedAccount) { id in
            if let account = store.wallet?.accounts.first(where: { $0.id == id }) {
                ReconciliationView(account: account, store: store).zoomDestination(id, in: cards)
            }
        }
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
                    if !wallet.accounts.isEmpty {
                        AccountCarousel(accounts: wallet.accounts, namespace: cards) { openedAccount = $0.id }
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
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
        return VStack(alignment: .leading, spacing: 16) {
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
                VStack(alignment: .leading, spacing: 10) {
                    InstrumentLabel("Net · \(code.rawValue)")
                    Figure(cash + credit, code: code.rawValue, scale: .instrument)
                    header {
                        cell("Cash", cash, code)
                        cell("Cards", credit, code, tone: credit < 0 ? BaryaTokens.negative : BaryaTokens.text)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func cell(_ title: String, _ cents: Int64, _ code: Currency, tone: Color = BaryaTokens.text) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            InstrumentLabel(title)
            Text(FigureText.plain(cents, code: code.rawValue))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(tone)
                .accessibilityLabel(FigureText.spoken(cents, code: code.rawValue))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassSurface(cornerRadius: 16)
    }
}

/// Accounts as physical cards: a snapping carousel that turns each card slightly as it passes, with a tick of
/// haptic feedback per card, opening the statement comparison with a zoom from the card.
private struct AccountCarousel: View {
    let accounts: [Account]
    let namespace: Namespace.ID
    let open: (Account) -> Void
    @State private var focused: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let wide = typeSize.isAccessibilitySize
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                ForEach(accounts) { account in
                    Button { open(account) } label: { AccountCard(account: account) }
                        .buttonStyle(.plain)
                        .zoomSource(account.id, in: namespace)
                        .containerRelativeFrame(.horizontal, count: wide ? 1 : 6, span: wide ? 1 : 5, spacing: 14)
                        .scrollTransition(.interactive) { [reduceMotion] card, phase in
                            card.rotation3DEffect(.degrees(reduceMotion ? 0 : phase.value * -12), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
                                .scaleEffect(reduceMotion || phase.isIdentity ? 1 : 0.95)
                        }
                }
            }
            .scrollTargetLayout()
            .padding(.vertical, 14)
        }
        .accessibilityIdentifier("account-carousel")
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollPosition(id: $focused)
        .sensoryFeedback(.selection, trigger: focused)
    }
}

private struct AccountCard: View {
    let account: Account

    var body: some View {
        let cents = CostInTime.cents(account.balance) ?? 0
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: account.kind.icon).accessibilityHidden(true)
                Text("\(account.kind.title) · \(account.currency.rawValue)").font(.caption.monospaced())
                Spacer(minLength: 0)
            }
            .foregroundStyle(BaryaTokens.instrument)
            Spacer(minLength: 34)
            Text(account.name).font(.headline).lineLimit(2)
            Figure(cents, code: account.currency.rawValue, scale: .workspace, tone: cents < 0 ? BaryaTokens.negative : BaryaTokens.text)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 172, alignment: .leading)
        .foregroundStyle(BaryaTokens.text)
        .modifier(CardScheme(dark: account.kind == .credit))
        .background { face.clipShape(.rect(cornerRadius: 24)) }
        .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom)) }
        .shadow(color: .black.opacity(0.16), radius: 16, y: 10)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Compare with a statement")
    }

    @ViewBuilder private var face: some View {
        switch account.kind {
        case .credit:
            ZStack {
                LinearGradient(colors: [Color(red: 0.14, green: 0.15, blue: 0.17), Color(red: 0.05, green: 0.06, blue: 0.07)], startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Color(red: 0.75, green: 0.53, blue: 0.32).opacity(0.55), .clear], center: .topTrailing, startRadius: 0, endRadius: 220)
                LinearGradient(colors: [.white.opacity(0.07), .clear, .white.opacity(0.04), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        case .savings:
            ZStack {
                BaryaTokens.surface
                RadialGradient(colors: [Color(red: 0.88, green: 0.76, blue: 0.48).opacity(0.55), .clear], center: .topTrailing, startRadius: 0, endRadius: 240)
                RadialGradient(colors: [Color(red: 0.56, green: 0.72, blue: 1).opacity(0.16), .clear], center: .bottomLeading, startRadius: 0, endRadius: 200)
            }
        case .chequing, .cash:
            ZStack {
                BaryaTokens.surface
                RadialGradient(colors: [BaryaTokens.positive.opacity(0.42), .clear], center: .topTrailing, startRadius: 0, endRadius: 240)
                RadialGradient(colors: [BaryaTokens.citron.opacity(0.22), .clear], center: .bottomLeading, startRadius: 0, endRadius: 200)
            }
        }
    }
}

/// Credit cards are carbon in both appearances; other cards follow the system appearance.
private struct CardScheme: ViewModifier {
    let dark: Bool
    func body(content: Content) -> some View {
        if dark { content.environment(\.colorScheme, .dark) } else { content }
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
