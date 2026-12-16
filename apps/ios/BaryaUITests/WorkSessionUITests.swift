import XCTest

/// Barya Live: work sessions, their shift drafts and the Lock Screen privacy setting.
/// The class runs after WalletUITests, so the cross-device account check keeps its timing.
final class WorkSessionUITests: XCTestCase {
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
        let disclosure = app.buttons["Lock Screen preview"]
        XCTAssertTrue(scrolledTo(app, disclosure), app.debugDescription)
        disclosure.tap()
        let preview = app.descendants(matching: .any)["lock-screen-preview"]
        XCTAssertTrue(scrolledTo(app, preview), app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertTrue(preview.label.contains("est. gross"), preview.label)
        flip(toggle)
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertFalse(preview.label.contains("est. gross"), preview.label)
        XCTAssertTrue(scrolledTo(app, "time and progress only"), app.debugDescription)
        keepScreenshot(of: app, named: "Barya Privacy Setting")

        goBack(app)
        app.tabBars.buttons["Work"].tap()
        let start = app.buttons["start-session"]
        XCTAssertTrue(scrolledTo(app, start), app.debugDescription)
        start.tap()
        app.buttons["confirm-start-session"].tap()
        // The running card expands in place. A full swipe can jump past it and unload the row.
        let privacy = element(app, containing: "Lock Screen shows time and progress only")
        XCTAssertTrue(privacy.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<5 where privacy.exists && !privacy.isHittable {
            let above = privacy.frame.midY < app.frame.midY
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.5))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: above ? 0.7 : 0.3))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTAssertTrue(privacy.isHittable, app.debugDescription)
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

    private struct SessionShiftRecords: Decodable {
        struct Plans: Decodable { let shifts: [Shift] }
        struct Shift: Decodable { let source, date, start, end: String; let breakMinutes: Int }
        let plans: Plans
    }
}
