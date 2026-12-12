import SwiftUI

struct MutationForm: View {
    let kind: Mutation.Kind
    let wallet: Wallet?
    let currency: Currency
    let save: (Mutation) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var amount = ""
    @State private var accountKind = Account.Kind.chequing
    @State private var accountCurrency = Currency.CAD
    @State private var source: UUID?
    @State private var destination: UUID?
    @State private var date = Date.now

    private var accounts: [Account] { wallet?.accounts ?? [] }
    private var selectedAccount: Account? { accounts.first { $0.id == source } }
    private var destinations: [Account] {
        accounts.filter { $0.id != source && $0.currency == selectedAccount?.currency }
    }
    private var trimmedLabel: String { label.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedAmount: String { amount.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validLabel: Bool {
        let limit = kind == .account ? 80 : 160
        return !trimmedLabel.isEmpty && trimmedLabel.unicodeScalars.count <= limit &&
            !trimmedLabel.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
    private var wireAmount: String? { Money.wire(amount, allowNegative: kind == .account) }

    private var mutation: Mutation? {
        if kind == .account {
            guard validLabel, trimmedAmount.isEmpty || wireAmount != nil else { return nil }
            return Mutation(kind: .account, name: trimmedLabel, accountKind: accountKind, currency: accountCurrency,
                            amount: wireAmount, date: ledgerDay(date))
        }
        guard kind != .reverse, validLabel, let wireAmount, let selectedAccount else { return nil }
        if kind == .transfer && !destinations.contains(where: { $0.id == destination }) { return nil }
        return Mutation(kind: kind, currency: selectedAccount.currency, amount: wireAmount, description: trimmedLabel,
                        date: ledgerDay(date), accountId: selectedAccount.id, counterpartyId: kind == .transfer ? destination : nil)
    }

    @FocusState private var amountFocused: Bool
    private var invalidAmount: Bool { !trimmedAmount.isEmpty && wireAmount == nil }

    var body: some View {
        NavigationStack {
            Form {
                if kind == .account { accountFields } else { entryFields }
                Section {
                    DatePicker(kind == .account ? "Opening date" : "Date", selection: $date, displayedComponents: .date)
                } footer: {
                    Text("Entries are confirmed once Barya synchronizes with the server.")
                }
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .background(OrbitalCanvas())
            // The decimal pad has no return key, so the keyboard carries its own Done.
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { amountFocused = false }.fontWeight(.semibold)
                }
            }
            .sensoryFeedback(.warning, trigger: invalidAmount) { old, new in new && !old }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let mutation, save(mutation) { dismiss() }
                    }
                    .disabled(mutation == nil)
                    .accessibilityIdentifier("save-mutation")
                }
            }
            .onAppear {
                accountCurrency = currency
                if kind == .transfer {
                    source = accounts.first { origin in
                        accounts.contains { $0.id != origin.id && $0.currency == origin.currency }
                    }?.id
                } else { source = accounts.first?.id }
                destination = destinations.first?.id
            }
            .onChange(of: source) { _, _ in
                if !destinations.contains(where: { $0.id == destination }) { destination = destinations.first?.id }
            }
        }
    }

    private var accountFields: some View {
        Group {
            Section("Account") {
                TextField("Account name", text: $label).accessibilityIdentifier("account-name")
                if !trimmedLabel.isEmpty && !validLabel {
                    Text("Use up to 80 characters with no control characters.").font(.caption).foregroundStyle(BaryaTokens.negative)
                }
                Picker("Account type", selection: $accountKind) {
                    ForEach(Account.Kind.allCases) { kind in Text(kind.title).tag(kind) }
                }
                Picker("Currency", selection: $accountCurrency) {
                    ForEach(Currency.allCases) { currency in Text(currency.rawValue).tag(currency) }
                }
            }
            Section {
                amountField("Opening balance (optional)", currency: accountCurrency)
            } footer: {
                if accountKind == .credit {
                    Text("Enter money you already owe as a negative balance.")
                }
            }
        }
    }

    private var entryFields: some View {
        Group {
            Section("Entry") {
                TextField("Description", text: $label).accessibilityIdentifier("entry-description")
                if !trimmedLabel.isEmpty && !validLabel {
                    Text("Use up to 160 characters with no control characters.").font(.caption).foregroundStyle(BaryaTokens.negative)
                }
                amountField("Amount", currency: selectedAccount?.currency ?? currency)
            }
            Section(kind == .transfer ? "Transfer accounts" : "Account") {
                Picker(kind == .transfer ? "From" : "Account", selection: $source) {
                    Text("Select account").tag(UUID?.none)
                    ForEach(accounts) { account in
                        Text("\(account.name) · \(account.currency.rawValue)").tag(Optional(account.id))
                    }
                }
                if kind == .transfer {
                    Picker("To", selection: $destination) {
                        Text("Select account").tag(UUID?.none)
                        ForEach(destinations) { account in Text(account.name).tag(Optional(account.id)) }
                    }
                }
            }
        }
    }

    private func amountField(_ title: String, currency: Currency) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                TextField(title, text: $amount)
                    .keyboardType(kind == .account ? .numbersAndPunctuation : .decimalPad)
                    .focused($amountFocused)
                    .monospacedDigit().accessibilityLabel(title).accessibilityIdentifier("entry-amount")
                Text(currency.rawValue).font(.caption.monospaced()).foregroundStyle(BaryaTokens.muted)
            }
            if invalidAmount {
                Text(kind == .account ? "Use up to 12 whole digits and two decimal places." : "Enter a positive amount with up to 12 whole digits and two decimal places.")
                    .font(.caption).foregroundStyle(BaryaTokens.negative)
            }
        }
    }
}
