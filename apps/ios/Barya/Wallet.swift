import Foundation

struct Wallet: Codable, Equatable {
    var version: Int
    var accounts: [Account]
    var entries: [Entry]
    var plans = Plans()

    func applying(_ page: WalletFeedPage) throws -> Wallet {
        guard page.fromVersion == version, page.version >= version,
              page.version <= 9_007_199_254_740_991, version >= 0,
              page.version - version <= 100 else { throw WalletSyncProblem.invalidPage }

        if page.version == version {
            guard !page.hasMore, page.accounts.isEmpty, page.entries.isEmpty, page.planChanges == 0, page.plans == nil else {
                throw WalletSyncProblem.invalidPage
            }
            return self
        }

        let accountIDs = Set(page.accounts.map(\.id))
        let entryIDs = Set(page.entries.map(\.id))
        let revisions = page.version - version
        guard page.planChanges >= 0, page.planChanges <= revisions, (page.planChanges > 0) == (page.plans != nil),
              accountIDs.count == page.accounts.count, entryIDs.count == page.entries.count,
              page.accounts.count <= revisions * 2, page.entries.count <= revisions,
              !entries.contains(where: { entryIDs.contains($0.id) }),
              zip(page.entries, page.entries.dropFirst()).allSatisfy({ pair in pair.0.date >= pair.1.date }) else {
            throw WalletSyncProblem.invalidPage
        }

        var touched = Dictionary(uniqueKeysWithValues: page.accounts.map { ($0.id, $0) })
        guard page.accounts.allSatisfy({ Money.decimal($0.balance) != nil }),
              page.entries.allSatisfy({ entry in
                  guard touched[entry.accountId]?.currency == entry.currency,
                        Money.decimal(entry.amount) != nil,
                        entry.date.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { return false }
                  if let counterparty = entry.counterpartyId { return touched[counterparty]?.currency == entry.currency }
                  return true
              }) else { throw WalletSyncProblem.invalidPage }

        let updated = accounts.map { account in touched.removeValue(forKey: account.id) ?? account }
        let created = page.accounts.filter { touched[$0.id] != nil }
        guard entryIDs.union(created.map(\.id)).count + page.planChanges == revisions else {
            throw WalletSyncProblem.invalidPage
        }

        // Newer commits go first on the same effective day.
        var merged: [Entry] = []
        merged.reserveCapacity(entries.count + page.entries.count)
        var existing = entries[...]
        for entry in page.entries {
            while let previous = existing.first, previous.date > entry.date {
                merged.append(previous)
                existing.removeFirst()
            }
            merged.append(entry)
        }
        merged.append(contentsOf: existing)
        return Wallet(version: page.version, accounts: updated + created, entries: merged, plans: page.plans ?? plans)
    }

    func cashHistory(in currency: Currency, days: Int, through end: Date = .now) -> [CashPoint] {
        let calendar = Calendar(identifier: .gregorian)
        let dates = (0..<days).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: end).map(ledgerDay)
        }
        guard let first = dates.first, let last = dates.last else { return [] }
        let cash = Set(accounts.filter { $0.currency == currency && $0.kind != .credit }.map(\.id))
        let originals = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var balance: Decimal = 0
        var deltas: [String: Decimal] = [:]
        for entry in entries where entry.currency == currency && entry.date <= last {
            let original = entry.reversalOf.flatMap { originals[$0] } ?? entry
            guard let amount = Money.decimal(original.amount) else { continue }
            let primary = cash.contains(original.accountId)
            let destination = original.counterpartyId.map(cash.contains) ?? false
            let effect: Decimal = switch original.kind {
            case .expense: primary ? -amount : 0
            case .income, .opening: primary ? amount : 0
            case .transfer: (primary ? -amount : 0) + (destination ? amount : 0)
            case .reversal: 0
            }
            let delta = entry.kind == .reversal ? -effect : effect
            if entry.date < first { balance += delta }
            else { deltas[entry.date, default: 0] += delta }
        }
        return dates.map { date in
            balance += deltas[date, default: 0]
            return CashPoint(date: date, balance: balance)
        }
    }

    func activity(in currency: Currency) -> [DailyActivity] {
        let originals = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var byDay: [String: DailyActivity] = [:]
        for entry in entries where entry.currency == currency {
            let original = entry.reversalOf.flatMap { originals[$0] } ?? entry
            guard let amount = Money.decimal(entry.amount) else { continue }
            let effect = entry.kind == .reversal ? -amount : amount
            var day = byDay[entry.date, default: DailyActivity(date: entry.date)]
            switch original.kind {
            case .expense: day.spending += effect
            case .income: day.income += effect
            default: continue
            }
            byDay[entry.date] = day
        }
        return Array(byDay.values.sorted { $0.date < $1.date }.suffix(14))
    }
}

extension Wallet {
    // Encrypted caches written before plans existed lack the key.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        accounts = try container.decode([Account].self, forKey: .accounts)
        entries = try container.decode([Entry].self, forKey: .entries)
        plans = try container.decodeIfPresent(Plans.self, forKey: .plans) ?? Plans()
    }
}

struct WalletFeedPage: Decodable {
    let fromVersion: Int
    let version: Int
    let hasMore: Bool
    let accounts: [Account]
    let entries: [Entry]
    var planChanges = 0
    var plans: Plans?
}

struct Plans: Codable, Equatable {
    var employments: [Employment] = []
    var shifts: [Shift] = []
    var obligations: [Obligation] = []
}

struct Employment: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var accountId: UUID
    var hourlyRate: String
    var frequency: Frequency
    var periodEnd: String
    var payDelayDays: Int
    var vacationPayPercent = "0"
    var province = "AB"
    var timezone = "America/Edmonton"

    enum Frequency: String, Codable, CaseIterable, Identifiable {
        case weekly, biweekly, semimonthly, monthly
        var id: Self { self }
        var title: String { self == .semimonthly ? "Twice a month" : rawValue.capitalized }
    }
}

struct Shift: Codable, Equatable, Identifiable {
    var id = UUID()
    var employmentId: UUID
    var date: String
    var start: String
    var end: String
    var breakMinutes: Int
    var source = "manual"
    var sourceUid: String?
}

struct Obligation: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var accountId: UUID
    var amount: String
    var cadence: Cadence
    var firstDue: String
    var endsOn: String?

    enum Cadence: String, Codable, CaseIterable, Identifiable {
        case weekly, biweekly, monthly
        var id: Self { self }
        var title: String { rawValue.capitalized }
    }
}

enum WalletSyncProblem: LocalizedError, Equatable {
    case olderServer, invalidPage

    var errorDescription: String? {
        switch self {
        case .olderServer: "The server is behind this device. Saved records and drafts stay here. Check again after the server is restored."
        case .invalidPage: "Barya received inconsistent wallet changes. Saved records and drafts stay here. Check again before syncing."
        }
    }
}

struct CashPoint: Identifiable {
    var id: String { date }
    let date: String
    let balance: Decimal
}

struct DailyActivity: Identifiable {
    var id: String { date }
    let date: String
    var income: Decimal = 0
    var spending: Decimal = 0
}

struct Account: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let kind: Kind
    let currency: Currency
    let balance: String

    enum Kind: String, Codable, CaseIterable, Identifiable {
        case chequing, savings, cash, credit
        var id: Self { self }
        var title: String {
            switch self {
            case .chequing: "Chequing"
            case .savings: "Savings"
            case .cash: "Cash"
            case .credit: "Credit card"
            }
        }
        var icon: String {
            switch self {
            case .chequing: "building.columns"
            case .savings: "tray"
            case .cash: "banknote"
            case .credit: "creditcard"
            }
        }
    }
}

struct Entry: Codable, Equatable, Identifiable {
    let id: UUID
    let kind: Kind
    let description: String
    let date: String
    let currency: Currency
    let amount: String
    let accountId: UUID
    let counterpartyId: UUID?
    let reversalOf: UUID?

    enum Kind: String, Codable {
        case expense, income, transfer, opening, reversal
        var title: String { self == .opening ? "Opening balance" : rawValue.capitalized }
        var icon: String {
            switch self {
            case .expense: "arrow.up.right"
            case .income: "arrow.down.left"
            case .transfer: "arrow.left.arrow.right"
            case .opening: "sparkle"
            case .reversal: "arrow.uturn.backward"
            }
        }
    }
}

enum Currency: String, Codable, CaseIterable, Identifiable {
    case CAD, USD, EUR, GBP, PHP
    var id: Self { self }
}

enum Money {
    static let wireLocale = Locale(identifier: "en_US_POSIX")

    static func decimal(_ value: String) -> Decimal? {
        guard value.wholeMatch(of: /-?[0-9]{1,32}(?:\.[0-9]{1,2})?/) != nil else { return nil }
        return Decimal(string: value, locale: wireLocale)
    }

    static func wire(_ value: String, locale: Locale = .current, allowNegative: Bool) -> String? {
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let separated = cleaned.replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
        guard separated.wholeMatch(of: /-?[0-9]{1,12}(?:\.[0-9]{1,2})?/) != nil,
              let parsed = decimal(separated), allowNegative || parsed > 0 else { return nil }
        return NSDecimalNumber(decimal: parsed).stringValue
    }

    static func label(_ value: Decimal, currency: Currency) -> String {
        value.formatted(.currency(code: currency.rawValue))
    }

    static func label(_ value: String, currency: Currency) -> String {
        guard let exact = decimal(value) else { return value + " " + currency.rawValue }
        return label(exact, currency: currency)
    }

    /// A signed difference, such as +$12.00 or -$3.50.
    static func change(_ value: String, currency: Currency) -> String {
        guard let exact = decimal(value) else { return value + " " + currency.rawValue }
        return exact.formatted(.currency(code: currency.rawValue).sign(strategy: .always(showZero: false)))
    }
}

struct Mutation: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case account, expense, income, transfer, reverse, employment, shift, obligation, retire
        var id: Self { self }
        var title: String {
            switch self {
            case .account: "New account"
            case .expense: "Log expense"
            case .income: "Log income"
            case .transfer: "Transfer funds"
            case .reverse: "Reverse entry"
            case .employment: "Set up employment"
            case .shift: "Add shifts"
            case .obligation: "Add bill"
            case .retire: "Remove plan"
            }
        }
        var icon: String {
            switch self {
            case .account: "plus.rectangle"
            case .expense: Entry.Kind.expense.icon
            case .income: Entry.Kind.income.icon
            case .transfer: Entry.Kind.transfer.icon
            case .reverse: Entry.Kind.reversal.icon
            case .employment: "briefcase"
            case .shift: "clock"
            case .obligation: "calendar.badge.clock"
            case .retire: "trash"
            }
        }
    }

    var id = UUID()
    var expectedVersion = 0
    let kind: Kind
    var name: String?
    var accountKind: Account.Kind?
    var currency: Currency?
    var amount: String?
    var description: String?
    var date: String?
    var accountId: UUID?
    var counterpartyId: UUID?
    var entryId: UUID?
    var employment: Employment?
    var shifts: [Shift]?
    var obligation: Obligation?
    var retire: Retirement?

    var title: String { name ?? description ?? employment?.name ?? obligation?.name ?? kind.title }

    struct Retirement: Codable, Equatable {
        enum Kind: String, Codable { case employment, shift, obligation }
        let kind: Kind
        let id: UUID
    }
}

struct QueueItem: Codable, Equatable, Identifiable {
    var id: UUID { mutation.id }
    var mutation: Mutation
    var problem: Problem?

    struct Problem: Codable, Equatable {
        let message: String
        let canReview: Bool
        var requiresFreshVersion = false
    }
}

struct LocalWallet: Codable, Equatable {
    var wallet: Wallet?
    var queue: [QueueItem] = []

    mutating func enqueue(_ mutation: Mutation) -> Bool {
        guard let wallet else { return false }
        var draft = mutation
        draft.expectedVersion = queue.last.map { $0.mutation.expectedVersion + 1 } ?? wallet.version
        queue.append(QueueItem(mutation: draft))
        return true
    }

    mutating func discardRejected() {
        guard queue.first?.problem != nil else { return }
        queue.removeFirst()
        for index in queue.indices {
            queue[index].problem = QueueItem.Problem(
                message: "An earlier draft was discarded. Review this entry before syncing.", canReview: true
            )
        }
    }

    mutating func reviewFirst(using version: Int) {
        guard let first = queue.first, first.problem?.canReview == true else { return }
        queue[0].mutation.id = UUID()
        queue[0].mutation.expectedVersion = version
        queue[0].problem = nil
    }
}

func ledgerDay(_ date: Date) -> String {
    date.formatted(Date.VerbatimFormatStyle(
        format: "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits)",
        locale: Money.wireLocale, timeZone: .current, calendar: Calendar(identifier: .gregorian)
    ))
}

func clockTime(_ date: Date) -> String {
    date.formatted(Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        locale: Money.wireLocale, timeZone: .current, calendar: Calendar(identifier: .gregorian)
    ))
}

func isSafeLabel(_ value: String, limit: Int) -> Bool {
    !value.isEmpty && value.unicodeScalars.count <= limit &&
        !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
}

/// Wire form of a vacation pay percentage from 0 to 20 with up to two decimal places.
func vacationPercent(_ value: String, locale: Locale = .current) -> String? {
    let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
    guard cleaned.wholeMatch(of: /[0-9]{1,2}(?:\.[0-9]{1,2})?/) != nil,
          let parsed = Decimal(string: cleaned, locale: Money.wireLocale), parsed <= 20 else { return nil }
    return cleaned
}

/// Presents a civil `YYYY-MM-DD` date from the API in the reader's locale, without shifting its day.
func displayDay(_ civil: String) -> String {
    let parts = civil.split(separator: "-").compactMap { Int($0) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
        return civil
    }
    var style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
    style.timeZone = calendar.timeZone
    return date.formatted(style)
}
