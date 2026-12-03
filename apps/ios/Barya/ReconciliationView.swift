import SwiftUI

struct ReconciliationRequest: Encodable {
    let accountId: UUID
    let date: String
    let statementBalance: String
}

struct ReconciliationPreview: Decodable {
    let accountId: UUID
    let date: String
    let currency: Currency
    let statementBalance: String
    let ledgerBalance: String
    let difference: String
    let walletVersion: Int
    let calculationVersion: String
}

struct ReconciliationView: View {
    let account: Account
    let store: WalletStore
    @State private var date = Date.now
    @State private var amount = ""
    @State private var result: ReconciliationPreview?
    @State private var problem: String?
    @State private var busy = false
    @FocusState private var editing: Bool

    var body: some View {
        Form {
            Section {
                DatePicker("Statement date", selection: $date, in: ...Date.now, displayedComponents: .date)
                TextField("Statement balance (\(account.currency.rawValue))", text: $amount)
                    .keyboardType(.numbersAndPunctuation)
                    .monospacedDigit()
                    .focused($editing)
                    .accessibilityIdentifier("statement-amount")
                Button(busy ? "Comparing" : "Compare statement") {
                    editing = false
                    Task { await compare() }
                }
                    .disabled(busy || Money.wire(amount, allowNegative: true) == nil || store.connection == .expired)
            } header: {
                Text("Compare statement")
            } footer: {
                Text("Enter the closing balance on your statement. Use a negative amount for debt.")
            }
            if let problem { Text(problem).foregroundStyle(BaryaTokens.negative) }
            if let result {
                Section {
                    LabeledContent("Statement", value: Money.label(result.statementBalance, currency: result.currency))
                    LabeledContent("Ledger", value: Money.label(result.ledgerBalance, currency: result.currency))
                    LabeledContent("Difference", value: Money.label(result.difference, currency: result.currency))
                    if let wallet = store.wallet, wallet.version > result.walletVersion {
                        Text("The ledger has changed. Compare again for an updated balance.").foregroundStyle(BaryaTokens.pending)
                    }
                } header: {
                    Text(Money.decimal(result.difference) == 0 ? "Balances match" : "Balances differ")
                } footer: {
                    Text("\(result.date) · Wallet revision \(result.walletVersion). The comparison leaves the ledger unchanged.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(BaryaTokens.canvas)
        .navigationTitle(account.name)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: amount) { _, _ in clear() }
        .onChange(of: date) { _, _ in clear() }
    }

    private func clear() {
        result = nil
        problem = nil
    }

    private func compare() async {
        guard let balance = Money.wire(amount, allowNegative: true) else { return }
        let selected = ledgerDay(date)
        let entered = amount
        clear()
        busy = true
        defer { busy = false }
        do {
            let preview = try await store.reconcile(.init(accountId: account.id, date: selected, statementBalance: balance))
            if entered == amount && selected == ledgerDay(date) { result = preview }
        } catch {
            if entered == amount && selected == ledgerDay(date) && !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}
