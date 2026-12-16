import notify
import XCTest

/// Helpers shared by the UI test classes.
extension XCTestCase {
    @nonobjc func request<Result: Decodable>(_ address: String, _ path: String, token: String, body: [String: Any]? = nil) async throws -> Result {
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

    @nonobjc @MainActor func scrolledTo(_ app: XCUIApplication, _ target: XCUIElement, up: Bool = false) -> Bool {
        for _ in 0..<8 {
            if target.waitForExistence(timeout: 2) && target.isHittable { return true }
            if up { app.swipeDown() } else { app.swipeUp() }
        }
        return target.waitForExistence(timeout: 2)
    }

    /// Form rows load lazily, so scroll until the row is on screen.
    @nonobjc @MainActor func scrolledTo(_ app: XCUIApplication, _ text: String, up: Bool = false) -> Bool {
        // The same text can appear in several places (a change summary and its list row); any visible one counts.
        let matches = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
        for _ in 0..<14 {
            if matches.firstMatch.waitForExistence(timeout: 2) && matches.allElementsBoundByIndex.contains(where: \.isHittable) { return true }
            if up { app.swipeDown() } else { app.swipeUp() }
        }
        return matches.firstMatch.waitForExistence(timeout: 2)
    }

    @nonobjc @MainActor func goBack(_ app: XCUIApplication) {
        let back = app.navigationBars.buttons["BackButton"]
        if back.exists { back.tap() } else { app.navigationBars.buttons.element(boundBy: 0).tap() }
    }

    @nonobjc @MainActor func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @nonobjc func day(offset: Int) -> String {
        let date = Calendar.current.date(byAdding: .day, value: offset, to: .now) ?? .now
        return Date.ISO8601FormatStyle(timeZone: .current).year().month().day().format(date)
    }

    /// Opens a workspace tab. A tab bar minimized by scrolling comes back when the content scrolls up or the bar is tapped.
    @nonobjc @MainActor func openTab(_ app: XCUIApplication, _ name: String) {
        let tab = app.tabBars.buttons[name]
        if !tab.isHittable { app.swipeDown() }
        if !tab.isHittable { app.tabBars.firstMatch.tap() }
        tab.tap()
    }

    @nonobjc @MainActor func keepScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @nonobjc @MainActor func flip(_ toggle: XCUIElement) {
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
    }

    @nonobjc @MainActor func keepScreenshot(of screen: XCUIScreen, named name: String) {
        let attachment = XCTAttachment(screenshot: screen.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// Drives the simulator's Face ID through the notifications its biometric service listens for.
enum SimulatedFaceID {
    static func enroll(_ enrolled: Bool) {
        var token: Int32 = 0
        notify_register_check("com.apple.BiometricKit.enrollmentChanged", &token)
        notify_set_state(token, enrolled ? 1 : 0)
        notify_post("com.apple.BiometricKit.enrollmentChanged")
    }

    static func match() { notify_post("com.apple.BiometricKit_Sim.pearl.match") }
}
