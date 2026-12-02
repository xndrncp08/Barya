import SwiftUI

struct LedgerView: View {
    let store: WalletStore
    let showQueue: () -> Void
    let edit: (Mutation.Kind) -> Void
    @State private var search = ""

    var body: some View {
        Group {
            if let wallet = store.wallet {
                ledger(wallet)
                    .searchable(text: $search, prompt: "Search ledger")
            } else {
                WalletUnavailable(store: store)
            }
        }
        .navigationTitle("Wallet")
        .toolbar {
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
    }

    private func ledger(_ wallet: Wallet) -> some View {
        let accounts = Dictionary(wallet.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let visible = search.isEmpty ? wallet.entries : wallet.entries.filter { entry in
            [entry.description, entry.kind.title, accounts[entry.accountId] ?? "", entry.date]
                .contains { $0.localizedStandardContains(search) }
        }
        return List {
            Section { SyncStatus(store: store, action: showQueue) }
            if search.isEmpty {
                Section("Accounts") {
                    if wallet.accounts.isEmpty {
                        Button("Add an account", systemImage: "plus.circle") { edit(.account) }
                    }
                    ForEach(wallet.accounts) { account in
                        NavigationLink {
                            ReconciliationView(account: account, store: store)
                        } label: {
                            LabeledContent {
                                Text(Money.label(account.balance, currency: account.currency))
                                    .foregroundStyle(BaryaTokens.text).monospacedDigit()
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(account.name)
                                        Text("\(account.kind.title) · \(account.currency.rawValue)")
                                            .font(.caption).foregroundStyle(BaryaTokens.muted)
                                    }
                                } icon: { Image(systemName: account.kind.icon) }
                            }
                        }
                    }
                }
            }
            Section("Confirmed ledger") {
                if visible.isEmpty {
                    Text(search.isEmpty ? "No confirmed entries" : "No entries match your search")
                        .foregroundStyle(BaryaTokens.muted)
                }
                ForEach(visible) { entry in
                    NavigationLink {
                        EntryDetail(entry: entry, store: store)
                    } label: { EntryRow(entry: entry) }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(BaryaTokens.canvas)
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

struct EntryRow: View {
    let entry: Entry
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.description).foregroundStyle(BaryaTokens.text)
                    Text("\(entry.kind.title) · \(entry.date)").foregroundStyle(BaryaTokens.muted).font(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } icon: {
                Image(systemName: entry.kind.icon)
                    .frame(width: 32, height: 32)
                    .foregroundStyle(entry.kind == .income ? BaryaTokens.positive : BaryaTokens.primary)
                    .background(BaryaTokens.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
            }
            Text(Money.label(entry.amount, currency: entry.currency))
                .font(.subheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(BaryaTokens.text)
        }
        .padding(.vertical, 3)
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
