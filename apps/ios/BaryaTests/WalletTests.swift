import Foundation
import Testing
@testable import Barya

struct WalletTests {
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
    }

    @Test func urlRejectsCredentialsAndInsecureRemoteHosts() {
        #expect(API.validatedBase("https://API.BARYA.test:443/")?.absoluteString == "https://api.barya.test")
        #expect(API.validatedBase("https://name:secret@barya.test") == nil)
        #expect(API.validatedBase("https://barya.test/?destination=other") == nil)
        #expect(API.validatedBase("http://barya.test") == nil)
    }
}
