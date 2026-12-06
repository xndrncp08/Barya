import BackgroundTasks
import CryptoKit
import EventKit
import Foundation

/// A timed calendar occurrence read on this device.
struct CalendarEvent: Equatable {
    var externalId: String?
    var eventId: String
    var calendarId: String
    var title: String
    var start: Date
    var end: Date
    /// The original start of a recurring occurrence, which stays fixed when one occurrence is moved.
    var occurrenceStart: Date
    var allDay = false
}

enum CalendarAccess: Equatable {
    case notDetermined, authorized, writeOnly, denied, restricted
}

/// The outcome of reading one calendar for one window. Only `.events` can justify removing a shift.
enum CalendarFetch: Equatable {
    case events([CalendarEvent])
    case missing
    case failed(String)
}

struct CalendarInfo: Identifiable, Equatable {
    let id: String
    let title: String
    let account: String
}

protocol CalendarSource {
    var access: CalendarAccess { get }
    func requestAccess() async -> CalendarAccess
    func calendars() -> [CalendarInfo]
    func fetch(calendar: String, window: DateInterval) -> CalendarFetch
}

/// What an import would write, and why it leaves the rest alone.
struct CalendarDiff: Equatable {
    var added: [Shift] = []
    var changed: [Shift] = []
    var unchanged: [Shift] = []
    var retire: [Shift] = []
    var overlapping: Set<UUID> = []
    var titles: [UUID: String] = [:]
    var skipped: [String] = []
    /// Reasons previously imported shifts were kept rather than removed.
    var kept: [String] = []
    /// The calendar each imported shift came from, so later removals stay within that calendar.
    var origins: [UUID: String] = [:]

    var writes: [Shift] { added + changed }
    var hasChanges: Bool { !writes.isEmpty || !retire.isEmpty }
}

enum CalendarImport {
    static let batchLimit = 100

    /// The same deterministic identity the web import uses (RFC 9562 version 5 layout over SHA-1).
    static func shiftID(employmentId: UUID, sourceUid: String) -> UUID {
        var digest = Array(Insecure.SHA1.hash(data: Data("\(employmentId.uuidString.lowercased())\n\(sourceUid)".utf8)))
        digest[6] = (digest[6] & 0x0f) | 0x50
        digest[8] = (digest[8] & 0x3f) | 0x80
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        let parts = [hex.prefix(8), hex.dropFirst(8).prefix(4), hex.dropFirst(12).prefix(4), hex.dropFirst(16).prefix(4), hex.dropFirst(20)]
        return UUID(uuidString: parts.joined(separator: "-"))!
    }

    /// The event's external identifier (or event identifier) plus its occurrence start in UTC.
    static func sourceUid(for event: CalendarEvent) -> String {
        let external = event.externalId.flatMap { $0.isEmpty ? nil : $0 } ?? event.eventId
        let start = event.occurrenceStart.formatted(Date.VerbatimFormatStyle(
            format: "\(year: .padded(4))\(month: .twoDigits)\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)Z",
            locale: Money.wireLocale, timeZone: .gmt, calendar: Calendar(identifier: .gregorian)
        ))
        let uid = "\(external)/\(start)"
        if isSafeLabel(uid, limit: 255) { return uid }
        let hashed = SHA256.hash(data: Data(external.utf8)).map { String(format: "%02x", $0) }.joined()
        return "sha256:\(hashed)/\(start)"
    }

    static func batches(_ shifts: [Shift]) -> [[Shift]] {
        stride(from: 0, to: shifts.count, by: batchLimit).map { Array(shifts[$0..<min($0 + batchLimit, shifts.count)]) }
    }

    /// Compares calendar events with the shifts already recorded for one employment. Pure: no I/O.
    ///
    /// A previously imported shift is removed only when access is fully authorized, the calendar it came from
    /// was read successfully for this window, and its event is absent. Shifts outside the window, from other
    /// sources or from calendars that were not read are never touched.
    static func plan(
        employment: Employment, existing: [Shift], origins: [UUID: String], fetches: [String: CalendarFetch],
        access: CalendarAccess, window: DateInterval, breakMinutes: Int
    ) -> CalendarDiff {
        let zone = TimeZone(identifier: employment.timezone) ?? .current
        let current = Dictionary(existing.filter { $0.employmentId == employment.id }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var diff = CalendarDiff()
        var intervals: [(UUID, DateInterval)] = []
        var allDay = 0, unusable = 0

        for calendarId in fetches.keys.sorted() {
            guard case .events(let events) = fetches[calendarId] else { continue }
            for event in events.sorted(by: { ($0.start, $0.eventId) < ($1.start, $1.eventId) }) {
                if event.allDay {
                    allDay += 1
                    continue
                }
                let minutes = Int(event.end.timeIntervalSince(event.start) / 60)
                let from = civil(event.start, in: zone), to = civil(event.end, in: zone)
                guard minutes > 0, minutes < 24 * 60, from.clock != to.clock else {
                    unusable += 1
                    continue
                }
                let uid = sourceUid(for: event)
                let id = shiftID(employmentId: employment.id, sourceUid: uid)
                guard diff.origins[id] == nil else { continue }
                let shift = Shift(id: id, employmentId: employment.id, date: from.day, start: from.clock, end: to.clock,
                                  breakMinutes: minutes > 300 ? breakMinutes : 0, source: "calendar", sourceUid: uid)
                diff.origins[id] = calendarId
                diff.titles[id] = event.title
                intervals.append((id, DateInterval(start: event.start, end: event.end)))
                switch current[id] {
                case nil: diff.added.append(shift)
                case shift: diff.unchanged.append(shift)
                default: diff.changed.append(shift)
                }
            }
        }
        if allDay > 0 { diff.skipped.append("\(allDay) all-day \(allDay == 1 ? "event was" : "events were") skipped.") }
        if unusable > 0 { diff.skipped.append("\(unusable) \(unusable == 1 ? "event has" : "events have") no usable length under 24 hours and \(unusable == 1 ? "was" : "were") skipped.") }

        var unknown = 0, unread = 0, missing = 0, failed = 0, absent: [Shift] = []
        for shift in current.values.sorted(by: { ($0.date, $0.start) < ($1.date, $1.start) }) where diff.origins[shift.id] == nil {
            guard let start = interval(of: shift, in: zone)?.start, window.contains(start), shift.source == "calendar" else {
                if let span = interval(of: shift, in: zone) { intervals.append((shift.id, span)) }
                continue
            }
            if let span = interval(of: shift, in: zone) { intervals.append((shift.id, span)) }
            switch origins[shift.id].flatMap({ fetches[$0] }) {
            case .events: absent.append(shift)
            case .missing: missing += 1
            case .failed: failed += 1
            case nil: if origins[shift.id] == nil { unknown += 1 } else { unread += 1 }
            }
        }
        if access != .authorized {
            if !absent.isEmpty || missing + failed + unknown + unread > 0 {
                diff.kept.append("Calendar access is not fully allowed, so no imported shifts were removed.")
            }
        } else {
            diff.retire = absent
        }
        if missing > 0 { diff.kept.append("\(missing) \(plural(missing)) kept because their calendar no longer exists on this device.") }
        if failed > 0 { diff.kept.append("\(failed) \(plural(failed)) kept because their calendar could not be read.") }
        if unread > 0 { diff.kept.append("\(unread) \(plural(unread)) kept because their calendar is not selected.") }
        if unknown > 0 { diff.kept.append("\(unknown) \(plural(unknown)) kept because they were imported on another device.") }
        let retiring = Set(diff.retire.map(\.id))
        diff.overlapping = overlaps(intervals.filter { !retiring.contains($0.0) })
        return diff
    }

    private static func plural(_ count: Int) -> String { count == 1 ? "imported shift was" : "imported shifts were" }

    /// Every shift whose time overlaps another. Both are kept; the preview flags them.
    static func overlaps(_ intervals: [(UUID, DateInterval)]) -> Set<UUID> {
        let sorted = intervals.sorted { $0.1.start < $1.1.start }
        var flagged = Set<UUID>()
        var latest: (UUID, Date)?
        for (id, span) in sorted {
            if let previous = latest, span.start < previous.1 {
                flagged.insert(id)
                flagged.insert(previous.0)
            }
            if latest == nil || span.end > latest!.1 { latest = (id, span.end) }
        }
        return flagged
    }

    static func civil(_ date: Date, in zone: TimeZone) -> (day: String, clock: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return (String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0),
                String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0))
    }

    /// A shift's wall-clock span; an end at or before the start crosses midnight.
    static func interval(of shift: Shift, in zone: TimeZone) -> DateInterval? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let day = shift.date.split(separator: "-").compactMap { Int($0) }
        let start = shift.start.split(separator: ":").compactMap { Int($0) }
        let end = shift.end.split(separator: ":").compactMap { Int($0) }
        guard day.count == 3, start.count == 2, end.count == 2,
              let from = calendar.date(from: DateComponents(year: day[0], month: day[1], day: day[2], hour: start[0], minute: start[1])),
              var to = calendar.date(from: DateComponents(year: day[0], month: day[1], day: day[2], hour: end[0], minute: end[1])) else {
            return nil
        }
        if to <= from { to = calendar.date(byAdding: .day, value: 1, to: to) ?? to }
        return DateInterval(start: from, end: to)
    }

    /// The import window: whole local days from `daysBack` before today through `daysAhead` after it.
    static func window(daysBack: Int, daysAhead: Int, now: Date = .now) -> DateInterval {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -daysBack, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: daysAhead + 1, to: today) ?? today
        return DateInterval(start: start, end: end)
    }
}

/// The calendars a person linked to one employment. Stored per account on this device only.
// shortcut: one linked schedule per account, keep an array when people sync calendars for two jobs.
struct CalendarLink: Codable, Equatable {
    var employmentId: UUID
    var calendarIds: [String]
    var daysBack = 14
    var daysAhead = 60
    var breakMinutes = 30
    var keepInSync = true
    var origins: [UUID: String] = [:]

    static func key(_ user: UUID) -> String { "calendar-link-\(user.uuidString)" }

    static func load(user: UUID) -> CalendarLink? {
        UserDefaults.standard.data(forKey: key(user)).flatMap { try? JSONDecoder().decode(CalendarLink.self, from: $0) }
    }

    func save(user: UUID) {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key(user))
    }
}

enum CalendarSync {
    static let refreshTaskID = (Bundle.main.bundleIdentifier ?? "com.barya.ios") + ".calendar-refresh"

    static let source: any CalendarSource = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["BARYA_FAKE_CALENDAR"] == "1" { return FakeCalendarSource() }
        #endif
        return EventKitSource()
    }()

    static func preview(link: CalendarLink, store: WalletStore, source: any CalendarSource = source, now: Date = .now) -> CalendarDiff? {
        guard let employment = store.wallet?.plans.employments.first(where: { $0.id == link.employmentId }) else { return nil }
        let window = CalendarImport.window(daysBack: link.daysBack, daysAhead: link.daysAhead, now: now)
        let access = source.access
        var fetches: [String: CalendarFetch] = [:]
        for id in link.calendarIds {
            fetches[id] = access == .authorized ? source.fetch(calendar: id, window: window) : .failed("Calendar access is not allowed.")
        }
        // Access can be revoked while reading; re-check before trusting any absence.
        return CalendarImport.plan(employment: employment, existing: store.local.effectiveShifts, origins: link.origins,
                                   fetches: fetches, access: source.access, window: window, breakMinutes: link.breakMinutes)
    }

    /// Queues the diff through the durable offline queue in batches of at most 100 shifts, then records origins.
    @discardableResult
    static func apply(_ diff: CalendarDiff, link: CalendarLink, store: WalletStore) -> Bool {
        guard let user = store.session?.user.id else { return false }
        for batch in CalendarImport.batches(diff.writes) where !store.enqueue(Mutation(kind: .shift, shifts: batch)) { return false }
        for shift in diff.retire where !store.enqueue(Mutation(kind: .retire, retire: .init(kind: .shift, id: shift.id))) { return false }
        var next = link
        next.origins.merge(diff.origins) { _, new in new }
        for shift in diff.retire { next.origins[shift.id] = nil }
        next.save(user: user)
        return true
    }

    /// Applies a linked calendar's changes when Barya becomes active or refreshes in the background.
    static func refresh(store: WalletStore) {
        guard let user = store.session?.user.id, let link = CalendarLink.load(user: user), link.keepInSync,
              store.local.queue.first?.problem == nil, source.access == .authorized,
              let diff = preview(link: link, store: store), diff.hasChanges else { return }
        apply(diff, link: link, store: store)
    }

    static func scheduleBackgroundRefresh(store: WalletStore) {
        guard let user = store.session?.user.id, CalendarLink.load(user: user)?.keepInSync == true else { return }
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = .now.addingTimeInterval(4 * 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

final class EventKitSource: CalendarSource {
    private let store = EKEventStore()

    var access: CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .authorized
        case .writeOnly: .writeOnly
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        default: .denied
        }
    }

    func requestAccess() async -> CalendarAccess {
        _ = try? await store.requestFullAccessToEvents()
        store.reset()
        return access
    }

    func calendars() -> [CalendarInfo] {
        guard access == .authorized else { return [] }
        return store.calendars(for: .event)
            .map { CalendarInfo(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "") }
            .sorted { ($0.account, $0.title) < ($1.account, $1.title) }
    }

    func fetch(calendar id: String, window: DateInterval) -> CalendarFetch {
        guard access == .authorized else { return .failed("Calendar access is not allowed.") }
        guard let calendar = store.calendar(withIdentifier: id) else { return .missing }
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: [calendar])
        let events = store.events(matching: predicate).map { event in
            CalendarEvent(externalId: event.calendarItemExternalIdentifier, eventId: event.eventIdentifier ?? UUID().uuidString,
                          calendarId: id, title: event.title ?? "", start: event.startDate, end: event.endDate,
                          occurrenceStart: event.occurrenceDate ?? event.startDate, allDay: event.isAllDay)
        }
        guard access == .authorized, store.calendar(withIdentifier: id) != nil else { return .failed("The calendar changed while reading.") }
        return .events(events)
    }
}

#if DEBUG
/// Synthetic events for UI tests, where the simulator's calendar permission cannot be granted reliably.
final class FakeCalendarSource: CalendarSource {
    var access = CalendarAccess.authorized
    func requestAccess() async -> CalendarAccess { access }
    func calendars() -> [CalendarInfo] { [CalendarInfo(id: "synthetic-dayforce", title: "Synthetic Dayforce", account: "Subscribed")] }

    func fetch(calendar id: String, window: DateInterval) -> CalendarFetch {
        let today = Calendar.current.startOfDay(for: .now)
        func at(_ days: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            Calendar.current.date(byAdding: DateComponents(day: days, hour: hour, minute: minute), to: today) ?? today
        }
        let events = [
            CalendarEvent(externalId: "synthetic-1", eventId: "e1", calendarId: id, title: "Synthetic day shift", start: at(1, 9), end: at(1, 17), occurrenceStart: at(1, 9)),
            CalendarEvent(externalId: "synthetic-2", eventId: "e2", calendarId: id, title: "Synthetic overnight", start: at(3, 22), end: at(4, 6), occurrenceStart: at(3, 22)),
            CalendarEvent(externalId: "synthetic-3", eventId: "e3", calendarId: id, title: "Synthetic inventory", start: at(3, 23, 30), end: at(4, 1), occurrenceStart: at(3, 23, 30)),
            CalendarEvent(externalId: "synthetic-4", eventId: "e4", calendarId: id, title: "Synthetic holiday", start: at(5, 0), end: at(6, 0), occurrenceStart: at(5, 0), allDay: true)
        ]
        return .events(events.filter { window.contains($0.start) })
    }
}
#endif
