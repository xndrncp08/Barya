import CryptoKit
import XCTest

final class WalletUITests: XCTestCase {
    @MainActor func testReplay() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let initial: WalletRecords = try await request(address, "/v1/wallet", token: token)
        let cash = try XCTUnwrap(initial.accounts.first { $0.name == "Everyday Chequing" })
        let updated: WalletRecords = try await request(address, "/v1/wallet/mutations", token: token, body: [
            "id": UUID().uuidString, "kind": "expense", "expectedVersion": initial.version, "accountId": cash.id.uuidString,
            "amount": "81.43", "description": "Repair", "date": day(offset: 0)
        ])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 20))
        openTab(app, "Future")
        app.buttons["All tools"].tap()
        app.buttons["Replay"].tap()
        let latest = app.buttons["event-\(updated.version)"]
        XCTAssertTrue(latest.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(latest.isSelected)
        XCTAssertTrue(element(app, containing: "81.43").exists)
        keepScreenshot(of: app, named: "Replay")
        app.buttons["Previous revision"].tap()
        XCTAssertTrue(app.buttons["event-\(updated.version - 1)"].isSelected)
        app.buttons["Next revision"].tap()
        XCTAssertTrue(latest.isSelected)
        app.buttons["Spending · 30d"].tap()
        XCTAssertTrue(app.buttons["Spending · 30d"].isSelected)
        app.buttons["Play"].tap()
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 4))
        pause.tap()
        XCTAssertFalse(latest.isSelected)
        XCTAssertTrue(app.buttons["Play"].exists)
        app.buttons["Older"].tap()
        let older = app.buttons["event-\(updated.version - 8)"]
        XCTAssertTrue(older.waitForExistence(timeout: 15))
        XCTAssertTrue(older.isSelected)
        let after: WalletRecords = try await request(address, "/v1/wallet", token: token)
        XCTAssertEqual(after.version, updated.version)
    }

    @MainActor func testPulse() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let initial: WalletRecords = try await request(address, "/v1/wallet", token: token)
        let cash = try XCTUnwrap(initial.accounts.first { $0.name == "Everyday Chequing" })
        let updated: WalletRecords = try await request(address, "/v1/wallet/mutations", token: token, body: [
            "id": UUID().uuidString, "kind": "expense", "expectedVersion": initial.version, "accountId": cash.id.uuidString,
            "amount": "81.43", "description": "Repair", "date": day(offset: 0)
        ])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 20))
        openTab(app, "Future")
        app.buttons["Pulse"].tap()
        let liquidity = app.buttons["Liquidity"]
        XCTAssertTrue(liquidity.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(liquidity.isSelected)
        XCTAssertTrue(element(app, containing: "81.43").exists)
        let runway = app.buttons["Cash runway"]
        runway.tap()
        XCTAssertTrue(runway.isSelected)
        let method = app.buttons["How it’s measured"]
        XCTAssertTrue(scrolledTo(app, method), app.debugDescription)
        method.tap()
        XCTAssertTrue(element(app, containing: "daily cost").waitForExistence(timeout: 5))
        liquidity.tap()
        XCTAssertTrue(element(app, containing: "81.43").waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "Pulse")
        let explain = app.buttons["Explain v\(updated.version) in Black Box"]
        XCTAssertTrue(scrolledTo(app, explain))
        explain.tap()
        let event = app.buttons["revision-\(updated.version)"]
        XCTAssertTrue(event.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(event.isSelected)
        let after: WalletRecords = try await request(address, "/v1/wallet", token: token)
        XCTAssertEqual(after.version, updated.version)
    }

    @MainActor func testBlackBox() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let initial: WalletRecords = try await request(address, "/v1/wallet", token: token)
        let cash = try XCTUnwrap(initial.accounts.first { $0.name == "Everyday Chequing" })
        let before: WalletRecords = try await request(address, "/v1/wallet/mutations", token: token, body: [
            "id": UUID().uuidString, "kind": "expense", "expectedVersion": initial.version, "accountId": cash.id.uuidString,
            "amount": "123.45", "description": "Bicycle repair", "date": day(offset: 0)
        ])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 20))
        openTab(app, "Future")
        app.buttons["All tools"].tap()
        app.buttons["Black Box"].tap()
        let current = app.buttons["revision-\(before.version)"]
        XCTAssertTrue(current.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(current.isSelected)
        XCTAssertTrue(element(app, containing: "123.45").exists)
        let previous = app.buttons["revision-\(initial.version)"]
        previous.tap()
        XCTAssertTrue(previous.isSelected)
        current.tap()
        XCTAssertTrue(current.isSelected)
        XCTAssertTrue(element(app, containing: "Accounts → Forecast").waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "Black Box")
        app.buttons["Earlier revisions"].tap()
        XCTAssertTrue(app.buttons["revision-\(before.version - 8)"].waitForExistence(timeout: 12))
        app.buttons["Latest"].tap()
        XCTAssertTrue(current.waitForExistence(timeout: 12))
        let after: WalletRecords = try await request(address, "/v1/wallet", token: token)
        XCTAssertEqual(after.version, before.version)
    }

    @MainActor func testFlightPlan() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let wallet: WalletRecords = try await request(address, "/v1/wallet", token: token)
        let goalID = UUID()
        let goal: [String: Any] = [
            "id": goalID.uuidString, "name": "Trip reserve", "target": "100.00", "startDate": day(offset: 0),
            "deadline": day(offset: 7), "priority": 1, "strategy": "weekly", "amount": "50.00"
        ]
        let saved: WalletRecords = try await request(address, "/v1/wallet/mutations", token: token, body: [
            "id": UUID().uuidString, "expectedVersion": wallet.version, "kind": "goal", "goal": goal
        ])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15))
        openTab(app, "Future")
        app.buttons["All tools"].tap()
        app.buttons["Flight Plan"].tap()
        let goals = app.segmentedControls.buttons["Goals"]
        XCTAssertTrue(goals.waitForExistence(timeout: 12), app.debugDescription)
        goals.tap()
        XCTAssertTrue(element(app, containing: "Deadline gap").waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "Flight Plan")
        let explore = app.buttons["Explore"]
        XCTAssertTrue(scrolledTo(app, explore))
        explore.tap()
        app.buttons["Trace in Gravity"].tap()
        let linked = app.buttons.matching(NSPredicate(format: "label == 'Goals' AND selected == YES")).firstMatch
        XCTAssertTrue(linked.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'Trip reserve'")).firstMatch.tap()
        XCTAssertTrue(element(app, containing: "Deadline gap").waitForExistence(timeout: 5))
        // Keep the review button below the pinned Future tabs on the unfiltered timeline.
        let review = app.buttons["Review deadline"]
        if !review.isHittable {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.76))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -235)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(review.isHittable)
        review.tap()
        app.alerts.buttons["Cancel"].tap()
        let unchanged: WalletRecords = try await request(address, "/v1/wallet", token: token)
        XCTAssertEqual(unchanged.version, saved.version)
        review.tap()
        app.alerts.buttons["Confirm deadline"].tap()
        XCTAssertTrue(element(app, containing: "Projected by").waitForExistence(timeout: 12), app.debugDescription)
        struct Snapshot: Decodable {
            struct Plans: Decodable { let goals: [Goal] }
            struct Goal: Decodable { let id: UUID; let deadline: String }
            let plans: Plans
            let version: Int
        }
        let updated: Snapshot = try await request(address, "/v1/wallet", token: token)
        XCTAssertEqual(updated.version, saved.version + 1)
        XCTAssertEqual(updated.plans.goals.first { $0.id == goalID }?.deadline, day(offset: 14))
    }

    @MainActor func testGravityPreview() throws {
        let env = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API.")
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15))
        openTab(app, "Future")
        app.buttons["All tools"].tap()
        app.buttons["Gravity"].tap()
        let expenses = app.buttons["Expenses"].firstMatch
        XCTAssertTrue(expenses.waitForExistence(timeout: 12), app.debugDescription)
        keepScreenshot(of: app, named: "Gravity")
        expenses.tap()
        XCTAssertTrue(expenses.isSelected)
        app.buttons["Zoom in"].tap()
        app.buttons["Reset zoom 150%"].tap()
        app.buttons["Gravity comparison"].tap()
        app.buttons["Purchase tomorrow"].tap()
        let amount = app.textFields["Amount (CAD)"]
        amount.tap()
        amount.typeText("123.45")
        app.buttons["Compare"].tap()
        let change = app.staticTexts.containing(NSPredicate(format: "label CONTAINS '123.45 vs current plan'")).firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["List"].tap()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'From Forecast'")).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor func testSavingsGoalsRoundTrip() throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15))
        openTab(app, "Future")
        app.buttons["Goals"].tap()
        if let shared = env["BARYA_GOALS_SHARED"] {
            XCTAssertTrue(app.staticTexts["\(shared) updated"].waitForExistence(timeout: 15), app.debugDescription)
        }
        app.buttons["New goal"].tap()
        let name = app.textFields["Goal name"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap()
        name.typeText("Simulator reserve")
        let target = app.textFields["Target (CAD)"]
        target.tap()
        target.typeText("200")
        let weekly = app.textFields["Weekly contribution (CAD)"]
        weekly.tap()
        weekly.typeText("50")
        let save = app.buttons["Save goal"]
        if !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.staticTexts["Simulator reserve"].waitForExistence(timeout: 15), app.debugDescription)
        let projected = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "needed each week")).firstMatch
        if !projected.isHittable { app.swipeUp() }
        XCTAssertTrue(projected.waitForExistence(timeout: 15), app.debugDescription)
        keepScreenshot(of: app, named: "Savings goals")
    }

    @MainActor func testSharedWalletPostsAnOpeningBalanceAndSurvivesRelaunch() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an isolated synthetic API to run this test.")
        let token = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = token
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)

        openTab(app, "Money")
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
        // Cards outside the horizontal viewport are lazy. Traverse them before checking sync.
        func revealAccount(_ name: String) -> XCUIElement {
            let cards = app.scrollViews["account-carousel"]
            let label = cards.staticTexts[name]
            for _ in 0...confirmed.accounts.count where !label.exists {
                cards.swipeLeft()
            }
            return label
        }
        XCTAssertTrue(revealAccount(remoteName).waitForExistence(timeout: 12), app.debugDescription)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 15), app.debugDescription)
        openTab(app, "Money")
        XCTAssertTrue(revealAccount(accountName).waitForExistence(timeout: 5), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Wallet")
    }

    @MainActor func testSavedScenarioRoundTrip() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["BARYA_PAIR_MODE"] == "scenarios", "Run the paired browser and simulator scenario test.")
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = try XCTUnwrap(env["BARYA_TEST_API_URL"])
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 20))
        openTab(app, "Future")
        app.buttons["All tools"].tap()
        app.buttons["Multiverse"].tap()
        app.buttons["New scenario"].tap()
        app.textFields["Scenario name"].tap()
        app.textFields["Scenario name"].typeText("Native scenario")
        app.buttons["Add change"].tap()
        app.textFields["Description"].tap()
        app.textFields["Description"].typeText("Native purchase")
        app.textFields["Amount"].tap()
        app.textFields["Amount"].typeText("18.42")
        app.buttons["Apply change"].tap()
        app.buttons["Save"].tap()

        let remote = app.buttons["Compare Browser revision"]
        XCTAssertTrue(remote.waitForExistence(timeout: 45), app.debugDescription)
        remote.tap()
        let comparison = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Estimated ·'")).firstMatch
        for _ in 0..<3 where !comparison.exists { app.swipeUp() }
        XCTAssertTrue(comparison.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<3 where !remote.isHittable { app.swipeDown() }
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Browser revision'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Transit pass"].exists || app.buttons.containing(NSPredicate(format: "label CONTAINS 'Transit pass'")).firstMatch.exists)
        app.buttons["Duplicate scenario"].tap()
        let copy = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Copy of Browser revision'")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        copy.tap()
        app.buttons["Archive scenario"].tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 5))
        app.switches["Show archived"].coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(copy.waitForExistence(timeout: 5))

        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Browser revision'")).firstMatch.tap()
        app.buttons["Fork scenario"].tap()
        app.alerts["Fork scenario"].buttons["Create fork"].tap()
        let fork = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Fork of Browser revision' AND label CONTAINS '1 change'")).firstMatch
        XCTAssertTrue(fork.waitForExistence(timeout: 30), app.debugDescription)
        fork.tap()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Transit pass'")).firstMatch.exists)
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Native purchase'")).firstMatch.exists)
    }

    @MainActor func testDecisionLabRoundTrip() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["BARYA_PAIR_MODE"] == "decisions", "Run the paired browser and simulator decision test.")
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = try XCTUnwrap(env["BARYA_TEST_API_URL"])
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 20))
        openTab(app, "Future")
        app.buttons["All tools"].tap()
        app.buttons["Decisions"].tap()
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Finance or pay cash'")).firstMatch.tap()
        for (field, value) in [("Price (CAD)", "18000.00"), ("Down payment (CAD)", "2000.00"), ("Insurance, fuel and upkeep per month (CAD)", "180.00")] {
            app.textFields[field].tap()
            app.textFields[field].typeText(value)
        }
        // Short drags: the list is lazy, so a full swipe can carry the Finance section out of the hierarchy.
        let save = app.buttons["Save Finance"]
        XCTAssertTrue(app.staticTexts["Finance"].waitForExistence(timeout: 30), app.debugDescription)
        for _ in 0..<20 where !(save.exists && save.isHittable) {
            // The row margin, because a drag on the chart scrubs it instead of scrolling.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.6))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.35)))
        }
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'In a year'")).firstMatch.exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'debt'")).firstMatch.exists)
        save.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'Save Finance' AND label == 'Saved as scenario'")).firstMatch.waitForExistence(timeout: 30), app.debugDescription)
        let lab = XCTAttachment(screenshot: app.screenshot())
        lab.name = "decision-lab-finance"
        lab.lifetime = .keepAlways
        add(lab)

        app.buttons["All tools"].tap()
        app.buttons["Multiverse"].tap()
        XCTAssertTrue(app.buttons["Compare Finance"].waitForExistence(timeout: 30), app.debugDescription)
        let browser = app.buttons["Compare Pay cash"]
        XCTAssertTrue(browser.waitForExistence(timeout: 120), app.debugDescription)
        browser.tap()
        let comparison = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Estimated ·'")).firstMatch
        for _ in 0..<3 where !comparison.exists { app.swipeUp() }
        XCTAssertTrue(comparison.waitForExistence(timeout: 10), app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "decision-lab-round-trip"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testInboxRoundTrip() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["BARYA_PAIR_MODE"] == "inbox", "Run the paired browser and simulator inbox test.")
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = try XCTUnwrap(env["BARYA_TEST_API_URL"])
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 20))
        let row = app.buttons["inbox-row"]
        XCTAssertTrue(row.waitForExistence(timeout: 20), app.debugDescription)
        let reviewing = NSPredicate(format: "label CONTAINS 'to review'")
        expectation(for: reviewing, evaluatedWith: row)
        waitForExpectations(timeout: 30)
        row.tap()

        // The list is lazy: drag in short steps from the row margin until an element is on screen.
        func reveal(_ element: XCUIElement, attempts: Int = 20, up: Bool = false) {
            for _ in 0..<attempts where !(element.waitForExistence(timeout: 1) && element.isHittable) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: up ? 0.4 : 0.7))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: up ? 0.7 : 0.4)))
            }
        }
        let finding = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Pair fixture'")).firstMatch
        reveal(finding)
        finding.tap()
        XCTAssertTrue(app.staticTexts["Why it matters"].waitForExistence(timeout: 5), app.debugDescription)
        let evidence = app.staticTexts["Evidence"]
        reveal(evidence, attempts: 6)
        XCTAssertTrue(evidence.exists, app.debugDescription)
        reveal(finding, attempts: 6, up: true)
        finding.tap()
        XCTAssertTrue(evidence.waitForNonExistence(timeout: 5))
        finding.swipeLeft()
        app.buttons["Dismiss"].tap()
        // The browser snoozes the other overdue paycheque as soon as it sees the dismissal, so (1) may already read (2).
        let closed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Dismissed and snoozed ('")).firstMatch
        reveal(closed, attempts: 25)
        XCTAssertTrue(closed.waitForExistence(timeout: 30), app.debugDescription)
        let both = app.buttons["Dismissed and snoozed (2)"]
        XCTAssertTrue(both.waitForExistence(timeout: 150), app.debugDescription)
        reveal(both, attempts: 5)
        both.tap()
        let reopen = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reopen'")).firstMatch
        if !reopen.waitForExistence(timeout: 3) { both.tap() }
        let snoozed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Snoozed until'")).firstMatch
        reveal(snoozed, attempts: 6)
        XCTAssertTrue(snoozed.exists, app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "inbox-round-trip"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testAutopilotRoundTrip() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["BARYA_PAIR_MODE"] == "autopilot", "Run the paired browser and simulator Autopilot test.")
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = try XCTUnwrap(env["BARYA_TEST_API_URL"])
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 20))
        openTab(app, "Money")
        app.navigationBars.buttons["Autopilot"].tap()
        let newRule = app.navigationBars.buttons["New rule"]
        XCTAssertTrue(newRule.waitForExistence(timeout: 20), app.debugDescription)
        newRule.tap()

        app.textFields["Rule name"].tap()
        app.textFields["Rule name"].typeText("Pair savings")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Trigger'")).firstMatch.tap()
        app.buttons["A transaction is recorded"].tap()
        app.switches["Include events already in my ledger"].coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        app.buttons["Add condition"].tap()
        app.textFields["Value"].tap()
        app.textFields["Value"].typeText("Pair bonus")
        let envelope = app.textFields["Envelope"]
        for _ in 0..<3 where !envelope.isHittable { app.swipeUp() }
        envelope.tap()
        envelope.typeText("Savings")
        app.buttons["Save rule"].tap()

        let preview = app.buttons["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 30), app.debugDescription)
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: preview)
        waitForExpectations(timeout: 30)
        preview.tap()
        XCTAssertTrue(app.staticTexts["If you enable this rule, it runs 1 time now:"].waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Savings: ' AND label CONTAINS '123.46'")).firstMatch.exists, app.debugDescription)
        app.buttons["Enable and run"].tap()
        XCTAssertTrue(app.staticTexts["Autopilot ran 1 time at ledger version"].exists
                      || app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Autopilot ran 1 time'")).firstMatch.waitForExistence(timeout: 30), app.debugDescription)

        // The browser checks the allocation, reruns Autopilot, then renames the rule and turns it off.
        let renamed = app.staticTexts["Pair savings web"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 180), app.debugDescription)
        XCTAssertTrue(app.buttons["Preview"].waitForExistence(timeout: 30), app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "autopilot-round-trip"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testPromotionRoundTrip() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["BARYA_PAIR_MODE"] == "promotion", "Run the paired browser and simulator promotion test.")
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = try XCTUnwrap(env["BARYA_TEST_API_URL"])
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 20))
        openTab(app, "Future")
        app.buttons["All tools"].tap()
        app.buttons["Multiverse"].tap()

        func openPromotion(_ name: String) {
            let row = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 30), app.debugDescription)
            row.tap()
            let promote = app.buttons["Promote to plan"]
            // The editor sheet's own list, not the Multiverse list behind it.
            let form = app.collectionViews.containing(NSPredicate(format: "label == 'Add change'")).firstMatch
            for _ in 0..<6 where !(promote.waitForExistence(timeout: 1) && promote.isHittable) { form.swipeUp() }
            promote.tap()
        }
        let already = app.staticTexts["Already in your plan"]

        openPromotion("Pair promotion,")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Gym'")).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Tutoring'")).firstMatch.exists)
        let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Confirm and create 2 records'")).firstMatch
        XCTAssertTrue(confirm.isEnabled, app.debugDescription)
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))

        // Promoting the same scenario again finds every record already planned.
        openPromotion("Pair promotion,")
        XCTAssertTrue(already.waitForExistence(timeout: 60), app.debugDescription)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Confirm and create 0 records'")).firstMatch.isEnabled)
        app.navigationBars["Promote to plan"].buttons["Cancel"].tap()
        app.navigationBars["Edit scenario"].buttons["Cancel"].tap()

        // The browser promoted this one; iOS sees its bill as already planned.
        openPromotion("Pair web promotion,")
        XCTAssertTrue(already.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Streaming'")).firstMatch.exists, app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "promotion-round-trip"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Runs against an API in `BARYA_LOCAL_AUTH=supabase` mode with Mailpit; a fresh API port avoids a cached session.
    @MainActor func testAccountCreationConfirmationAndSignIn() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an API in Supabase mode.")
        let mailpit = try XCTUnwrapOrSkip(env["BARYA_TEST_MAILPIT"], "Provide the local Mailpit address.")
        let email = "ios-\(Int(Date().timeIntervalSince1970))@barya.test"
        var password = "Orbit-check-2026"
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launch()
        XCTAssertTrue(app.buttons["Create an account"].waitForExistence(timeout: 10))
        let signinShot = XCTAttachment(screenshot: app.screenshot())
        signinShot.name = "auth-signin"
        signinShot.lifetime = .keepAlways
        add(signinShot)
        app.buttons["Create an account"].tap()
        XCTAssertTrue(app.staticTexts["Create your account"].waitForExistence(timeout: 5))
        let emailField = app.textFields["Email"]
        emailField.tap()
        emailField.typeText(email)
        app.buttons["Create account"].tap()
        XCTAssertTrue(app.staticTexts["Enter a password."].waitForExistence(timeout: 5), app.debugDescription)

        // iOS offers a strong password for a new-password field; accept it as a person would and read it back.
        app.secureTextFields["Password"].tap()
        let fill = app.buttons["Fill Strong Password"]
        if fill.waitForExistence(timeout: 6) {
            fill.tap()
            app.buttons["Show password"].tap()
            password = try XCTUnwrap(app.textFields["Password"].value as? String)
        } else {
            app.secureTextFields["Password"].typeText(password)
        }
        XCTAssertTrue(app.staticTexts["At least 15 characters, done"].exists && app.staticTexts["No repeated or sequential runs, done"].exists, app.debugDescription)
        let confirm = app.secureTextFields["Confirm password"]
        if (confirm.value as? String)?.contains("•") != true {
            confirm.tap()
            confirm.typeText(password)
        }
        let createShot = XCTAttachment(screenshot: app.screenshot())
        createShot.name = "auth-create"
        createShot.lifetime = .keepAlways
        add(createShot)
        app.buttons["Create account"].tap()
        XCTAssertTrue(app.staticTexts["Check your email"].waitForExistence(timeout: 15), app.debugDescription)
        let sentShot = XCTAttachment(screenshot: app.screenshot())
        sentShot.name = "auth-sent"
        sentShot.lifetime = .keepAlways
        add(sentShot)

        // Signing in before confirming asks for confirmation; a wrong password stays generic.
        app.buttons["Back to sign in"].tap()
        func signIn(_ secret: String) {
            let field = app.textFields["Email"]
            field.tap()
            if (field.value as? String)?.contains("@") != true { field.typeText(email) }
            app.secureTextFields["Password"].tap()
            app.secureTextFields["Password"].typeText(secret)
            app.buttons["Sign in"].tap()
        }
        signIn("Wrong-password-1")
        XCTAssertTrue(app.staticTexts["The email or password is not correct."].waitForExistence(timeout: 10), app.debugDescription)
        signIn(password)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Confirm your email address'")).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Send it again"].exists)

        // The link opens on any device; the test follows it through the API as the web page would.
        let token = try await Self.latestLink(mailpit: mailpit, email: email)
        var verify = URLRequest(url: URL(string: address)!.appending(path: "v1/account/verify"))
        verify.httpMethod = "POST"
        verify.setValue("application/json", forHTTPHeaderField: "Content-Type")
        verify.httpBody = try JSONSerialization.data(withJSONObject: ["tokenHash": token, "type": "signup"])
        let (_, response) = try await URLSession.shared.data(for: verify)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)

        signIn(password)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Set up your wallet"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.buttons["Add account"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "signed-in-new-account"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Signs in with a password, then the authenticator code; Security then shows two-step verification on.
    @MainActor func testTwoStepSignInAndSecurity() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an API in Supabase mode.")
        let mailpit = try XCTUnwrapOrSkip(env["BARYA_TEST_MAILPIT"], "Provide the local Mailpit address.")
        let (email, password, secret) = try await Self.twoStepAccount(address: address, mailpit: mailpit, prefix: "ios-mfa")

        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launch()
        // A session left by an earlier test on this server signs out first.
        if !app.textFields["Email"].waitForExistence(timeout: 5) {
            openTab(app, "Home")
            app.buttons["Settings"].tap()
            app.buttons["Sign out on this device"].tap()
            app.buttons["Sign out"].tap()
        }
        XCTAssertTrue(app.textFields["Email"].waitForExistence(timeout: 15), app.debugDescription)
        app.textFields["Email"].tap()
        app.textFields["Email"].typeText(email)
        app.secureTextFields["Password"].tap()
        app.secureTextFields["Password"].typeText(password)
        app.buttons["Sign in"].tap()
        XCTAssertTrue(app.staticTexts["Enter your code"].waitForExistence(timeout: 15), app.debugDescription)
        let field = app.textFields["Verification code"]
        field.tap()
        field.typeText("000000")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'That code didn'")).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        keepScreenshot(of: app, named: "two-step-sign-in")
        field.tap()
        field.typeText(try await Self.code(secret))
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 20), app.debugDescription)

        app.buttons["Settings"].tap()
        app.buttons["Security"].tap()
        XCTAssertTrue(app.staticTexts["Status, On"].waitForExistence(timeout: 15), app.debugDescription)
        keepScreenshot(of: app, named: "security-settings")
        let others = app.buttons["Sign out other devices"]
        for _ in 0..<4 where !others.isHittable { app.swipeUp() }
        others.tap()
        // The confirmation appears at the top of the list.
        for _ in 0..<4 { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["Other devices are signed out."].waitForExistence(timeout: 10), app.debugDescription)
    }

    /// Exports the data, then deletes an account with two-step verification on; the sign-in no longer works afterwards.
    @MainActor func testAccountExportAndDeletion() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an API in Supabase mode.")
        let mailpit = try XCTUnwrapOrSkip(env["BARYA_TEST_MAILPIT"], "Provide the local Mailpit address.")
        let (email, password, secret) = try await Self.twoStepAccount(address: address, mailpit: mailpit, prefix: "ios-delete")

        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launch()
        if !app.textFields["Email"].waitForExistence(timeout: 5) {
            openTab(app, "Home")
            app.buttons["Settings"].tap()
            app.buttons["Sign out on this device"].tap()
            app.buttons["Sign out"].tap()
        }
        func signIn() {
            XCTAssertTrue(app.textFields["Email"].waitForExistence(timeout: 15), app.debugDescription)
            let field = app.textFields["Email"]
            field.tap()
            // An empty field reports its placeholder as its value.
            if (field.value as? String) != email { field.typeText(email) }
            app.secureTextFields["Password"].tap()
            app.secureTextFields["Password"].typeText(password)
            app.buttons["Sign in"].tap()
        }
        signIn()
        XCTAssertTrue(app.staticTexts["Enter your code"].waitForExistence(timeout: 15), app.debugDescription)
        app.textFields["Verification code"].tap()
        app.textFields["Verification code"].typeText(try await Self.code(secret))
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 20), app.debugDescription)
        if app.buttons["Not now"].waitForExistence(timeout: 3) { app.buttons["Not now"].tap() }

        app.buttons["Settings"].tap()
        app.buttons["Security"].tap()
        XCTAssertTrue(app.staticTexts["Status, On"].waitForExistence(timeout: 15), app.debugDescription)
        let export = app.buttons["Export your data"]
        for _ in 0..<6 where !export.isHittable { app.swipeUp() }
        export.tap()
        // The system save panel offers the JSON file; cancelling it keeps the account as it was.
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 15), app.debugDescription)
        keepScreenshot(of: app, named: "export-save")
        cancel.tap()

        let delete = app.buttons["Delete account"]
        for _ in 0..<6 where !delete.isHittable { app.swipeUp() }
        keepScreenshot(of: app, named: "security-your-data")
        delete.tap()
        XCTAssertTrue(app.staticTexts["Delete your account?"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Continue"].tap()
        let current = app.secureTextFields["Current password"]
        XCTAssertTrue(current.waitForExistence(timeout: 5), app.debugDescription)
        current.tap()
        current.typeText(password)
        app.textFields["Authenticator code"].tap()
        app.textFields["Authenticator code"].typeText(try await Self.code(secret))
        keepScreenshot(of: app, named: "delete-confirm")
        app.buttons["Delete account permanently"].tap()
        XCTAssertTrue(app.staticTexts["Your account and wallet were deleted."].waitForExistence(timeout: 20), app.debugDescription)
        app.buttons["OK"].tap()

        signIn()
        XCTAssertTrue(app.staticTexts["The email or password is not correct."].waitForExistence(timeout: 15), app.debugDescription)
    }

    @MainActor private static var lastWindow = 0

    /// An RFC 6238 code from a base32 key, waiting for a window not used before.
    /// A confirmed synthetic account with an authenticator, made through the API.
    private static func twoStepAccount(address: String, mailpit: String, prefix: String) async throws -> (String, String, String) {
        let email = "\(prefix)-\(Int(Date().timeIntervalSince1970))@barya.test"
        let password = "orbit lantern river 2026"
        func post(_ path: String, _ token: String?, _ body: [String: String]) async throws -> [String: Any] {
            var request = URLRequest(url: URL(string: address)!.appending(path: path))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await URLSession.shared.data(for: request)
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }
        _ = try await post("v1/account", nil, ["email": email, "password": password])
        _ = try await post("v1/account/verify", nil, ["tokenHash": try await Self.latestLink(mailpit: mailpit, email: email), "type": "signup"])
        let session = try await post("v1/session", nil, ["email": email, "password": password])
        let token = try XCTUnwrap(session["accessToken"] as? String)
        let enrollment = try await post("v1/account/mfa/enroll", token, [:])
        let secret = try XCTUnwrap(enrollment["secret"] as? String)
        let stepped = try await post("v1/account/mfa/verify", token, ["factorId": try XCTUnwrap(enrollment["factorId"] as? String), "code": try await Self.code(secret)])
        XCTAssertNotNil(stepped["accessToken"], "\(stepped)")
        return (email, password, secret)
    }

    /// Signs in with a password and authenticator code, turns on Face ID from the offer, and checks the lock on return,
    /// on a cold launch, after a cancelled prompt and through the password route.
    @MainActor func testFaceIDLocksAndUnlocksTheWallet() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an API in Supabase mode.")
        let mailpit = try XCTUnwrapOrSkip(env["BARYA_TEST_MAILPIT"], "Provide the local Mailpit address.")
        let (email, password, secret) = try await Self.twoStepAccount(address: address, mailpit: mailpit, prefix: "ios-faceid")
        SimulatedFaceID.enroll(true)
        // A failed interaction ends the test without unwinding `defer`; teardown always runs.
        addTeardownBlock { SimulatedFaceID.enroll(false) }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func match() {
            // The first use asks for permission once.
            let allow = springboard.buttons["OK"]
            if allow.waitForExistence(timeout: 3) { allow.tap() }
            Thread.sleep(forTimeInterval: 1)
            SimulatedFaceID.match()
        }
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = address
        app.launch()
        XCTAssertTrue(app.textFields["Email"].waitForExistence(timeout: 15), app.debugDescription)
        app.textFields["Email"].tap()
        app.textFields["Email"].typeText(email)
        app.secureTextFields["Password"].tap()
        app.secureTextFields["Password"].typeText(password)
        app.buttons["Sign in"].tap()
        let field = app.textFields["Verification code"]
        XCTAssertTrue(field.waitForExistence(timeout: 15), app.debugDescription)
        field.tap()
        field.typeText(try await Self.code(secret))

        // Offered only after the code step completes.
        let turnOn = app.buttons["Turn on Face ID"]
        XCTAssertTrue(turnOn.waitForExistence(timeout: 20), app.debugDescription)
        keepScreenshot(of: app, named: "face-id-offer")
        turnOn.tap()
        match()
        XCTAssertTrue(turnOn.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 10), app.debugDescription)

        // Auto-lock defaults to immediately: returning asks again, and the lock covers the wallet.
        XCUIDevice.shared.press(.home)
        app.activate()
        let locked = app.staticTexts["Barya is locked"]
        XCTAssertTrue(locked.waitForExistence(timeout: 10), app.debugDescription)
        keepScreenshot(of: app, named: "face-id-lock")
        match()
        XCTAssertTrue(locked.waitForNonExistence(timeout: 10), app.debugDescription)

        // A cold launch reads the session only through Face ID. Cancelling keeps the wallet locked.
        app.terminate()
        app.launch()
        XCTAssertTrue(locked.waitForExistence(timeout: 10), app.debugDescription)
        let cancel = springboard.buttons["Cancel"]
        if cancel.waitForExistence(timeout: 5) { cancel.tap() }
        XCTAssertTrue(locked.exists)
        XCTAssertFalse(app.tabBars.buttons["Home"].isHittable)
        app.buttons["Unlock with Face ID"].tap()
        match()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(locked.waitForNonExistence(timeout: 10), app.debugDescription)

        // Signing in with the password instead still asks for the authenticator code.
        app.terminate()
        app.launch()
        XCTAssertTrue(locked.waitForExistence(timeout: 10), app.debugDescription)
        if cancel.waitForExistence(timeout: 5) { cancel.tap() }
        app.buttons["Sign in with password"].tap()
        XCTAssertTrue(app.textFields["Email"].waitForExistence(timeout: 10), app.debugDescription)
        app.textFields["Email"].tap()
        // An empty field reports its placeholder as its value.
        if (app.textFields["Email"].value as? String) != email { app.textFields["Email"].typeText(email) }
        app.secureTextFields["Password"].tap()
        app.secureTextFields["Password"].typeText(password)
        app.buttons["Sign in"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 15), app.debugDescription)
    }

    @MainActor private static func code(_ secret: String) async throws -> String {
        while Int(Date().timeIntervalSince1970) / 30 == lastWindow { try await Task.sleep(for: .milliseconds(500)) }
        lastWindow = Int(Date().timeIntervalSince1970) / 30
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits = 0, value = 0, key: [UInt8] = []
        for character in secret.uppercased() where character != "=" {
            guard let index = alphabet.firstIndex(of: character) else { continue }
            value = (value << 5) | index
            bits += 5
            if bits >= 8 { key.append(UInt8((value >> (bits - 8)) & 0xff)); bits -= 8 }
        }
        var counter = UInt64(lastWindow).bigEndian
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(bytes: &counter, count: 8), using: SymmetricKey(data: key))
        let sum = Array(mac)
        let offset = Int(sum[sum.count - 1] & 0x0f)
        let number = (UInt32(sum[offset] & 0x7f) << 24) | (UInt32(sum[offset + 1]) << 16) | (UInt32(sum[offset + 2]) << 8) | UInt32(sum[offset + 3])
        return String(format: "%06d", number % 1_000_000)
    }

    /// The token hash from the newest email of a kind; security notifications arrive alongside link emails.
    private static func latestLink(mailpit: String, email: String, type: String = "signup") async throws -> String {
        for _ in 0..<60 {
            var search = URLComponents(string: mailpit + "/api/v1/search")!
            search.queryItems = [URLQueryItem(name: "query", value: "to:\"\(email)\"")]
            let (data, _) = try await URLSession.shared.data(from: search.url!)
            let messages = ((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["messages"] as? [[String: Any]]) ?? []
            for id in messages.compactMap({ $0["ID"] as? String }) {
                let (message, _) = try await URLSession.shared.data(from: URL(string: mailpit + "/api/v1/message/" + id)!)
                let html = (try JSONSerialization.jsonObject(with: message) as? [String: Any])?["HTML"] as? String ?? ""
                if let match = html.firstMatch(of: /token_hash=([A-Za-z0-9_-]+)(?:&amp;|&)type=([a-z]+)/), match.2 == type { return String(match.1) }
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        throw URLError(.timedOut)
    }

    /// Email links open in the app as universal links: confirming an address opens the wallet after showing whose it
    /// is, and a reset link asks for the authenticator code before a new password, then signs this device out.
    @MainActor func testEmailLinksOpenInTheApp() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try XCTUnwrapOrSkip(env["BARYA_TEST_API_URL"], "Provide an API in Supabase mode.")
        let mailpit = try XCTUnwrapOrSkip(env["BARYA_TEST_MAILPIT"], "Provide the local Mailpit address.")
        let email = "ios-link-\(Int(Date().timeIntervalSince1970))@barya.test"
        let password = "orbit lantern river 2026", next = "harbour signal meadow 2027"
        func post(_ path: String, _ token: String?, _ body: [String: String]) async throws -> [String: Any] {
            var request = URLRequest(url: URL(string: address)!.appending(path: path))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await URLSession.shared.data(for: request)
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }
        func launch(_ link: String?) -> XCUIApplication {
            let app = XCUIApplication()
            app.launchEnvironment["BARYA_API_URL"] = address
            app.launchEnvironment["BARYA_LINK_DOMAIN"] = "links.barya.test"
            if let link { app.launchEnvironment["BARYA_TEST_LINK"] = link }
            app.launch()
            return app
        }

        // A session left by an earlier test signs out first, so the link opens on a signed-out device.
        var app = launch(nil)
        if !app.textFields["Email"].waitForExistence(timeout: 5) {
            openTab(app, "Home")
            app.buttons["Settings"].tap()
            app.buttons["Sign out on this device"].tap()
            app.buttons["Sign out"].tap()
            XCTAssertTrue(app.textFields["Email"].waitForExistence(timeout: 15), app.debugDescription)
        }
        app.terminate()

        _ = try await post("v1/account", nil, ["email": email, "password": password])
        let confirm = try await Self.latestLink(mailpit: mailpit, email: email)
        app = launch("https://links.barya.test/auth/confirm?token_hash=\(confirm)&type=signup")
        XCTAssertTrue(app.staticTexts["Confirm your email"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Confirm email address"].tap()
        XCTAssertTrue(app.staticTexts["Email confirmed"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", email)).firstMatch.exists, app.debugDescription)
        keepScreenshot(of: app, named: "link-confirmed")
        app.buttons["Open my wallet"].tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 20), app.debugDescription)
        app.terminate()

        // Two-step verification on, then a reset link while this device is still signed in to the account.
        let session = try await post("v1/session", nil, ["email": email, "password": password])
        let token = try XCTUnwrap(session["accessToken"] as? String)
        let enrollment = try await post("v1/account/mfa/enroll", token, [:])
        let secret = try XCTUnwrap(enrollment["secret"] as? String)
        _ = try await post("v1/account/mfa/verify", token, ["factorId": try XCTUnwrap(enrollment["factorId"] as? String), "code": try await Self.code(secret)])
        _ = try await post("v1/account/recover", nil, ["email": email])
        let recovery = try await Self.latestLink(mailpit: mailpit, email: email, type: "recovery")
        app = launch("https://links.barya.test/auth/confirm?token_hash=\(recovery)&type=recovery")
        XCTAssertTrue(app.staticTexts["Reset your password"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Enter your code"].waitForExistence(timeout: 15), app.debugDescription)
        let field = app.textFields["Verification code"]
        field.tap()
        field.typeText("000000")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'That code didn'")).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText(try await Self.code(secret))
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Choose a new password"].waitForExistence(timeout: 15), app.debugDescription)
        keepScreenshot(of: app, named: "link-new-password")
        app.secureTextFields["New password"].tap()
        app.secureTextFields["New password"].typeText(next)
        app.secureTextFields["Confirm new password"].tap()
        app.secureTextFields["Confirm new password"].typeText(next)
        app.buttons["Change password"].tap()
        XCTAssertTrue(app.staticTexts["Password updated"].waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["Back to sign in"].tap()

        // This device was signed out with every other session; the new password and a code sign back in.
        XCTAssertTrue(app.textFields["Email"].waitForExistence(timeout: 15), app.debugDescription)
        app.textFields["Email"].tap()
        app.textFields["Email"].typeText(email)
        app.secureTextFields["Password"].tap()
        app.secureTextFields["Password"].typeText(next)
        app.buttons["Sign in"].tap()
        XCTAssertTrue(app.staticTexts["Enter your code"].waitForExistence(timeout: 15), app.debugDescription)
        app.textFields["Verification code"].tap()
        app.textFields["Verification code"].typeText(try await Self.code(secret))
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 20), app.debugDescription)
    }

    /// Against hosted staging with the build's own HTTPS API address (no launch override): signs in with a disposable
    /// account and finds the account that same user created through the web proxy.
    @MainActor func testHostedStagingSignInSeesWebChanges() throws {
        let env = ProcessInfo.processInfo.environment
        let email = try XCTUnwrapOrSkip(env["BARYA_STAGING_EMAIL"], "Provide a disposable staging account.")
        let password = try XCTUnwrap(env["BARYA_STAGING_PASSWORD"])
        let app = XCUIApplication()
        app.launch()
        if !app.textFields["Email"].waitForExistence(timeout: 10) {
            openTab(app, "Home")
            app.buttons["Settings"].tap()
            app.buttons["Sign out on this device"].tap()
            app.buttons["Sign out"].tap()
        }
        XCTAssertTrue(app.textFields["Email"].waitForExistence(timeout: 15), app.debugDescription)
        app.textFields["Email"].tap()
        app.textFields["Email"].typeText(email)
        app.secureTextFields["Password"].tap()
        app.secureTextFields["Password"].typeText(password)
        app.buttons["Sign in"].tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 60), app.debugDescription)
        openTab(app, "Money")
        XCTAssertTrue(app.staticTexts["Staging sync account"].waitForExistence(timeout: 30), app.debugDescription)
        keepScreenshot(of: app, named: "staging-money")
    }

    /// A design review tour of every primary screen on the sample wallet. Run with BARYA_TOUR set; it keeps a screenshot
    /// of each screen and records every accessibility audit issue instead of failing on the first.
    @MainActor func testDesignTour() throws {
        let env = ProcessInfo.processInfo.environment
        let tag = try XCTUnwrapOrSkip(env["BARYA_TOUR"], "Set BARYA_TOUR to capture the design tour.")
        let app = XCUIApplication()
        app.launchEnvironment["BARYA_API_URL"] = try XCTUnwrap(env["BARYA_TEST_API_URL"])
        app.launchEnvironment["BARYA_DEMO_TOKEN"] = try XCTUnwrap(env["BARYA_TEST_DEMO_TOKEN"])
        app.launch()
        XCTAssertTrue(app.buttons["Synced"].waitForExistence(timeout: 20))
        var issues: [String] = []
        func visit(_ name: String) {
            sleep(1)
            keepScreenshot(of: app, named: "\(tag)-\(name)")
            try? app.performAccessibilityAudit { issue in
                let element = issue.element
                issues.append("\(name): \(issue.auditType) · \(issue.compactDescription) · \(element?.label ?? "-") · \(element.map { "\($0.elementType.rawValue) \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height)) \($0.identifier) \(String(describing: $0.value ?? ""))" } ?? "")")
                return true
            }
        }
        visit("today")
        app.swipeUp()
        visit("today-scrolled")
        app.swipeDown()
        app.buttons["inbox-row"].tap()
        visit("inbox")
        goBack(app)
        app.buttons["Settings"].tap()
        visit("settings")
        goBack(app)
        openTab(app, "Money")
        visit("money")
        app.navigationBars.buttons["Autopilot"].tap()
        visit("autopilot")
        goBack(app)
        openTab(app, "Work")
        visit("work")
        openTab(app, "Future")
        visit("forecast")
        for mode in ["Goals", "Pulse", "Flight Plan", "Gravity", "Black Box", "Replay", "History", "Multiverse", "Decisions"] {
            app.buttons["All tools"].tap()
            // At the largest text sizes the menu scrolls, so lower tools start below its edge.
            let tool = app.buttons[mode].firstMatch
            for _ in 0..<4 where !(tool.exists && tool.isHittable) { app.swipeUp() }
            app.buttons[mode].firstMatch.tap()
            visit(mode.lowercased())
        }
        let report = XCTAttachment(string: issues.joined(separator: "\n"))
        report.name = "\(tag)-accessibility-audit"
        report.lifetime = .keepAlways
        add(report)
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

        openTab(app, "Future")
        let chart = app.descendants(matching: .any)["cash-trajectory"].firstMatch
        let readout = app.descendants(matching: .any)["trajectory-readout"].firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(readout.exists)
        let initial = readout.label
        // A quick swipe that starts on the chart scrolls the page and selects nothing.
        let resting = chart.frame.minY
        chart.swipeUp()
        XCTAssertTrue(!chart.exists || chart.frame.minY < resting - 40, "The page should scroll when a swipe starts on the chart.")
        app.swipeDown()
        app.swipeDown()
        XCTAssertEqual(chart.frame.minY, resting, accuracy: 2)
        XCTAssertEqual(readout.label, initial, "Scrolling should not select a day.")
        let start = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.45))
        start.tap()
        XCTAssertNotEqual(readout.label, initial, "A tap should select a day.")
        let tapped = readout.label
        let end = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.45))
        // Scrubbing begins after a short hold, so a quick swipe over the chart scrolls instead.
        start.press(forDuration: 0.5, thenDragTo: end)
        XCTAssertNotEqual(readout.label, tapped, "Scrubbing should select a different day.")
        app.buttons["All tools"].tap()
        app.buttons["History"].tap()
        XCTAssertTrue(app.staticTexts["Historical cash balance"].waitForExistence(timeout: 5))

        app.buttons["All tools"].tap()
        app.buttons["Multiverse"].tap()
        app.buttons["Quick purchase or income preview"].tap()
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

        openTab(app, "Money")
        let account = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Everyday Chequing")).firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 8), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Money")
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

        openTab(app, "Work")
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

        openTab(app, "Future")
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
        openTab(app, "Work")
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
        openTab(app, "Work")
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

    @MainActor func testHomeShowsTodayBriefAndWorkShowsCostInTime() throws {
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
        openTab(app, "Work")
        let cost = app.buttons["Cost in time"]
        XCTAssertTrue(scrolledTo(app, cost), app.debugDescription)
        cost.tap()
        let price = app.textFields["cost-price"]
        XCTAssertTrue(scrolledTo(app, price), app.debugDescription)
        price.tap()
        price.typeText("249.99")
        XCTAssertTrue(app.staticTexts.matching(identifier: "cost-result").firstMatch.waitForExistence(timeout: 3)
                      || element(app, containing: "of work").waitForExistence(timeout: 3), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Cost In Time")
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

func XCTUnwrapOrSkip<Value>(_ value: Value?, _ reason: String) throws -> Value {
    guard let value else { throw XCTSkip(reason) }
    return value
}
