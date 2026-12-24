import Foundation
import Testing
@testable import Barya

struct WalletTests {
    @Test func gravityTracesOnlyDirectedPathsAndExactChanges() {
        let nodes = [
            GravityNode(id: "Income", value: "10.10", detail: "", inputs: ["Shifts"]),
            GravityNode(id: "Shifts", value: "1", detail: "", inputs: []),
            GravityNode(id: "Forecast", value: "10.10", detail: "", inputs: ["Income", "Accounts"]),
            GravityNode(id: "Accounts", value: "0.00", detail: "", inputs: []),
            GravityNode(id: "Goals", value: "0.00", detail: "", inputs: ["Forecast", "Autopilot"]),
            GravityNode(id: "Autopilot", value: "0.00", detail: "", inputs: [])
        ]
        #expect(GravityNode.path("Income", nodes: nodes) == ["Shifts", "Income", "Forecast", "Goals"])
        #expect(GravityNode.path("Autopilot", nodes: nodes) == ["Autopilot", "Goals"])
        let after = GravityNode(id: "Forecast", value: "10.11", detail: "", inputs: [])
        #expect(after.change(from: nodes, currency: .CAD) == "+" + Money.label("0.01", currency: .CAD))
    }

    @Test func scenarioFeedAndOfflineDraftsPreservePinnedAssumptions() throws {
        let legacy = try JSONDecoder().decode(Plans.self, from: Data("{}".utf8))
        #expect(legacy.scenarios == nil)
        let terms = Employment(name: "Offer", accountId: UUID(), rates: [.init(from: "2026-12-08", amount: "24.19")],
                               frequency: .weekly, periodEnd: "2026-12-13", payDelayDays: 3,
                               startDate: "2026-12-08", endDate: "2027-01-31")
        let branch = SavedScenario(name: "Short contract", baseVersion: 5, refresh: "pinned", changes: [
            .init(kind: .job, date: terms.startDate, employment: terms),
            .init(kind: .loan, date: "2026-12-10", amount: "1280.15", downPayment: "100.01", annualRate: "5.99", termMonths: 24)
        ])
        var plans = Plans()
        plans.scenarios = [branch]
        let wallet = Wallet(version: 5, accounts: [], entries: [])
        let feed = WalletFeedPage(fromVersion: 5, version: 6, hasMore: false, accounts: [], entries: [], planChanges: 1, plans: plans)
        var local = LocalWallet(wallet: try wallet.applying(feed))
        var copy = branch.duplicate()
        #expect(copy.id != branch.id && copy.changes == branch.changes)
        let queuedCopy = local.enqueue(.init(kind: .scenario, scenario: copy))
        #expect(queuedCopy)
        copy.archived = true
        let queuedArchive = local.enqueue(.init(kind: .scenario, scenario: copy))
        #expect(queuedArchive)
        local = try JSONDecoder().decode(LocalWallet.self, from: JSONEncoder().encode(local))
        #expect(local.effectiveScenarios == [branch, copy])
        #expect(local.wallet?.plans.scenarios == [branch])
        #expect(local.wallet?.accounts == wallet.accounts && local.wallet?.entries == wallet.entries)
        #expect(local.queue.map(\.mutation.expectedVersion) == [6, 7])
        local.queue[0].problem = .init(message: "Version changed", canReview: true)
        local.reviewFirst(using: 8)
        #expect(local.queue[0].mutation.expectedVersion == 8)
        #expect(local.queue[0].mutation.scenario?.baseVersion == 5)
        #expect(local.queue[0].mutation.scenario?.changes == branch.changes)
    }

    @Test func offlineForkKeepsItsImmediateParentAndPinnedRevision() throws {
        let root = SavedScenario(name: "Root", baseVersion: 4, refresh: "pinned", changes: [
            .init(kind: .purchase, date: "2026-12-08", amount: "25.01")
        ])
        var parent = root.fork(named: "First branch")
        parent.archived = true
        var child = parent.fork(named: "Second branch")
        #expect(!child.archived && child.id != parent.id && child.parentId == parent.id)
        #expect(child.refresh == parent.refresh && child.baseVersion == 4 && child.changes == parent.changes)
        child.changes[0].amount = "13.42"
        var wallet = Wallet(version: 10, accounts: [], entries: [])
        wallet.plans.scenarios = [root, parent]
        var local = LocalWallet(wallet: wallet)
        let queued = local.enqueue(.init(kind: .scenario, scenario: child))
        #expect(queued)
        let restored = try JSONDecoder().decode(LocalWallet.self, from: JSONEncoder().encode(local))
        #expect(restored.effectiveScenarios == [root, parent, child])
        #expect(restored.queue.first?.mutation.expectedVersion == 10)
        #expect(parent.changes[0].amount == "25.01")
    }

    @Test func moneyKeepsExactCentsAndRejectsAmbiguousInput() {
        #expect(Money.decimal("0.10").map { $0 + 0.20 } == 0.30)
        #expect(Money.decimal("1.001") == nil)
        #expect(Money.decimal("1e2") == nil)
        #expect(Money.wire("1,23", locale: Locale(identifier: "fr_CA"), allowNegative: false) == "1.23")
        #expect(Money.wire("-3.45", locale: Locale(identifier: "en_CA"), allowNegative: false) == nil)
        #expect(Money.wire("-3.45", locale: Locale(identifier: "en_CA"), allowNegative: true) == "-3.45")
    }

    @Test func reapplyingRejectedDraftRotatesOnlyItsIdentifierAndRevision() throws {
        var local = LocalWallet(wallet: Wallet(version: 4, accounts: [], entries: []))
        let first = Mutation(kind: .expense, amount: "10.25", date: "2026-11-01")
        let second = Mutation(kind: .income, amount: "11.70", date: "2026-11-01")
        let enqueuedFirst = local.enqueue(first)
        let enqueuedSecond = local.enqueue(second)
        #expect(enqueuedFirst && enqueuedSecond)
        #expect(local.queue.map(\.mutation.expectedVersion) == [4, 5])
        local.queue[0].problem = .init(message: "Version changed", canReview: true)
        local.reviewFirst(using: 7)
        #expect(local.queue[0].id != first.id)
        #expect(local.queue[0].problem == nil)
        #expect(local.queue[1].id == second.id)
        #expect(local.queue.map(\.mutation.expectedVersion) == [7, 5])
        #expect(local.queue.map(\.mutation.amount) == ["10.25", "11.70"])
    }

    @Test func discardingRejectedDraftPausesDependentDrafts() {
        var local = LocalWallet(wallet: Wallet(version: 4, accounts: [], entries: []))
        for kind in [Mutation.Kind.expense, .transfer, .income] {
            let enqueued = local.enqueue(Mutation(kind: kind))
            #expect(enqueued)
        }
        local.queue[0].problem = .init(message: "Version changed", canReview: true)
        local.discardRejected()
        #expect(local.queue.map(\.mutation.expectedVersion) == [5, 6])
        #expect(local.queue.allSatisfy { $0.problem?.canReview == true })
        local.reviewFirst(using: 5)
        #expect(local.queue[0].problem == nil)
        #expect(local.queue[1].problem?.canReview == true)
    }

    @Test func persistenceIsEncryptedAndIsolatedByUserAndServer() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let keychain = DeviceKeychain(service: "com.barya.ios.test.\(UUID())")
        let scopes = ["https://api.barya.test|first", "https://api.barya.test|second", "https://other.barya.test|first"]
        defer {
            try? FileManager.default.removeItem(at: directory)
            for scope in scopes { try? keychain.remove("wallet-" + SecureWallet.digest(scope)) }
        }
        let disk = try SecureWallet(directory: directory, scope: scopes[0], keychain: keychain)
        let marker = "synthetic-merchant-offline"
        var local = LocalWallet(wallet: Wallet(version: 2, accounts: [], entries: []))
        let points = [
            PulseReport.Reading(version: 0, value: nil, state: "insufficient", note: "No account"),
            PulseReport.Reading(version: 1, value: "0.01", state: "healthy", note: ""),
            PulseReport.Reading(version: 2, value: "-0.01", state: "critical", note: "synthetic-cash-offline")
        ]
        let metric = PulseReport.Indicator(id: "liquidity", name: "Liquidity", unit: "CAD", basis: "confirmed",
            formula: "", threshold: "", gravityNode: "Accounts", alert: nil, milestoneId: nil, recommendation: nil, points: points)
        local.pulse = PulseReport(walletVersion: 2, anchorDate: "2026-12-04", generatedAt: "2026-12-04T10:00:00Z",
                                 calculationVersion: "pulse-v1", sources: [], indicators: [metric])
        #expect(metric.change(points[1]) == nil)
        #expect(metric.lastChange == points[2])
        #expect(metric.change(points[2]) == Money.label("-0.02", currency: .CAD) + " vs v1")
        let impact = WalletRecording.Impact(label: "Cash", basis: "estimated", before: "0.01", after: "-0.01",
            change: "-0.02", detail: "", currency: .CAD, sourceId: nil)
        let event = WalletRecording.Event(id: UUID(), version: 2, submittedAt: "2026-12-04T10:00:00Z", kind: "expense",
            title: "synthetic-replay", basis: "confirmed", explanation: "", forecast: impact, impacts: [], records: [], path: [])
        let frame = ReplayPage.Frame(date: "2026-12-04", event: event, values: ["cash": "-0.01"], indicators: [metric],
            nodes: [], milestones: [], sources: [], targetDate: "2027-01-03", expected: "1234.56", actual: "1225.55")
        #expect(frame.difference == Money.label("-9.01", currency: .CAD))
        local.playback = ReplayPage(walletVersion: 2, generatedAt: "2027-01-04T10:00:00Z", frames: [frame])
        let enqueued = local.enqueue(Mutation(kind: .expense, description: marker))
        #expect(enqueued)
        try disk.save(local)
        #expect(try SecureWallet(directory: directory, scope: scopes[0], keychain: keychain).load() == local)
        for scope in scopes.dropFirst() {
            #expect(try SecureWallet(directory: directory, scope: scope, keychain: keychain).load() == LocalWallet())
        }
        let file = directory.appending(path: SecureWallet.digest(scopes[0]) + ".sqlite3")
        let bytes = try Data(contentsOf: file)
        #expect(bytes.range(of: Data(marker.utf8)) == nil)
        #expect(bytes.range(of: Data(event.title.utf8)) == nil)
        #expect(bytes.range(of: Data(points[2].note.utf8)) == nil)
    }

    @Test func erasingAWalletRemovesOnlyItsFileAndKey() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let keychain = DeviceKeychain(service: "com.barya.ios.test.\(UUID())")
        let scopes = ["https://api.barya.test|leaving", "https://api.barya.test|staying"]
        defer {
            try? FileManager.default.removeItem(at: directory)
            for scope in scopes { try? keychain.remove("wallet-" + SecureWallet.digest(scope)) }
        }
        var local = LocalWallet(wallet: Wallet(version: 1, accounts: [], entries: []))
        let enqueued = local.enqueue(Mutation(kind: .expense, description: "synthetic-erase"))
        #expect(enqueued)
        for scope in scopes { try SecureWallet(directory: directory, scope: scope, keychain: keychain).save(local) }
        try SecureWallet.erase(directory: directory, scope: scopes[0], keychain: keychain)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: SecureWallet.digest(scopes[0]) + ".sqlite3").path))
        #expect(try keychain.read("wallet-" + SecureWallet.digest(scopes[0])) == nil)
        #expect(try SecureWallet(directory: directory, scope: scopes[0], keychain: keychain).load() == LocalWallet())
        #expect(try SecureWallet(directory: directory, scope: scopes[1], keychain: keychain).load() == local)
        // Erasing again, with nothing left of the first scope's wallet, still succeeds.
        try SecureWallet.erase(directory: directory, scope: scopes[0], keychain: keychain)
        try SecureWallet.erase(directory: directory, scope: scopes[0], keychain: keychain)
    }

    @Test func walletFeedMergesBalancesAndLateEntriesAcrossPages() throws {
        let chequing = UUID()
        let credit = UUID()
        let savings = UUID()
        let original = Entry(id: UUID(), kind: .expense, description: "Coffee", date: "2026-12-02",
                             currency: .CAD, amount: "5.00", accountId: chequing, counterpartyId: nil, reversalOf: nil)
        let reversal = Entry(id: UUID(), kind: .reversal, description: "Correction", date: original.date,
                             currency: .CAD, amount: "5.00", accountId: chequing, counterpartyId: nil, reversalOf: original.id)
        let transfer = Entry(id: UUID(), kind: .transfer, description: "Card payment", date: "2026-12-01",
                             currency: .CAD, amount: "10.00", accountId: chequing, counterpartyId: credit, reversalOf: nil)
        let wallet = Wallet(version: 4, accounts: [
            Account(id: chequing, name: "Chequing", kind: .chequing, currency: .CAD, balance: "95.00"),
            Account(id: credit, name: "Card", kind: .credit, currency: .CAD, balance: "-20.00")
        ], entries: [original])
        var local = LocalWallet(wallet: wallet)
        let enqueued = local.enqueue(Mutation(kind: .expense, amount: "3.15"))
        #expect(enqueued)
        let originalQueue = local.queue
        let first = WalletFeedPage(fromVersion: 4, version: 6, hasMore: true, accounts: [
            Account(id: chequing, name: "Chequing", kind: .chequing, currency: .CAD, balance: "100.00"),
            Account(id: savings, name: "Savings", kind: .savings, currency: .CAD, balance: "0.00")
        ], entries: [reversal])
        let second = WalletFeedPage(fromVersion: 6, version: 7, hasMore: false, accounts: [
            Account(id: chequing, name: "Chequing", kind: .chequing, currency: .CAD, balance: "90.00"),
            Account(id: credit, name: "Card", kind: .credit, currency: .CAD, balance: "-10.00")
        ], entries: [transfer])

        let firstWallet = try wallet.applying(first)
        local.wallet = firstWallet
        #expect(firstWallet.entries == [reversal, original])
        local.wallet = try firstWallet.applying(second)
        let result = try #require(local.wallet)
        #expect(result.version == 7)
        #expect(result.accounts.map(\.id) == [chequing, credit, savings])
        #expect(result.accounts.map(\.balance) == ["90.00", "-10.00", "0.00"])
        #expect(result.entries == [reversal, original, transfer])
        #expect(local.queue == originalQueue)

        let empty = WalletFeedPage(fromVersion: 7, version: 7, hasMore: false, accounts: [], entries: [])
        #expect(try result.applying(empty) == result)
    }

    @Test func walletFeedRejectsMismatchedCursorsAndDuplicateRows() throws {
        let account = Account(id: UUID(), name: "Chequing", kind: .chequing, currency: .CAD, balance: "5.00")
        let entry = Entry(id: UUID(), kind: .expense, description: "Coffee", date: "2026-12-02",
                          currency: .CAD, amount: "5.00", accountId: account.id, counterpartyId: nil, reversalOf: nil)
        let wallet = Wallet(version: 5, accounts: [account], entries: [entry])
        let missingAccount = Entry(id: UUID(), kind: .expense, description: "Lunch", date: "2026-12-02",
                                   currency: .CAD, amount: "7.00", accountId: account.id, counterpartyId: nil, reversalOf: nil)
        let rejected = [
            WalletFeedPage(fromVersion: 4, version: 5, hasMore: false, accounts: [account], entries: []),
            WalletFeedPage(fromVersion: 5, version: 4, hasMore: false, accounts: [], entries: []),
            WalletFeedPage(fromVersion: 5, version: 5, hasMore: true, accounts: [], entries: []),
            WalletFeedPage(fromVersion: 5, version: 6, hasMore: false, accounts: [account, account], entries: []),
            WalletFeedPage(fromVersion: 5, version: 6, hasMore: false, accounts: [account], entries: [entry]),
            WalletFeedPage(fromVersion: 5, version: 6, hasMore: false, accounts: [], entries: [missingAccount]),
            WalletFeedPage(fromVersion: 5, version: 6, hasMore: false, accounts: [], entries: [])
        ]
        for page in rejected {
            #expect(throws: WalletSyncProblem.invalidPage) { try wallet.applying(page) }
        }
    }

    private static let account = UUID(uuidString: "6F1C8F7A-3B7E-4F4B-9D0A-2D7C5E4B9A10")!
    private static let planJSON = """
        {"employments":[{"id":"0B9A2C4D-1E3F-4A5B-8C7D-6E5F4A3B2C1D","name":"Synthetic Grocer",
        "accountId":"6F1C8F7A-3B7E-4F4B-9D0A-2D7C5E4B9A10","hourlyRate":"18.50","frequency":"biweekly",
        "periodEnd":"2026-11-28","payDelayDays":6,"vacationPayPercent":"4","province":"AB","timezone":"America/Edmonton"}],
        "shifts":[{"id":"1C2D3E4F-5A6B-4C7D-8E9F-0A1B2C3D4E5F","employmentId":"0B9A2C4D-1E3F-4A5B-8C7D-6E5F4A3B2C1D",
        "date":"2026-12-05","start":"22:00","end":"06:00","breakMinutes":30,"source":"manual"}],
        "obligations":[{"id":"2D3E4F5A-6B7C-4D8E-9F0A-1B2C3D4E5F6A","name":"Rent",
        "accountId":"6F1C8F7A-3B7E-4F4B-9D0A-2D7C5E4B9A10","amount":"1200.00","cadence":"monthly","firstDue":"2026-12-01"}]}
        """

    private func page(_ fields: String) throws -> WalletFeedPage {
        try JSONDecoder().decode(WalletFeedPage.self, from: Data("""
            {"fromVersion":1,"hasMore":false,"accounts":[],"entries":[],\(fields)}
            """.utf8))
    }

    @Test func planOnlyFeedPageReplacesCachedPlans() throws {
        let bank = Account(id: Self.account, name: "Chequing", kind: .chequing, currency: .CAD, balance: "40.00")
        let current = Wallet(version: 1, accounts: [bank], entries: [])
        let merged = try current.applying(page(#""version":2,"planChanges":1,"plans":"# + Self.planJSON))
        #expect(merged.version == 2)
        #expect(merged.accounts == current.accounts && merged.entries == current.entries)
        #expect(merged.plans.employments.map(\.rates) == [[.init(from: "2000-01-01", amount: "18.50")]])
        #expect(merged.plans.shifts.map(\.end) == ["06:00"])
        #expect(merged.plans.obligations.map(\.amount) == ["1200.00"])

        let account = Account(id: UUID(), name: "Savings", kind: .savings, currency: .CAD, balance: "0.00")
        let accountPage = WalletFeedPage(fromVersion: 2, version: 3, hasMore: false, accounts: [account], entries: [])
        #expect(try merged.applying(accountPage).plans == merged.plans)
    }

    @Test func planPageWithoutPlansIsRejected() throws {
        let current = Wallet(version: 1, accounts: [], entries: [])
        #expect(throws: WalletSyncProblem.invalidPage) { try current.applying(page(#""version":2,"planChanges":1"#)) }
        #expect(throws: WalletSyncProblem.invalidPage) {
            try current.applying(page(#""version":2,"planChanges":0,"plans":"# + Self.planJSON))
        }
    }

    @Test func planRevisionMismatchIsRejected() throws {
        let current = Wallet(version: 1, accounts: [], entries: [])
        for fields in [#""version":2,"planChanges":2,"plans":"#, #""version":3,"planChanges":1,"plans":"#,
                       #""version":1,"planChanges":1,"plans":"#] {
            #expect(throws: WalletSyncProblem.invalidPage) { try current.applying(page(fields + Self.planJSON)) }
        }
        #expect(throws: (any Error).self) { try page(#""version":2"#) }
    }

    @Test func legacySnapshotWithoutPlansDecodes() throws {
        let legacy = Data(#"{"wallet":{"version":3,"accounts":[],"entries":[]},"queue":[]}"#.utf8)
        let local = try JSONDecoder().decode(LocalWallet.self, from: legacy)
        #expect(local.wallet?.version == 3)
        #expect(local.wallet?.plans == Plans())
        let roundTrip = try JSONDecoder().decode(Wallet.self, from: JSONEncoder().encode(Wallet(version: 4, accounts: [], entries: [],
            plans: JSONDecoder().decode(Plans.self, from: Data(Self.planJSON.utf8)))))
        #expect(roundTrip.plans.employments.count == 1)
    }

    @Test func planDraftsShareTheDurableQueueAndEncodeOnlyTheirRecord() throws {
        var local = LocalWallet(wallet: Wallet(version: 9, accounts: [], entries: []))
        let plans = try JSONDecoder().decode(Plans.self, from: Data(Self.planJSON.utf8))
        let drafts = [
            Mutation(kind: .employment, employment: plans.employments[0]),
            Mutation(kind: .shift, shifts: plans.shifts),
            Mutation(kind: .obligation, obligation: plans.obligations[0]),
            Mutation(kind: .retire, retire: .init(kind: .shift, id: plans.shifts[0].id))
        ]
        for draft in drafts {
            let enqueued = local.enqueue(draft)
            #expect(enqueued)
        }
        #expect(local.queue.map(\.mutation.expectedVersion) == [9, 10, 11, 12])
        #expect(local.queue.map(\.id) == drafts.map(\.id))

        let wire = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(local.queue[1].mutation)) as? [String: Any])
        #expect(Set(wire.keys) == ["id", "expectedVersion", "kind", "shifts"])
        let shift = try #require((wire["shifts"] as? [[String: Any]])?.first)
        #expect(shift["end"] as? String == "06:00" && shift["breakMinutes"] as? Int == 30 && shift["sourceUid"] == nil)
        let retire = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(drafts[3])) as? [String: Any])
        #expect((retire["retire"] as? [String: String])?["kind"] == "shift")
        #expect(try JSONDecoder().decode(LocalWallet.self, from: JSONEncoder().encode(local)) == local)
    }

    @Test func forecastDecodesServerPaychequesAndComparisonsExactly() throws {
        let json = """
            {"walletVersion":12,"calculationVersion":"cash-forecast-v1","currency":"CAD","anchorDate":"2026-12-04",
            "openingBalance":"100.00","endingBalance":"-200.10","lowestBalance":"-200.10","firstShortfall":"2026-12-10",
            "points":[{"date":"2026-12-05","balance":"100.00","change":"0.00"}],
            "events":[{"date":"2026-12-10","kind":"paycheck","basis":"estimated","description":"Synthetic Grocer paycheque",
            "amount":"512.34","sourceId":"0b9a2c4d-1e3f-4a5b-8c7d-6e5f4a3b2c1d","paycheck":{"employmentId":"0b9a2c4d-1e3f-4a5b-8c7d-6e5f4a3b2c1d",
            "periodStart":"2026-11-15","periodEnd":"2026-11-28","scheduledPayDate":"2026-12-05","payDate":"2026-12-04",
            "regularMinutes":4500,"overtimeMinutes":30,"holidayMinutes":0,"shiftCount":9,"wages":"576.92","holidayPay":"0.00",
            "vacationPay":"23.08","vacationAccrued":"0.00","bonus":"0.00","gross":"600.00","cpp":"31.06","cpp2":"0.00","ei":"9.84",
            "federalTax":"35.21","provincialTax":"11.55","deductions":[{"name":"Union dues","amount":"0.00","timing":"pretax"}],
            "net":"512.34","rules":"ab-2026-01","holidays":[]}},
            {"date":"2026-12-10","kind":"obligation","basis":"planned","description":"Rent","amount":"-1200.00",
            "sourceId":"2d3e4f5a-6b7c-4d8e-9f0a-1b2c3d4e5f6a"}],
            "assumptions":["Synthetic"],"comparison":{"fromVersion":9,"endingBalance":"999.90","endingChange":"-1200.00",
            "openingChange":"0.00","changes":[{"date":"2026-12-10","kind":"obligation","description":"Rent","before":"0.00",
            "after":"-1200.00","change":"-1200.00"}],"causes":[{"version":12,"kind":"obligation","summary":"Rent"}]}}
            """
        let forecast = try JSONDecoder().decode(Forecast.self, from: Data(json.utf8))
        let check = try #require(forecast.events.first?.paycheck)
        #expect(check.net == "512.34" && check.cpp2 == "0.00" && check.rules == "ab-2026-01")
        #expect(check.scheduledPayDate == "2026-12-05" && check.wages == "576.92" && check.deductions.first?.timing == .pretax)
        #expect(forecast.events.map(\.basis) == [.estimated, .planned])
        #expect(forecast.comparison?.changes.first?.change == "-1200.00")
        #expect(Mutation.Kind(rawValue: try #require(forecast.comparison?.causes.first?.kind)) == .obligation)
        let request = try JSONEncoder().encode(ForecastRequest(currency: .CAD, anchorDate: "2026-12-04", days: 60))
        #expect(String(decoding: request, as: UTF8.self).contains("compareVersion") == false)
    }

    @Test func planInputsStayExact() {
        let locale = Locale(identifier: "en_CA")
        #expect(Money.change("-1200.00", currency: .CAD).hasPrefix("-"))
        #expect(Money.change("12.50", currency: .CAD).hasPrefix("+"))
        #expect(vacationPercent("4", locale: locale) == "4")
        #expect(vacationPercent("4,5", locale: Locale(identifier: "fr_CA")) == "4.5")
        #expect(vacationPercent("20.01", locale: locale) == nil)
        #expect(vacationPercent("4.555", locale: locale) == nil)
        let night = Calendar.current.date(bySettingHour: 22, minute: 5, second: 0, of: .now)!
        #expect(clockTime(night) == "22:05")
    }

    private static let fullPlansJSON = """
        {"employments":[{"id":"0b9a2c4d-1e3f-4a5b-8c7d-6e5f4a3b2c1d","name":"Synthetic Grocer",
        "accountId":"6f1c8f7a-3b7e-4f4b-9d0a-2d7c5e4b9a10","payType":"hourly",
        "rates":[{"from":"2026-01-01","amount":"18.50"},{"from":"2026-12-14","amount":"19.25"}],
        "frequency":"biweekly","periodEnd":"2026-11-28","payDelayDays":6,"payDateRule":"previous_business_day",
        "vacation":{"treatment":"accrued","percent":"4.00"},"holiday":{"eligible":true,"normalDays":[1,3,5]},
        "federalClaim":"0.00","deductions":[{"name":"Union dues","kind":"percent","amount":"1.50","timing":"pretax"}],
        "ytd":{"asOf":"2026-11-20","pensionable":"20000.00","cpp":"1100.00","cpp2":"0.00","ei":"320.00"},
        "province":"AB","timezone":"America/Edmonton"}],
        "shifts":[],"obligations":[],
        "earnings":[{"id":"3e4f5a6b-7c8d-4e9f-8a1b-2c3d4e5f6a7b","employmentId":"0b9a2c4d-1e3f-4a5b-8c7d-6e5f4a3b2c1d",
        "payDate":"2026-12-18","kind":"bonus","amount":"250.00","description":""}],
        "links":[{"id":"4f5a6b7c-8d9e-4f0a-9b2c-3d4e5f6a7b8c","employmentId":"0b9a2c4d-1e3f-4a5b-8c7d-6e5f4a3b2c1d",
        "periodEnd":"2026-11-28","decision":"matched","entryIds":["5a6b7c8d-9e0f-4a1b-8c3d-4e5f6a7b8c9d"]}],
        "statements":[{"id":"6b7c8d9e-0f1a-4b2c-9d4e-5f6a7b8c9d0e","employmentId":"0b9a2c4d-1e3f-4a5b-8c7d-6e5f4a3b2c1d",
        "documentHash":"\(String(repeating: "a", count: 64))","source":"pdf","periodEnd":"2026-11-28","payDate":"2026-12-04",
        "gross":"600.00","net":"512.34","incomeTax":"46.76"}]}
        """

    @Test func fullEmploymentTermsAndPayRecordsDecodeExactly() throws {
        let plans = try JSONDecoder().decode(Plans.self, from: Data(Self.fullPlansJSON.utf8))
        let job = try #require(plans.employments.first)
        #expect(job.payType == .hourly && job.payDateRule == .previousBusinessDay)
        #expect(job.rate(on: "2026-12-13") == "18.50" && job.rate(on: "2026-12-14") == "19.25" && job.rate(on: "2025-06-01") == "18.50")
        #expect(job.vacation == .init(treatment: .accrued, percent: "4.00"))
        #expect(job.holiday.normalDays == [1, 3, 5] && job.federalClaim == "0.00" && job.provincialClaim == nil)
        #expect(job.deductions.first?.kind == .percent && job.ytd?.cpp == "1100.00")
        #expect(plans.earnings.first?.amount == "250.00" && plans.earnings.first?.kind == .bonus)
        #expect(plans.links.first?.decision == .matched && plans.links.first?.entryIds.count == 1)
        #expect(plans.statements.first?.incomeTax == "46.76" && plans.statements.first?.cpp == nil)
        #expect(try JSONDecoder().decode(Plans.self, from: JSONEncoder().encode(plans)) == plans)
    }

    @Test func olderCachesDecodeWithDefaultsAndLegacyTermsMapAsTheServerDoes() throws {
        let legacy = try JSONDecoder().decode(Plans.self, from: Data(Self.planJSON.utf8))
        #expect(legacy.earnings.isEmpty && legacy.links.isEmpty && legacy.statements.isEmpty)
        let job = try #require(legacy.employments.first)
        #expect(job.rates == [.init(from: "2000-01-01", amount: "18.50")])
        #expect(job.vacation == .init(treatment: .perCheque, percent: "4"))
        #expect(job.payType == .hourly && job.payDateRule == .exact && job.holiday == .init() && job.deductions.isEmpty)

        let none = try JSONDecoder().decode(Employment.self, from: Data("""
            {"id":"0b9a2c4d-1e3f-4a5b-8c7d-6e5f4a3b2c1d","name":"Old","accountId":"6f1c8f7a-3b7e-4f4b-9d0a-2d7c5e4b9a10",
            "hourlyRate":"20.00","frequency":"weekly","periodEnd":"2026-11-28","payDelayDays":3,"vacationPayPercent":"0"}
            """.utf8))
        #expect(none.vacation.treatment == .none)

        let wire = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        #expect(wire["hourlyRate"] == nil && wire["vacationPayPercent"] == nil && wire["federalClaim"] == nil && wire["ytd"] == nil)
        #expect((wire["rates"] as? [[String: String]])?.first?["amount"] == "18.50")
        #expect((wire["vacation"] as? [String: String])?["treatment"] == "per_cheque")
    }

    @Test func payRecordDraftsUseTheDurableQueueAndEncodeOnlyTheirRecord() throws {
        let plans = try JSONDecoder().decode(Plans.self, from: Data(Self.fullPlansJSON.utf8))
        var local = LocalWallet(wallet: Wallet(version: 20, accounts: [], entries: [], plans: plans))
        let drafts = [
            Mutation(kind: .earning, earning: plans.earnings[0]),
            Mutation(kind: .reconciliation, reconciliation: plans.links[0]),
            Mutation(kind: .statement, statement: plans.statements[0]),
            Mutation(kind: .retire, retire: .init(kind: .earning, id: plans.earnings[0].id)),
            Mutation(kind: .retire, retire: .init(kind: .reconciliation, id: plans.links[0].id)),
            Mutation(kind: .retire, retire: .init(kind: .statement, id: plans.statements[0].id))
        ]
        for draft in drafts {
            let enqueued = local.enqueue(draft)
            #expect(enqueued)
        }
        #expect(local.queue.map(\.mutation.expectedVersion) == Array(20...25))
        let keys = try drafts.map { draft in
            Set(try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any]).keys)
        }
        #expect(keys[0] == ["id", "expectedVersion", "kind", "earning"])
        #expect(keys[1] == ["id", "expectedVersion", "kind", "reconciliation"])
        #expect(keys[2] == ["id", "expectedVersion", "kind", "statement"])
        let link = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(drafts[1])) as? [String: Any])
        #expect((link["reconciliation"] as? [String: Any])?["decision"] as? String == "matched")
        let retire = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(drafts[4])) as? [String: Any])
        #expect((retire["retire"] as? [String: String])?["kind"] == "reconciliation")
        let statement = try #require((JSONSerialization.jsonObject(with: JSONEncoder().encode(drafts[2])) as? [String: Any])?["statement"] as? [String: Any])
        #expect(statement["cpp"] == nil && statement["gross"] as? String == "600.00")
        #expect(try JSONDecoder().decode(LocalWallet.self, from: JSONEncoder().encode(local)) == local)
        // A queued draft written before these kinds existed still decodes.
        let old = Data(#"{"id":"1C2D3E4F-5A6B-4C7D-8E9F-0A1B2C3D4E5F","expectedVersion":3,"kind":"expense","amount":"1.00"}"#.utf8)
        #expect(try JSONDecoder().decode(Mutation.self, from: old).earning == nil)
    }

    @Test func paychequeReviewAndParsedStatementDecode() throws {
        let review = try JSONDecoder().decode(PaychequeReview.self, from: Data("""
            {"walletVersion":30,"anchorDate":"2026-12-04","paycheques":[{"employmentId":"0b9a2c4d-1e3f-4a5b-8c7d-6e5f4a3b2c1d",
            "employer":"Synthetic Grocer","periodStart":"2026-11-15","periodEnd":"2026-11-28","payDate":"2026-12-04",
            "expectedNet":"512.34","status":"candidates","candidates":[{"entryIds":["5a6b7c8d-9e0f-4a1b-8c3d-4e5f6a7b8c9d"],
            "actual":"512.34","difference":"0.00","dayOffset":0,"score":125,"confidence":"strong",
            "reasons":["Amount equals the estimated net pay"]}],"statement":{"statementId":"6b7c8d9e-0f1a-4b2c-9d4e-5f6a7b8c9d0e",
            "lines":[{"name":"Net pay","expected":"512.34","statement":"500.00","flagged":true}]}}]}
            """.utf8))
        let item = try #require(review.paycheques.first)
        #expect(item.status == .candidates && item.link == nil && item.candidates.first?.confidence == .strong)
        #expect(item.statement?.lines.first?.flagged == true)
        let empty = try JSONDecoder().decode(PaychequeReview.self, from: Data("""
            {"walletVersion":31,"anchorDate":"2026-12-05","paycheques":[{"employmentId":"0b9a2c4d-1e3f-4a5b-8c7d-6e5f4a3b2c1d",
            "employer":"Synthetic Grocer","periodStart":"2026-11-29","periodEnd":"2026-12-12","payDate":"2026-12-18",
            "expectedNet":"700.00","status":"upcoming","candidates":null}]}
            """.utf8))
        #expect(empty.paycheques.first?.candidates.isEmpty == true && empty.paycheques.first?.status == .upcoming)
        let parsed = try JSONDecoder().decode(ParsedStatement.self, from: Data("""
            {"parser":"statement-text-v1","fields":[{"name":"net","value":"1103.64","ytd":"20500.00","confidence":"high",
            "line":11,"source":"Net Pay 1,103.64 20,500.00"}],"checks":[{"name":"Pay date","passed":false,"detail":"Missing"}]}
            """.utf8))
        #expect(parsed.fields.first?.ytd == "20500.00" && parsed.checks.first?.passed == false)
    }

    private func termsDraft(
        rates: [(String, String)] = [("21.50", "2026-01-01")], payType: Employment.PayType = .hourly, weeklyHours: String = "",
        vacation: Employment.Vacation.Treatment = .none, percent: String = "4", federal: String = "", provincial: String = "",
        deductions: [(String, Employment.Deduction.Kind, String, Employment.Deduction.Timing)] = [], keeping: Employment? = nil
    ) -> Result<Employment, DraftProblem> {
        EmploymentDraft.build(id: nil, name: "Synthetic Grocer", accountId: Self.account, payType: payType,
                              rates: rates.map { (amount: $0.0, from: $0.1) }, weeklyHours: weeklyHours, frequency: .biweekly,
                              periodEnd: "2026-11-28", payDelay: 6, payDateRule: .nextBusinessDay, vacation: vacation,
                              percent: percent, holidayEligible: true, normalDays: [5, 1], federalClaim: federal,
                              provincialClaim: provincial, deductions: deductions.map { (name: $0.0, kind: $0.1, amount: $0.2, timing: $0.3) },
                              keeping: keeping, locale: Locale(identifier: "en_CA"))
    }

    @Test func termsEditorBuildsExactTermsWithinTheAPILimits() throws {
        let job = try termsDraft(rates: [("22.25", "2027-01-04"), ("21.5", "2026-01-01")], vacation: .perCheque, percent: "6",
                                 federal: "0", provincial: "0", deductions: [("Union dues", .percent, "1.5", .pretax)]).get()
        #expect(job.rates == [.init(from: "2026-01-01", amount: "21.5"), .init(from: "2027-01-04", amount: "22.25")])
        #expect(job.vacation == .init(treatment: .perCheque, percent: "6") && job.payDateRule == .nextBusinessDay)
        #expect(job.holiday.normalDays == [1, 5] && job.federalClaim == "0" && job.provincialClaim == "0")
        #expect(job.deductions == [.init(name: "Union dues", kind: .percent, amount: "1.5", timing: .pretax)])
        #expect(try termsDraft().get().federalClaim == nil)

        let ytd = YearToDate(asOf: "2026-11-20", pensionable: "1.00", cpp: "0.05", cpp2: "0.00", ei: "0.02")
        var existing = job
        existing.ytd = ytd
        #expect(try termsDraft(keeping: existing).get().ytd == ytd)
    }

    @Test(arguments: [
        ("rate", "Enter each hourly rate"), ("dates", "own effective date"), ("salary", "weekly hours"),
        ("vacation", "vacation pay"), ("claim", "TD1 claim"), ("deduction", "deduction")
    ])
    func termsEditorRejectsWhatTheAPIRejects(_ input: (String, String)) {
        let result = switch input.0 {
        case "rate": termsDraft(rates: [("10000.01", "2026-01-01")])
        case "dates": termsDraft(rates: [("20", "2026-01-01"), ("21", "2026-01-01")])
        case "salary": termsDraft(rates: [("52000", "2026-01-01")], payType: .salary)
        case "vacation": termsDraft(vacation: .accrued, percent: "20.5")
        case "claim": termsDraft(federal: "-1")
        default: termsDraft(deductions: [("Pension", .percent, "101", .pretax)])
        }
        guard case .failure(let problem) = result else {
            Issue.record("Expected \(input.0) to be rejected")
            return
        }
        #expect(problem.message.contains(input.1))
    }

    @Test func effectiveRecordsApplyQueuedDraftsAndRemovals() throws {
        let plans = try JSONDecoder().decode(Plans.self, from: Data(Self.fullPlansJSON.utf8))
        var local = LocalWallet(wallet: Wallet(version: 1, accounts: [], entries: [], plans: plans))
        var renamed = plans.employments[0]
        renamed.name = "Renamed"
        let second = Employment(name: "Second job", accountId: Self.account, rates: [.init(from: "2026-01-01", amount: "18.00")],
                                frequency: .weekly, periodEnd: "2026-11-28", payDelayDays: 3)
        let bonus = Earning(employmentId: second.id, payDate: "2026-12-20", kind: .bonus, amount: "100.00")
        _ = local.enqueue(Mutation(kind: .employment, employment: renamed))
        _ = local.enqueue(Mutation(kind: .employment, employment: second))
        _ = local.enqueue(Mutation(kind: .earning, earning: bonus))
        _ = local.enqueue(Mutation(kind: .retire, retire: .init(kind: .earning, id: plans.earnings[0].id)))
        _ = local.enqueue(Mutation(kind: .retire, retire: .init(kind: .reconciliation, id: plans.links[0].id)))
        #expect(local.effectiveEmployments.map(\.name) == ["Renamed", "Second job"])
        #expect(local.effectiveEarnings == [bonus])
        #expect(local.effectiveLinks.isEmpty && local.effectiveStatements == plans.statements)
        #expect(local.pendingRecordIDs == [renamed.id, second.id, bonus.id])
    }

    @Test func urlRejectsCredentialsAndInsecureRemoteHosts() {
        #expect(API.validatedBase("https://API.BARYA.test:443/")?.absoluteString == "https://api.barya.test")
        #expect(API.validatedBase("https://name:secret@barya.test") == nil)
        #expect(API.validatedBase("https://barya.test/?destination=other") == nil)
        #expect(API.validatedBase("http://barya.test") == nil)
    }
}

struct DecisionLabTests {
    private let offer = UUID(uuidString: "6F1D3C1E-2A44-4E36-9C1B-0D7B5E2F9A10")!

    @Test func vehicleBuildsTheWebRequest() throws {
        var form = DecisionForm(date: "2026-12-17")
        form.template = .vehicle
        #expect(form.plan(currency: .CAD, today: "2026-12-10", offerId: offer) == .missing("Enter the price and the annual rate."))
        form.price = "18000.00"
        form.down = "2000.00"
        form.costs = "180.00"
        guard case .decision(let request) = form.plan(currency: .CAD, today: "2026-12-10", offerId: offer) else { Issue.record("No request"); return }
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as! [String: Any]
        let decision = json["decision"] as! [String: Any]
        #expect(json["anchorDate"] as? String == "2026-12-10" && json["monthlyCosts"] as? String == "180" && json["deposit"] == nil)
        #expect(decision["kind"] as? String == "loan" && decision["description"] as? String == "Vehicle" && decision["date"] as? String == "2026-12-17")
        #expect(decision["amount"] as? String == "18000" && decision["downPayment"] as? String == "2000")
        #expect(decision["annualRate"] as? String == "6.49" && decision["termMonths"] as? Int == 60)
        form.costs = "1.234"
        #expect(form.plan(currency: .CAD, today: "2026-12-10", offerId: offer) == .missing("Enter the price and the annual rate."))
    }

    @Test func moveAddsDepositAndRunningCosts() {
        var form = DecisionForm(date: "2026-12-17")
        form.template = .move
        form.rent = "1450"
        form.deposit = "725"
        guard case .decision(let request) = form.plan(currency: .USD, today: "2026-12-10", offerId: offer) else { Issue.record("No request"); return }
        #expect(request.currency == .USD && request.deposit == "725" && request.monthlyCosts == nil)
        #expect(request.decision.kind == .recurring && request.decision.direction == "expense" && request.decision.cadence == "monthly")
        #expect(request.decision.description == "Rent")
    }

    @Test func hourlyOfferIncludesItsShiftPattern() throws {
        var form = DecisionForm(date: "2027-01-04")
        form.template = .job
        form.employer = "Harbour Clinic"
        form.pay = "24.50"
        form.account = UUID().uuidString
        form.weekdays = []
        #expect(form.plan(currency: .CAD, today: "2026-12-10", offerId: offer) == .missing("Choose the days you would work."))
        form.weekdays = [2, 4]
        guard case .offer(let request) = form.plan(currency: .CAD, today: "2026-12-10", offerId: offer), let draft = request.draft else {
            Issue.record("No offer"); return
        }
        #expect(request.days == 365 && request.scenarioIds.isEmpty && draft.name == "Accept Harbour Clinic")
        #expect(draft.changes.map(\.kind) == [.job, .weeklyShifts])
        let job = try #require(draft.changes[0].employment)
        #expect(job.id == offer && job.payType == .hourly && job.frequency == .biweekly && job.periodEnd == "2027-01-17")
        #expect(job.payDelayDays == 5 && job.startDate == "2027-01-04" && job.rates == [.init(from: "2027-01-04", amount: "24.5")])
        #expect(draft.changes[1].employmentId == offer.uuidString.lowercased() && draft.changes[1].weekdays == [2, 4])
        form.salary = true
        guard case .offer(let salaried) = form.plan(currency: .CAD, today: "2026-12-10", offerId: offer) else { Issue.record("No offer"); return }
        #expect(salaried.draft?.changes.map(\.kind) == [.job] && salaried.draft?.changes[0].employment?.weeklyHours == "40")
    }

    @Test func offerImpactMatchesTheServerMeasure() throws {
        func branch(_ points: [(String, String)], shortfall: Int, runway: Int, first: String?) throws -> MultiverseResult.Branch {
            let body: [String: Any] = [
                "id": "b", "name": "b", "evaluatedAt": 3, "assumptions": [],
                "metrics": ["endingBalance": points.last!.1, "lowestBalance": "0.00", "debt": "0.00", "netWorth": "0.00",
                            "shortfallDays": shortfall, "runwayDays": runway, "firstShortfall": first as Any],
                "points": points.map { ["date": $0.0, "balance": $0.1, "change": "0.00"] },
            ]
            return try JSONDecoder().decode(MultiverseResult.Branch.self, from: JSONSerialization.data(withJSONObject: body))
        }
        let base = try branch([("2026-12-11", "100.00"), ("2026-12-20", "100.00"), ("2027-01-15", "90.00")], shortfall: 0, runway: 365, first: nil)
        let offer = try branch([("2026-12-11", "100.00"), ("2026-12-20", "-5.25"), ("2027-01-15", "1240.10")], shortfall: 3, runway: 9, first: "2026-12-20")
        let impact = DecisionResult.impact(baseline: base, option: offer, anchor: "2026-12-10", payday: "2026-12-24")
        #expect(impact.immediate == "-105.25" && impact.beforePayday == "-105.25" && impact.paydayDate == "2026-12-24")
        #expect(impact.day30 == "-105.25" && impact.day90 == "1150.10" && impact.day365 == "1150.10")
        #expect(impact.shortfallDays == 3 && impact.shortfallAfter == "2026-12-20" && impact.runwayDaysBefore == 365 && impact.runwayDaysAfter == 9)
        let unchanged = DecisionResult.impact(baseline: base, option: base, anchor: "2026-12-10", payday: nil)
        #expect(unchanged.immediate == "0.00" && unchanged.beforePayday == "0.00" && unchanged.paydayDate == nil)
        #expect(wireCents(-5) == "-0.05" && wireCents(123456) == "1234.56")
    }
}

struct InboxTests {
    private let body = """
    {"walletVersion": 12, "calculationVersion": "sentinel-v1", "anchorDate": "2026-12-10",
     "findings": [
      {"fingerprint": "missing:a", "rule": "missing_paycheque", "severity": "critical", "title": "No deposit for the 2026-11-26 paycheque",
       "why": "Expected on 2026-11-26.", "impact": "-812.40", "confidence": "likely", "limitations": "Deposits can take two days.",
       "records": [{"kind": "paycheque", "date": "2026-11-26", "description": "Estimated paycheque", "amount": "812.40"}],
       "actions": [{"kind": "review_paycheques", "label": "Review paycheques"}, {"kind": "resolve", "label": "Mark resolved"}], "status": "open"},
      {"fingerprint": "dup:b", "rule": "duplicate_charge", "severity": "info", "title": "Two equal charges", "why": "Same day.",
       "confidence": "possible", "limitations": "", "records": [], "actions": [], "status": "snoozed", "snoozedUntil": "2026-12-17"}],
     "paycheques": [], "bills": [{"id": "1b1e6a62-8f8f-4c55-8c39-4cf0f3f9a0c1", "date": "2026-12-12", "description": "Rent", "amount": "1450.00"}],
     "preferences": {"disabled": null}, "automations": [{"kind": "inbox", "title": "Rent reserved", "notify": true}]}
    """

    @Test func decodesTheServerInboxAndSurvivesTheEncryptedCache() throws {
        let inbox = try JSONDecoder().decode(Inbox.self, from: Data(body.utf8))
        #expect(inbox.findings.map(\.status) == [.open, .snoozed] && inbox.findings[0].severity == .critical)
        #expect(inbox.preferences.disabled.isEmpty && inbox.bills.first?.amount == "1450.00" && inbox.automations?.first?.notify == true)
        var local = LocalWallet(wallet: Wallet(version: 12, accounts: [], entries: []))
        local.inbox = inbox
        let restored = try JSONDecoder().decode(LocalWallet.self, from: JSONEncoder().encode(local))
        #expect(restored.inbox == inbox)
        let legacy = try JSONDecoder().decode(LocalWallet.self, from: JSONEncoder().encode(LocalWallet(wallet: local.wallet)))
        #expect(legacy.inbox == nil)
        #expect(proseDates("No deposit for the 2026-11-26 paycheque") == "No deposit for the \(displayDay("2026-11-26")) paycheque")
    }

    @Test func queuedDecisionsApplyBeforeTheySyncAndCountTowardAttention() throws {
        var local = LocalWallet(wallet: Wallet(version: 12, accounts: [], entries: []))
        local.inbox = try JSONDecoder().decode(Inbox.self, from: Data(body.utf8))
        #expect(local.inboxAttention == 1)
        #expect(inboxSummary(local, offline: false) == "1 finding to review")
        let snooze = Mutation(kind: .alert, alert: AlertDecision(fingerprint: "missing:a", status: .snoozed, until: "2026-12-17"))
        let queued = local.enqueue(snooze)
        #expect(queued)
        #expect(local.decidedFindings[0].status == .snoozed && local.decidedFindings[0].snoozedUntil == "2026-12-17")
        #expect(local.inboxAttention == 0 && inboxSummary(local, offline: false) == "Nothing needs a decision right now.")
        local.queue[0].problem = .init(message: "Changed elsewhere", canReview: true)
        #expect(local.inboxAttention == 1)
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(local.queue[0].mutation)) as! [String: Any]
        #expect(wire["kind"] as? String == "alert" && wire["expectedVersion"] as? Int == 12)
        #expect(wire["alert"] as? [String: String] == ["fingerprint": "missing:a", "status": "snoozed", "until": "2026-12-17"])
        let settings = Mutation(kind: .preferences, preferences: SentinelPreferences(disabled: ["unusual_spending"], lowBalance: "250"))
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as! [String: Any]
        #expect((encoded["preferences"] as? [String: Any])?["disabled"] as? [String] == ["unusual_spending"])
        #expect(inboxSummary(LocalWallet(), offline: true) == "Reconnect to see Sentinel findings.")
    }
}

struct AutopilotTests {
    private let body = """
    {"walletVersion": 9, "calculationVersion": "autopilot-v1", "dryRun": true, "runs": null, "envelopes": [{"name": "Savings", "amount": "123.46"}],
     "history": [{"id": "1d9a0b8e-0000-4000-8000-000000000001", "automationId": "5b1f7d10-6a4e-4f7a-9d0b-6c2d3e4f5a6b", "automation": "Payday savings",
                  "triggerKey": "transaction_recorded:e1", "trigger": "Bonus", "status": "succeeded", "revision": 8,
                  "records": [{"kind": "allocation", "envelope": "Savings", "amount": "123.46", "detail": "Set aside from Bonus"}]}],
     "rules": [{"id": "5b1f7d10-6a4e-4f7a-9d0b-6c2d3e4f5a6b", "name": "Payday savings", "enabled": true, "since": 0,
                "trigger": {"kind": "transaction_recorded"}, "conditions": null,
                "actions": [{"kind": "allocate", "envelope": "Savings", "mode": "percent", "amount": "10"}, {"kind": "summary"}]}]}
    """

    @Test func describesRulesInTheWebWording() {
        var rule = Automation(name: "Payday savings", actions: [.init(envelope: "Savings")])
        #expect(rule.sentence == "When a paycheque is confirmed, set aside 10% in Savings.")
        rule.trigger = .init(kind: .billUpcoming, days: 5)
        rule.conditions = [.init(field: .description, op: .contains, value: "Rent")]
        rule.actions.append(.blank(.reserveBills))
        rule.actions.append(Automation.Action(kind: .notify, envelope: nil, mode: nil, amount: nil, title: "Bills soon"))
        #expect(rule.sentence == "When a bill is coming up within 5 days, if description contains “Rent”, set aside 10% in Savings, then reserve bills due within 14 days, then notify: Bills soon.")
    }

    @Test func decodesResultsAndCachesThemWithQueuedRulesApplied() throws {
        let result = try JSONDecoder().decode(AutopilotResult.self, from: Data(body.utf8))
        #expect(result.runs.isEmpty && result.history.first?.records.first?.amount == "123.46")
        let rule = try #require(result.rules.first)
        #expect(rule.conditions.isEmpty && rule.since == 0 && rule.actions.map(\.kind) == [.allocate, .summary] && rule.actions[1].envelope == nil)
        var local = LocalWallet(wallet: Wallet(version: 9, accounts: [], entries: []))
        local.autopilot = result
        var off = rule
        off.enabled = false
        let added = Automation(name: "Rent watch", since: 9)
        #expect(local.enqueue(Mutation(kind: .automation, automation: off)) && local.enqueue(Mutation(kind: .automation, automation: added)))
        let restored = try JSONDecoder().decode(LocalWallet.self, from: JSONEncoder().encode(local))
        #expect(restored.autopilot == result)
        #expect(restored.effectiveRules == [off, added] && restored.autopilot?.rules == [rule])
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(local.queue[0].mutation)) as! [String: Any]
        let automation = try #require(wire["automation"] as? [String: Any])
        #expect(wire["kind"] as? String == "automation" && automation["enabled"] as? Bool == false && automation["since"] as? Int == 0)
        #expect((automation["trigger"] as? [String: Any])?["kind"] as? String == "transaction_recorded")
        #expect((automation["actions"] as? [[String: Any]])?.last?.keys.sorted() == ["kind"])
        let request = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AutopilotRequest(anchorDate: "2026-12-10", dryRun: true))) as! [String: Any]
        #expect(request.keys.sorted() == ["anchorDate", "dryRun"])
    }

    @Test func normalizesAmountsAndRejectsIncompleteRules() {
        var rule = Automation(name: "  ", actions: [.init(envelope: " Savings ", amount: "12.50")])
        #expect(rule.normalize() == "Enter a rule name of up to 80 characters.")
        rule.name = "Split"
        rule.trigger = .init(kind: .balanceBelow, threshold: "500.00")
        rule.conditions = [.init(field: .amount, op: .gt, value: "100.00")]
        #expect(rule.normalize() == nil)
        #expect(rule.trigger.threshold == "500" && rule.conditions[0].value == "100" && rule.actions[0].envelope == "Savings" && rule.actions[0].amount == "12.5")
        rule.actions[0].amount = "120"
        #expect(rule.normalize() == "Each allocation needs an envelope and an amount, or a percent up to 100.")
        rule.actions[0].mode = .fixed
        #expect(rule.normalize() == nil)
        rule.actions = [.blank(.categorize)]
        #expect(rule.normalize() == "Enter a category of up to 40 characters.")
    }
}

struct PromotionTests {
    /// The same scenario and expectations as the web's promotion test, so both clients plan identical records.
    @Test func mapsChangesToPlannedRecordsAndPromotesOnlyOnce() throws {
        let account = UUID()
        let job = Employment(id: UUID(), name: "Riverside", accountId: account, rates: [.init(from: "2026-01-01", amount: "21.50")],
                             frequency: .biweekly, periodEnd: "2026-11-28", payDelayDays: 6)
        var offer = job
        offer.id = UUID()
        offer.name = "Harbour"
        offer.rates = [.init(from: "2027-01-04", amount: "24.00")]
        let phone = Obligation(name: "Phone", accountId: account, amount: "47.00", cadence: .monthly, firstDue: "2026-11-18")
        let plans = Plans(employments: [job], obligations: [phone])
        let scenario = SavedScenario(name: "Plan", baseVersion: 3, changes: [
            .init(kind: .recurring, description: "Gym", date: "2027-01-03", amount: "45.00", direction: "expense", cadence: "monthly"),
            .init(kind: .recurring, description: "Tutoring", date: "2027-01-03", amount: "80.00", direction: "income", cadence: "weekly"),
            .init(kind: .purchase, description: "Laptop", date: "2027-01-15", amount: "1299.00"),
            .init(kind: .job, date: "2027-01-04", employment: offer, replaces: job.id.uuidString.lowercased()),
            .init(kind: .raise, date: "2027-04-01", amount: "25.50", employmentId: offer.id.uuidString.lowercased()),
            .init(kind: .billChange, date: "2027-02-01", amount: "55.00", obligationId: phone.id.uuidString.lowercased()),
            .init(kind: .loan, date: "2027-01-10", amount: "18000.00", downPayment: "2000.00", annualRate: "6.49", termMonths: 60),
        ])
        var next = 0
        let counter = { () -> UUID in next += 1; return UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", next))! }
        let result = Promotion(scenario: scenario, plans: plans, accountId: account, currency: .CAD, id: counter)
        #expect(result.mutations.allSatisfy { [.obligation, .employment, .retire, .shift].contains($0.kind) })
        let bills = result.mutations.compactMap(\.obligation)
        #expect(bills.first { $0.name == "Gym" } == Obligation(id: counter0(1), name: "Gym", accountId: account, amount: "45.00", cadence: .monthly, firstDue: "2027-01-03"))
        #expect(bills.first { $0.name == "Laptop" } == Obligation(id: counter0(2), name: "Laptop", accountId: account, amount: "1299.00", cadence: .monthly, firstDue: "2027-01-15", endsOn: "2027-01-15"))
        #expect(bills.filter { $0.name == "Phone" }.map { [$0.amount, $0.firstDue, $0.endsOn ?? "-"] } == [["47.00", "2026-11-18", "2027-01-31"], ["55.00", "2027-02-18", "-"]])
        let jobs = result.mutations.compactMap(\.employment)
        #expect(jobs.first { $0.id == offer.id }?.rates == [.init(from: "2027-01-04", amount: "24.00"), .init(from: "2027-04-01", amount: "25.50")])
        #expect(jobs.first { $0.id == job.id }?.endDate == "2027-01-03")
        #expect(result.skipped.count == 2 && result.existing.isEmpty)
        #expect(Promotion.nextDue(Obligation(name: "Rent", accountId: account, amount: "1.00", cadence: .monthly, firstDue: "2027-01-31"), onOrAfter: "2027-02-02") == "2027-02-28")

        // Promoting again once the records have synced creates nothing.
        func merged<T: Identifiable>(_ base: [T], _ updates: [T]) -> [T] where T.ID == UUID { base.filter { b in !updates.contains { $0.id == b.id } } + updates }
        var promoted = plans
        promoted.employments = merged(plans.employments, jobs)
        promoted.obligations = merged(plans.obligations, bills)
        let again = Promotion(scenario: scenario, plans: promoted, accountId: account, currency: .CAD, id: counter)
        #expect(again.mutations.isEmpty && again.created.isEmpty && again.existing.count == result.created.count)
    }

    private func counter0(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))! }
}

struct PasswordPolicyTests {
    /// The same cases as the web's auth tests and the API's NIST-aligned policy.
    @Test func matchesTheServerPolicy() {
        #expect(PasswordPolicy.problem("", email: "") == "Enter a password.")
        #expect(PasswordPolicy.problem("Short1a", email: "") == "Your password needs: at least 15 characters.")
        #expect(PasswordPolicy.problem("plain lowercase passphrase", email: "") == nil)
        #expect(PasswordPolicy.problem("aaaaaaaaaaaaaaaa", email: "") == "Your password needs: no repeated or sequential runs.")
        #expect(PasswordPolicy.problem("horse-123456-battery", email: "") == "Your password needs: no repeated or sequential runs.")
        #expect(PasswordPolicy.problem("avery-river-lantern-7", email: "avery@barya.test") == "Your password needs: leaves out your email name and barya.")
        #expect(PasswordPolicy.problem("my barya wallet key", email: "") == "Your password needs: leaves out your email name and barya.")
        #expect(PasswordPolicy.problem("Orbit-check-2026", email: "avery@barya.test") == nil)
        #expect(PasswordPolicy.problem("lantern river " + String(repeating: "orbit ", count: 10), email: "") == "Use at most 72 bytes.")
        #expect(PasswordPolicy.emailProblem("first.last+tag@sub.example.ca") == nil)
        for bad in ["", "name", "name@", "name@example", "a b@example.com", "name@example.", "<x>@example.com"] {
            #expect(PasswordPolicy.emailProblem(bad) != nil, "\(bad)")
        }
    }
}

struct AuthLinkTests {
    /// Only HTTPS links to the configured web host's confirmation path, with a well-formed token, are accepted.
    @Test func acceptsOnlyTheConfiguredEmailLink() {
        let domain = "staging.barya.test"
        let parse = { (text: String) in AuthLink.parse(URL(string: text)!, domain: domain) }
        #expect(parse("https://staging.barya.test/auth/confirm?token_hash=ab12_-CD&type=signup") == AuthLink(tokenHash: "ab12_-CD", kind: .signup))
        #expect(parse("https://STAGING.barya.test/auth/confirm?type=recovery&token_hash=ff00") == AuthLink(tokenHash: "ff00", kind: .recovery))
        for rejected in [
            "http://staging.barya.test/auth/confirm?token_hash=ab&type=signup",
            "barya://auth/confirm?token_hash=ab&type=signup",
            "https://evil.test/auth/confirm?token_hash=ab&type=signup",
            "https://staging.barya.test.evil.test/auth/confirm?token_hash=ab&type=signup",
            "https://staging.barya.test:8443/auth/confirm?token_hash=ab&type=signup",
            "https://user@staging.barya.test/auth/confirm?token_hash=ab&type=signup",
            "https://staging.barya.test/auth/confirmx?token_hash=ab&type=signup",
            "https://staging.barya.test/auth/confirm?token_hash=ab&type=magiclink",
            "https://staging.barya.test/auth/confirm?token_hash=a%20b&type=signup",
            "https://staging.barya.test/auth/confirm?type=signup",
            "https://staging.barya.test/auth/confirm?token_hash=\(String(repeating: "a", count: 257))&type=signup",
        ] {
            #expect(parse(rejected) == nil, "\(rejected)")
        }
        #expect(AuthLink.parse(URL(string: "https://staging.barya.test/auth/confirm?token_hash=ab&type=signup")!, domain: "") == nil)
        #expect(AuthLink.parse(URL(string: "https://staging.barya.test/auth/confirm?token_hash=ab&type=signup")!, domain: nil) == nil)
    }
}
