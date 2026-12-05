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

        app.tabBars.buttons["Money"].tap()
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
        app.tabBars.buttons["Money"].tap()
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

        app.tabBars.buttons["Future"].tap()
        app.buttons["History"].tap()
        XCTAssertTrue(app.staticTexts["Historical cash balance"].waitForExistence(timeout: 5))

        app.buttons["Multiverse"].tap()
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

        app.tabBars.buttons["Money"].tap()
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

        app.tabBars.buttons["Future"].tap()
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

    @MainActor func testPaychequeReviewConfirmsAndUndoesAMatch() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API to run this test.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])

        // A deposit equal to an estimated paycheque, recorded elsewhere, becomes a strong candidate.
        let review: ReviewRecords = try await request(address, "/v1/paycheques/review", token: token, body: ["anchorDate": day(offset: 0)])
        let check = try XCTUnwrap(review.paycheques.first { $0.expectedNet != "0.00" && $0.status != "reconciled" })
        let wallet: WalletRecords = try await request(address, "/v1/wallet", token: token)
        let chequing = try XCTUnwrap(wallet.accounts.first { $0.name == "Everyday Chequing" })
        let _: WalletRecords = try await request(address, "/v1/wallet/mutations", token: token, body: [
            "id": UUID().uuidString, "expectedVersion": wallet.version, "kind": "income", "description": "Riverside Grocery payroll",
            "amount": check.expectedNet, "date": check.payDate, "accountId": chequing.id.uuidString
        ])

        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)
        app.tabBars.buttons["Work"].tap()
        XCTAssertTrue(scrolledTo(app, "Review paycheques"), app.debugDescription)
        app.buttons["Review paycheques"].tap()

        let confirm = app.buttons.matching(identifier: "confirm-match").firstMatch
        XCTAssertTrue(scrolledTo(app, confirm), app.debugDescription)
        XCTAssertTrue(element(app, containing: "Strong match").exists, app.debugDescription)
        keepScreenshot(of: app, named: "Barya Paycheque Review")
        confirm.tap()
        XCTAssertTrue(element(app, containing: "Undo match").waitForExistence(timeout: 15), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Paycheque Reconciled")

        let plans: LinkRecords = try await request(address, "/v1/wallet", token: token)
        XCTAssertEqual(plans.plans.links.filter { $0.decision == "matched" }.count, 1)

        element(app, containing: "Undo match").tap()
        XCTAssertTrue(scrolledTo(app, confirm), app.debugDescription)
        let after: LinkRecords = try await request(address, "/v1/wallet", token: token)
        XCTAssertTrue(after.plans.links.isEmpty)
    }

    /// The simulator's calendar permission cannot be granted reliably from a test, so the app reads synthetic events.
    @MainActor func testCalendarImportPreviewsThenQueuesShifts() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API to run this test.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launchEnvironment["BARYA_FAKE_CALENDAR"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)
        app.tabBars.buttons["Work"].tap()
        XCTAssertTrue(scrolledTo(app, "Import from Calendar"), app.debugDescription)
        app.buttons["Import from Calendar"].tap()

        let calendar = app.switches["calendar-Synthetic Dayforce"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 5), app.debugDescription)
        if calendar.value as? String != "1" { calendar.switches.firstMatch.exists ? calendar.switches.firstMatch.tap() : calendar.tap() }
        XCTAssertEqual(calendar.value as? String, "1")
        let preview = app.buttons["preview-calendar"]
        XCTAssertTrue(scrolledTo(app, preview), app.debugDescription)
        preview.tap()
        XCTAssertTrue(scrolledTo(app, "another recorded or imported shift"), app.debugDescription)
        XCTAssertTrue(element(app, containing: "all-day event was skipped").exists, app.debugDescription)
        keepScreenshot(of: app, named: "Barya Calendar Preview")
        XCTAssertTrue(scrolledTo(app, "Overlaps"), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Calendar Preview Rows")

        let importButton = app.buttons["import-calendar"]
        XCTAssertTrue(scrolledTo(app, importButton, up: true), app.debugDescription)
        importButton.tap()
        XCTAssertTrue(element(app, containing: "shifts saved").waitForExistence(timeout: 5), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Calendar Imported")

        var imported = 0
        for _ in 0..<15 where imported < 3 {
            let wallet: ShiftRecords = try await request(address, "/v1/wallet", token: token)
            imported = wallet.plans.shifts.filter { $0.source == "calendar" }.count
            if imported < 3 { try await Task.sleep(for: .seconds(1)) }
        }
        XCTAssertEqual(imported, 3)

        // Previewing again finds nothing new: the stable identity makes re-import an upsert.
        XCTAssertTrue(scrolledTo(app, preview, up: true), app.debugDescription)
        preview.tap()
        XCTAssertTrue(scrolledTo(app, "Nothing to import"), app.debugDescription)
    }

    /// A synthetic PDF arrives through the App Group inbox, as the Share Extension delivers it, and opens the review.
    @MainActor func testSharedStatementIsReadOnDeviceReviewedAndQueued() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API to run this test.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "synthetic-statement", withExtension: "pdf", subdirectory: "Fixtures"))
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launchEnvironment["BARYA_SHARED_STATEMENT"] = fixture.path
        app.launch()
        XCTAssertTrue(element(app, containing: "The document stays on this iPhone").waitForExistence(timeout: 20), app.debugDescription)
        let net = app.textFields["statement-net"]
        XCTAssertTrue(scrolledTo(app, net), app.debugDescription)
        XCTAssertEqual(net.value as? String, "825.73")
        XCTAssertTrue(element(app, containing: "Net Pay 825.73 16,514.60").exists, app.debugDescription)
        keepScreenshot(of: app, named: "Barya Statement Review")
        let save = app.buttons["save-statement"]
        XCTAssertTrue(scrolledTo(app, save), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Statement Review Checks")
        save.tap()
        XCTAssertTrue(element(app, containing: "Statement queued").waitForExistence(timeout: 5), app.debugDescription)

        var statements: [StatementRecords.Statement] = []
        for _ in 0..<15 where statements.isEmpty {
            let wallet: StatementRecords = try await request(address, "/v1/wallet", token: token)
            statements = wallet.plans.statements
            if statements.isEmpty { try await Task.sleep(for: .seconds(1)) }
        }
        let statement = try XCTUnwrap(statements.first)
        XCTAssertEqual(statement.net, "825.73")
        XCTAssertEqual(statement.gross, "1000.00")
        XCTAssertEqual(statement.source, "pdf")
        XCTAssertEqual(statement.documentHash?.count, 64)
    }

    @MainActor func testHomeShowsTodayBriefAndCostInTime() throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API to run this test.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(scrolledTo(app, "Lowest projected cash"), app.debugDescription)
        XCTAssertTrue(element(app, containing: "Next paycheque").exists && element(app, containing: "Bills in 14 days").exists)
        keepScreenshot(of: app, named: "Barya Today Brief")
        let price = app.textFields["cost-price"]
        XCTAssertTrue(scrolledTo(app, price), app.debugDescription)
        price.tap()
        price.typeText("249.99")
        XCTAssertTrue(app.staticTexts.matching(identifier: "cost-result").firstMatch.waitForExistence(timeout: 3)
                      || element(app, containing: "of work").waitForExistence(timeout: 3), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Cost In Time")
    }

    /// A session timed on the device ends with a confirmed shift draft that reaches the API through the queue.
    @MainActor func testWorkSessionPausesResumesAndEndsWithAConfirmedShiftDraft() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API to run this test.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launchEnvironment["BARYA_RESET_LIVE"] = "1"
        // The session starts 95 minutes ago so ending it has worked time to record.
        app.launchEnvironment["BARYA_SESSION_BACKDATE_MINUTES"] = "95"
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)
        app.tabBars.buttons["Work"].tap()
        let start = app.buttons["start-session"]
        XCTAssertTrue(scrolledTo(app, start), app.debugDescription)
        start.tap()
        let confirm = app.buttons["confirm-start-session"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        confirm.tap()
        let startedAt = Date.now.addingTimeInterval(-95 * 60)

        let pause = app.buttons["pause-session"]
        XCTAssertTrue(scrolledTo(app, pause), app.debugDescription)
        XCTAssertTrue(element(app, containing: "est. gross").exists, app.debugDescription)
        keepScreenshot(of: app, named: "Barya Work Session")
        pause.tap()
        let resume = app.buttons["resume-session"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Work Session Break")
        resume.tap()
        let end = app.buttons["end-session"]
        XCTAssertTrue(end.waitForExistence(timeout: 5), app.debugDescription)
        end.tap()

        // Nothing is recorded until the person confirms the draft.
        let record = app.buttons["Record shift draft"].firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 5), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Work Session Confirm")
        record.tap()
        XCTAssertTrue(app.buttons["start-session"].waitForExistence(timeout: 10), app.debugDescription)

        var zone = Calendar(identifier: .gregorian)
        zone.timeZone = TimeZone(identifier: "America/Edmonton")!
        let day = String(format: "%04d-%02d-%02d", zone.component(.year, from: startedAt), zone.component(.month, from: startedAt),
                         zone.component(.day, from: startedAt))
        var recorded: SessionShiftRecords.Shift?
        for _ in 0..<15 where recorded == nil {
            let wallet: SessionShiftRecords = try await request(address, "/v1/wallet", token: token)
            recorded = wallet.plans.shifts.first { shift in
                guard shift.source == "manual", shift.date == day else { return false }
                let parts = shift.start.split(separator: ":").compactMap { Int($0) }
                let minutes = parts[0] * 60 + parts[1]
                let expected = zone.component(.hour, from: startedAt) * 60 + zone.component(.minute, from: startedAt)
                return abs(minutes - expected) <= 2
            }
            if recorded == nil { try await Task.sleep(for: .seconds(1)) }
        }
        XCTAssertNotNil(recorded, "The confirmed shift draft did not reach the API.")
        XCTAssertEqual(recorded?.breakMinutes, 0)
    }

    /// Hiding amounts changes what the Lock Screen shows, and the setting persists across launches.
    @MainActor func testPrivacySettingHidesAmountsOnTheLockScreen() throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API to run this test.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launchEnvironment["BARYA_RESET_LIVE"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["Settings"].tap()
        let toggle = app.switches["hide-amounts"]
        XCTAssertTrue(scrolledTo(app, toggle), app.debugDescription)
        let preview = app.descendants(matching: .any)["lock-screen-preview"]
        XCTAssertTrue(scrolledTo(app, preview), app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertTrue(preview.label.contains("est. gross"), preview.label)
        flip(toggle)
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertFalse(preview.label.contains("est. gross"), preview.label)
        XCTAssertTrue(element(app, containing: "time and progress only").exists, app.debugDescription)
        keepScreenshot(of: app, named: "Barya Privacy Setting")

        goBack(app)
        app.tabBars.buttons["Work"].tap()
        let start = app.buttons["start-session"]
        XCTAssertTrue(scrolledTo(app, start), app.debugDescription)
        start.tap()
        app.buttons["confirm-start-session"].tap()
        XCTAssertTrue(scrolledTo(app, "Lock Screen shows time and progress only"), app.debugDescription)
        XCTAssertFalse(element(app, containing: "Lock Screen shows time, progress and est. gross").exists, app.debugDescription)
        // A session under a minute has nothing to record, so it ends without a draft.
        app.buttons["end-session"].tap()
        XCTAssertTrue(app.buttons["start-session"].waitForExistence(timeout: 5), app.debugDescription)

        app.terminate()
        app.launchEnvironment["BARYA_RESET_LIVE"] = nil
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["Settings"].tap()
        XCTAssertTrue(scrolledTo(app, toggle), app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "1")
        flip(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
    }

    /// Captures the system's Live Activity presentations on the simulator. Runs only when BARYA_CAPTURE_LIVE is set.
    @MainActor func testCaptureLiveActivityPresentations() throws {
        let env = ProcessInfo.processInfo.environment
        _ = try XCTUnwrapOrSkip(env["BARYA_CAPTURE_LIVE"], "Set BARYA_CAPTURE_LIVE to capture Live Activity screenshots.")
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API to run this test.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launchEnvironment["BARYA_RESET_LIVE"] = "1"
        app.launchEnvironment["BARYA_SESSION_BACKDATE_MINUTES"] = "175"
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)
        app.tabBars.buttons["Work"].tap()
        let start = app.buttons["start-session"]
        XCTAssertTrue(scrolledTo(app, start), app.debugDescription)
        start.tap()
        app.buttons["confirm-start-session"].tap()
        XCTAssertTrue(app.buttons["end-session"].waitForExistence(timeout: 5), app.debugDescription)
        XCUIDevice.shared.press(.home)
        sleep(3)
        keepScreenshot(of: XCUIScreen.main, named: "Barya Live Dynamic Island")
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(2)
        keepScreenshot(of: XCUIScreen.main, named: "Barya Live Lock Screen")
        // Wake and unlock (the simulator has no passcode) so later runs do not start on a locked device.
        XCUIDevice.shared.press(.home)
        XCUIApplication(bundleIdentifier: "com.apple.springboard").swipeUp()
        app.activate()
        let end = app.buttons["end-session"]
        if scrolledTo(app, end) { end.tap() }
        let skip = app.buttons["End without recording"].firstMatch
        if skip.waitForExistence(timeout: 3) { skip.tap() }
    }

    @MainActor private func keepScreenshot(of screen: XCUIScreen, named name: String) {
        let attachment = XCTAttachment(screenshot: screen.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func flip(_ toggle: XCUIElement) {
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
    }

    private func request<Result: Decodable>(_ address: String, _ path: String, token: String, body: [String: Any]? = nil) async throws -> Result {
        var request = URLRequest(url: try XCTUnwrap(URL(string: address + path)))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, String(decoding: data, as: UTF8.self))
        return try JSONDecoder().decode(Result.self, from: data)
    }

    @MainActor private func scrolledTo(_ app: XCUIApplication, _ target: XCUIElement, up: Bool = false) -> Bool {
        for _ in 0..<8 {
            if target.waitForExistence(timeout: 2) && target.isHittable { return true }
            if up { app.swipeDown() } else { app.swipeUp() }
        }
        return target.waitForExistence(timeout: 2)
    }

    /// Form rows load lazily, so scroll until the row is on screen.
    @MainActor private func scrolledTo(_ app: XCUIApplication, _ text: String, up: Bool = false) -> Bool {
        // The same text can appear in several places (a change summary and its list row); any visible one counts.
        let matches = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
        for _ in 0..<14 {
            if matches.firstMatch.waitForExistence(timeout: 2) && matches.allElementsBoundByIndex.contains(where: \.isHittable) { return true }
            if up { app.swipeDown() } else { app.swipeUp() }
        }
        return matches.firstMatch.waitForExistence(timeout: 2)
    }

    @MainActor private func goBack(_ app: XCUIApplication) {
        let back = app.navigationBars.buttons["BackButton"]
        if back.exists { back.tap() } else { app.navigationBars.buttons.element(boundBy: 0).tap() }
    }

    @MainActor private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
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
    private struct StatementRecords: Decodable {
        struct Plans: Decodable { let statements: [Statement] }
        struct Statement: Decodable { let gross, net, source: String; let documentHash: String? }
        let plans: Plans
    }
    private struct SessionShiftRecords: Decodable {
        struct Plans: Decodable { let shifts: [Shift] }
        struct Shift: Decodable { let source, date, start, end: String; let breakMinutes: Int }
        let plans: Plans
    }
    private struct ShiftRecords: Decodable {
        struct Plans: Decodable { let shifts: [Shift] }
        struct Shift: Decodable { let source: String }
        let plans: Plans
    }
    private struct ReviewRecords: Decodable {
        struct Item: Decodable { let payDate, expectedNet, status: String }
        let paycheques: [Item]
    }
    private struct LinkRecords: Decodable {
        struct Plans: Decodable { let links: [Link] }
        struct Link: Decodable { let decision: String }
        let plans: Plans
    }
    private struct RemoteAccount: Encodable {
        let id: UUID
        let expectedVersion: Int
        let name: String
        let kind = "account"
        let accountKind = "savings"
        let currency = "CAD"
    }
    private struct AccountRecord: Decodable { let id: UUID; let name: String; let balance: String }
}

private func XCTUnwrapOrSkip<Value>(_ value: Value?, _ reason: String) throws -> Value {
    guard let value else { throw XCTSkip(reason) }
    return value
}
