import XCTest

final class WalletUITests: XCTestCase {
    @MainActor func testSharedWalletPostsAnOpeningBalanceAndSurvivesRelaunch() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API to run this test.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)

        app.tabBars.buttons["Wallet"].tap()
        app.buttons["wallet-add"].tap()
        app.buttons["New account"].tap()
        let accountName = "Native QA " + UUID().uuidString.prefix(8)
        let name = app.textFields["account-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(accountName)
        let amount = app.textFields["entry-amount"]
        amount.tap()
        amount.typeText("42.13")
        let save = app.buttons["save-mutation"]
        XCTAssertTrue(save.isEnabled)
        save.tap()

        // Read the shared HTTP contract independently of SwiftUI and its cached snapshot.
        var request = URLRequest(url: try XCTUnwrap(URL(string: address + "/v1/wallet")))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        var observed: AccountRecord?
        for _ in 0..<15 {
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let wallet = try JSONDecoder().decode(WalletRecords.self, from: data)
            observed = wallet.accounts.first { $0.name == accountName }
            if observed != nil { break }
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertEqual(observed?.balance, "42.13")

        let (confirmedData, confirmedResponse) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((confirmedResponse as? HTTPURLResponse)?.statusCode, 200)
        let confirmed = try JSONDecoder().decode(WalletRecords.self, from: confirmedData)
        let remoteName = "Remote QA " + UUID().uuidString.prefix(8)
        var remote = URLRequest(url: try XCTUnwrap(URL(string: address + "/v1/wallet/mutations")))
        remote.httpMethod = "POST"
        remote.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        remote.setValue("application/json", forHTTPHeaderField: "Content-Type")
        remote.httpBody = try JSONEncoder().encode(
            RemoteAccount(id: UUID(), expectedVersion: confirmed.version, name: remoteName)
        )
        let (_, remoteResponse) = try await URLSession.shared.data(for: remote)
        XCTAssertEqual((remoteResponse as? HTTPURLResponse)?.statusCode, 200)
        let remoteAccount = app.staticTexts[remoteName]
        XCTAssertTrue(remoteAccount.waitForExistence(timeout: 12), app.debugDescription)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)
        app.tabBars.buttons["Wallet"].tap()
        let account = app.staticTexts[accountName]
        if !account.exists { app.swipeUp() }
        XCTAssertTrue(account.waitForExistence(timeout: 5), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Wallet")
    }

    @MainActor func testChronosAndReadOnlyComparisons() throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API to run this test.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15))

        app.tabBars.buttons["Chronos"].tap()
        XCTAssertTrue(app.staticTexts["Historical cash balance"].waitForExistence(timeout: 5))

        app.tabBars.buttons["Multiverse"].tap()
        let name = app.textFields["scenario-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Road trip")
        let amount = app.textFields["scenario-amount"]
        amount.tap()
        amount.typeText("124.99")
        let compare = app.buttons["Compare scenarios"]
        if !compare.isHittable { app.swipeUp() }
        XCTAssertTrue(compare.isEnabled)
        compare.tap()
        let projection = app.staticTexts["Projected balances"]
        if !projection.exists { app.swipeUp() }
        XCTAssertTrue(projection.waitForExistence(timeout: 8), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Multiverse")

        app.tabBars.buttons["Wallet"].tap()
        let account = app.staticTexts["Everyday Chequing"]
        XCTAssertTrue(account.waitForExistence(timeout: 8), app.debugDescription)
        account.tap()
        let statement = app.textFields["statement-amount"]
        XCTAssertTrue(statement.waitForExistence(timeout: 5))
        statement.tap()
        statement.typeText("0.00")
        app.buttons["Compare statement"].tap()
        let mismatch = app.staticTexts["Balances differ"]
        if !mismatch.exists { app.swipeUp() }
        XCTAssertTrue(mismatch.waitForExistence(timeout: 8), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Statement Comparison")
    }

    @MainActor private func keepScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private struct WalletRecords: Decodable { let version: Int; let accounts: [AccountRecord] }
    private struct RemoteAccount: Encodable {
        let id: UUID
        let expectedVersion: Int
        let name: String
        let kind = "account"
        let accountKind = "savings"
        let currency = "CAD"
    }
    private struct AccountRecord: Decodable { let name: String; let balance: String }
}

private func XCTUnwrapOrSkip<Value>(_ value: Value?, _ reason: String) throws -> Value {
    guard let value else { throw XCTSkip(reason) }
    return value
}
