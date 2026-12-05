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

    @MainActor func testWorkShiftsEstimatePaychequesAndFutureBills() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API to run this test.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)

        app.tabBars.buttons["Work"].tap()
        let setup = app.buttons["Set up employment"]
        if setup.waitForExistence(timeout: 3) {
            setup.tap()
            let employer = app.textFields["employer-name"]
            XCTAssertTrue(employer.waitForExistence(timeout: 5))
            employer.tap()
            employer.typeText("Synthetic Grocer")
            let rate = app.textFields["hourly-rate"]
            rate.tap()
            rate.typeText("21.75")
            app.buttons["save-employment"].tap()
        }
        XCTAssertTrue(app.buttons["Edit employment"].waitForExistence(timeout: 12), app.debugDescription)
        app.navigationBars.buttons["Add shift"].tap()
        let saveShift = app.buttons["save-shift"]
        XCTAssertTrue(saveShift.waitForExistence(timeout: 5))
        saveShift.tap()

        // A shift recorded elsewhere reaches the device through a plan-only feed page.
        var posted = false
        for _ in 0..<8 where !posted {
            var read = URLRequest(url: try XCTUnwrap(URL(string: address + "/v1/wallet")))
            read.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let wallet = try JSONDecoder().decode(PlanRecords.self, from: try await URLSession.shared.data(for: read).0)
            guard let employment = wallet.plans.employments.first else {
                try await Task.sleep(for: .seconds(1))
                continue
            }
            var remote = URLRequest(url: try XCTUnwrap(URL(string: address + "/v1/wallet/mutations")))
            remote.httpMethod = "POST"
            remote.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            remote.setValue("application/json", forHTTPHeaderField: "Content-Type")
            remote.httpBody = try JSONEncoder().encode(RemoteShifts(id: UUID(), expectedVersion: wallet.version, shifts: [
                .init(id: UUID(), employmentId: employment.id, date: day(offset: 2), start: "22:00", end: "06:00", breakMinutes: 47)
            ]))
            let (_, response) = try await URLSession.shared.data(for: remote)
            posted = (response as? HTTPURLResponse)?.statusCode == 200
            if !posted { try await Task.sleep(for: .seconds(1)) }
        }
        XCTAssertTrue(posted)
        XCTAssertTrue(scrolledTo(app, "47 min unpaid break"), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Work")

        // A bonus is added, shown as pending until it syncs, then removed.
        let bonusName = "Synthetic bonus " + UUID().uuidString.prefix(4)
        XCTAssertTrue(scrolledTo(app, "Add bonus"), app.debugDescription)
        element(app, containing: "Add bonus").tap()
        let earning = app.textFields["earning-amount"]
        XCTAssertTrue(earning.waitForExistence(timeout: 5))
        earning.tap()
        earning.typeText("250")
        let description = app.textFields["earning-description"]
        description.tap()
        description.typeText(bonusName)
        app.buttons["save-earning"].tap()
        XCTAssertTrue(scrolledTo(app, bonusName), app.debugDescription)
        let bonusRow = element(app, containing: bonusName)
        // Removal is offered once the server confirms the bonus.
        XCTAssertTrue(element(app, containing: "Pending").waitForNonExistence(timeout: 15), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Work Bonus")
        bonusRow.swipeLeft()
        app.buttons["Remove"].firstMatch.tap()
        XCTAssertTrue(element(app, containing: bonusName).waitForNonExistence(timeout: 10), app.debugDescription)

        XCTAssertTrue(scrolledTo(app, "Estimated net pay"), app.debugDescription)
        app.buttons.matching(identifier: "paycheque-row").firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Estimate, not a payroll statement"].waitForExistence(timeout: 5), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Paycheque Detail")
        XCTAssertTrue(scrolledTo(app, "Payroll rules"), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Paycheque Detail Lines")
        goBack(app)

        XCTAssertTrue(scrolledTo(app, "Edit employment", up: true), app.debugDescription)
        // A tap while the list is still decelerating only stops the scroll.
        for _ in 0..<3 where !app.textFields["employer-name"].exists {
            app.buttons["Edit employment"].firstMatch.tap()
            _ = app.textFields["employer-name"].waitForExistence(timeout: 3)
        }
        XCTAssertTrue(scrolledTo(app, "Tax claims"), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Employment Terms")
        XCTAssertTrue(scrolledTo(app, "second job"), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Employment Terms Claims")
        app.buttons["Cancel"].tap()

        app.tabBars.buttons["Chronos"].tap()
        app.buttons["Future"].tap()
        XCTAssertTrue(app.staticTexts["Projected cash balance"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["Add bill"].tap()
        let bill = app.textFields["bill-name"]
        XCTAssertTrue(bill.waitForExistence(timeout: 5))
        bill.tap()
        let billName = "Synthetic Rent " + UUID().uuidString.prefix(6)
        bill.typeText(billName)
        let amount = app.textFields["bill-amount"]
        amount.tap()
        amount.typeText("950")
        app.buttons["save-bill"].tap()
        XCTAssertTrue(scrolledTo(app, billName), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Future")
    }

    /// Form rows load lazily, so scroll until the row is on screen.
    @MainActor private func scrolledTo(_ app: XCUIApplication, _ text: String, up: Bool = false) -> Bool {
        let target = element(app, containing: text)
        for _ in 0..<8 {
            if target.waitForExistence(timeout: 2) && target.isHittable { return true }
            if up { app.swipeDown() } else { app.swipeUp() }
        }
        return target.waitForExistence(timeout: 2)
    }

    @MainActor private func goBack(_ app: XCUIApplication) {
        let back = app.navigationBars.buttons["BackButton"]
        if back.exists { back.tap() } else { app.navigationBars.buttons.element(boundBy: 0).tap() }
    }

    private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func day(offset: Int) -> String {
        let date = Calendar.current.date(byAdding: .day, value: offset, to: .now) ?? .now
        return Date.ISO8601FormatStyle(timeZone: .current).year().month().day().format(date)
    }

    @MainActor private func keepScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private struct PlanRecords: Decodable {
        struct Plans: Decodable { let employments: [Employment] }
        struct Employment: Decodable { let id: UUID }
        let version: Int
        let plans: Plans
    }
    private struct RemoteShifts: Encodable {
        struct Shift: Encodable { let id: UUID; let employmentId: UUID; let date, start, end: String; let breakMinutes: Int }
        let id: UUID
        let expectedVersion: Int
        var kind = "shift"
        let shifts: [Shift]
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
