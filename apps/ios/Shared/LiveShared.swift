import ActivityKit
import Foundation

/// A work session on the Lock Screen and in the Dynamic Island. Time is drawn by system timers;
/// amounts are an estimate as of `asOf` and are absent when the privacy setting hides them.
nonisolated struct WorkSessionAttributes: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        var started: Date
        /// The instant a running clock would have started from to show paid time.
        var timerReference: Date
        /// When paused or ended, the instant the paid clock stopped.
        var stoppedAt: Date?
        var plannedEnd: Date?
        var paused = false
        var ended = false
        var grossCents: Int64?
        var expectedCents: Int64?
        var asOf: Date

        /// The planned span, when it is a valid interval.
        var span: ClosedRange<Date>? {
            guard let plannedEnd, plannedEnd > started else { return nil }
            return started...plannedEnd
        }

        var amountsHidden: Bool { grossCents == nil }
    }

    var sessionId: UUID
    var employer: String
    var currency: String
}

/// What the app shares with its widget extension. It holds no credentials.
nonisolated enum LiveStore {
    static let group = Bundle.main.object(forInfoDictionaryKey: "BaryaAppGroup") as? String ?? "group.com.barya.ios"
    static let hideAmountsKey = "hideAmounts"
    static let snapshotKey = "widgetSnapshot"
    static let sessionKey = "workSession"
    static let shiftsKind = "BaryaShifts"
    static let paychequeKind = "BaryaPaycheque"
    static let availableKind = "BaryaAvailable"
    static let paydayKind = "BaryaPayday"

    static var defaults: UserDefaults? { UserDefaults(suiteName: group) }

    /// Hide amounts on the Lock Screen, in the Dynamic Island and in widgets.
    static var hideAmounts: Bool { defaults?.bool(forKey: hideAmountsKey) ?? false }

    static func loadSnapshot() -> WidgetSnapshot? {
        guard let data = defaults?.data(forKey: snapshotKey) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    /// Saves the snapshot and reports whether widgets have anything new to show.
    @discardableResult
    static func save(_ snapshot: WidgetSnapshot) -> Bool {
        guard let defaults, let data = try? JSONEncoder().encode(snapshot) else { return false }
        let previous = defaults.data(forKey: snapshotKey).flatMap { try? JSONDecoder().decode(WidgetSnapshot.self, from: $0) }
        guard previous?.content != snapshot.content else { return false }
        defaults.set(data, forKey: snapshotKey)
        return true
    }
}

/// The few cached figures widgets and the summary intent show, written by the app after it syncs.
nonisolated struct WidgetSnapshot: Codable, Equatable, Sendable {
    struct UpcomingShift: Codable, Equatable, Sendable {
        var employer: String
        var start: Date
        var end: Date
    }

    struct Paycheque: Codable, Equatable, Sendable {
        /// Civil pay date, YYYY-MM-DD.
        var payDate: String
        var employer: String?
        var netCents: Int64?
    }

    struct Available: Codable, Equatable, Sendable {
        /// The next estimated payday, or nil when no paycheque falls in the forecast.
        var through: String?
        var cents: Int64?
    }

    var generated: Date
    var currency: String
    var hideAmounts: Bool
    var shifts: [UpcomingShift] = []
    var paycheque: Paycheque?
    var available: Available?

    /// Everything but the generation time.
    var content: WidgetSnapshot {
        var copy = self
        copy.generated = .distantPast
        return copy
    }

    /// Amounts are removed before saving when the privacy setting is on, so widgets cannot show them.
    func applyingPrivacy(_ hide: Bool) -> WidgetSnapshot {
        var copy = self
        copy.hideAmounts = hide
        if hide {
            copy.paycheque?.netCents = nil
            copy.available?.cents = nil
        }
        return copy
    }

    func shifts(after date: Date) -> [UpcomingShift] { shifts.filter { $0.end > date } }

    static let preview = WidgetSnapshot(
        generated: .now, currency: "CAD", hideAmounts: false,
        shifts: [
            .init(employer: "Riverside Grocery", start: .now.addingTimeInterval(3600 * 18), end: .now.addingTimeInterval(3600 * 26.5)),
            .init(employer: "Harbour Bookshop", start: .now.addingTimeInterval(3600 * 66), end: .now.addingTimeInterval(3600 * 72))
        ],
        paycheque: .init(payDate: CivilDay.string(.now.addingTimeInterval(86400 * 6)), employer: "Riverside Grocery", netCents: 93862),
        available: .init(through: CivilDay.string(.now.addingTimeInterval(86400 * 5)), cents: 41275)
    )
}

/// Civil YYYY-MM-DD dates in the reader's calendar.
nonisolated enum CivilDay {
    static func date(_ civil: String, calendar: Calendar = .current) -> Date? {
        let parts = civil.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func string(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Whole days from the day of `now` to a civil date; zero on the day itself.
    static func days(until civil: String, from now: Date, calendar: Calendar = .current) -> Int? {
        guard let day = date(civil, calendar: calendar) else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: day).day
    }

    static func short(_ civil: String) -> String {
        guard let day = date(civil) else { return civil }
        return day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}
