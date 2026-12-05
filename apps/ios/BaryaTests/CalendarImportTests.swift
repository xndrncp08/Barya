import Foundation
import Testing
@testable import Barya

struct CalendarImportTests {
    static let zone = TimeZone(identifier: "America/Edmonton")!
    static let job = Employment(id: UUID(uuidString: "0B9A2C4D-1E3F-4A5B-8C7D-6E5F4A3B2C1D")!, name: "Synthetic Grocer",
                                accountId: UUID(), rates: [.init(from: "2026-01-01", amount: "20.00")], frequency: .biweekly,
                                periodEnd: "2026-11-28", payDelayDays: 6)
    static let window = DateInterval(start: at(2026, 12, 1, 0), end: at(2027, 1, 31, 0))

    static func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// The occurrence start in UTC, formatted independently of the code under test.
    static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted, timeZone: .gmt))
    }

    static func event(_ uid: String, _ start: Date, hours: Double, calendar: String = "work", allDay: Bool = false) -> CalendarEvent {
        CalendarEvent(externalId: uid, eventId: "local-" + uid, calendarId: calendar, title: uid, start: start,
                      end: start.addingTimeInterval(hours * 3600), occurrenceStart: start, allDay: allDay)
    }

    func plan(_ fetches: [String: CalendarFetch], existing: [Shift] = [], origins: [UUID: String] = [:],
              access: CalendarAccess = .authorized) -> CalendarDiff {
        CalendarImport.plan(employment: Self.job, existing: existing, origins: origins, fetches: fetches, access: access,
                            window: Self.window, breakMinutes: 30)
    }

    /// The first import of `events`, as recorded shifts with their origins.
    func imported(_ events: [CalendarEvent]) -> (shifts: [Shift], origins: [UUID: String]) {
        let first = plan(["work": .events(events)])
        return (first.added, first.origins)
    }

    @Test func identityMatchesTheWebImportAndIsDeterministic() {
        #expect(CalendarImport.shiftID(employmentId: Self.job.id, sourceUid: "shift-1@example.test")
                == UUID(uuidString: "f82e2f93-9baa-5ac8-b8f6-fe1a15abc20e"))
        let event = Self.event("dayforce-1", Self.at(2026, 12, 5, 9), hours: 8)
        #expect(CalendarImport.sourceUid(for: event) == "dayforce-1/" + Self.stamp(event.start))
        var noExternal = event
        noExternal.externalId = nil
        #expect(CalendarImport.sourceUid(for: noExternal) == "local-dayforce-1/" + Self.stamp(event.start))
        var long = event
        long.externalId = String(repeating: "x", count: 300)
        #expect(CalendarImport.sourceUid(for: long).hasPrefix("sha256:") && CalendarImport.sourceUid(for: long).count < 255)
        #expect(plan(["work": .events([event])]).added.map(\.id) == plan(["work": .events([event])]).added.map(\.id))
    }

    @Test func newEventsMapToLocalShiftsWithBreaksOnlyOverFiveHours() throws {
        let diff = plan(["work": .events([
            Self.event("long", Self.at(2026, 12, 5, 9), hours: 8),
            Self.event("short", Self.at(2026, 12, 6, 9), hours: 4)
        ])])
        #expect(diff.added.count == 2 && diff.changed.isEmpty && diff.retire.isEmpty)
        let long = try #require(diff.added.first)
        #expect(long.date == "2026-12-05" && long.start == "09:00" && long.end == "17:00" && long.breakMinutes == 30)
        #expect(long.source == "calendar" && long.sourceUid == "long/" + Self.stamp(Self.at(2026, 12, 5, 9)))
        #expect(diff.added.last?.breakMinutes == 0)
    }

    @Test func overnightEventBelongsToItsStartDate() throws {
        let diff = plan(["work": .events([Self.event("night", Self.at(2026, 12, 5, 22), hours: 8)])])
        let shift = try #require(diff.added.first)
        #expect(shift.date == "2026-12-05" && shift.start == "22:00" && shift.end == "06:00")
        #expect(CalendarImport.interval(of: shift, in: Self.zone)?.duration == 8.0 * 3600)
    }

    @Test func overlappingEventsAreBothKeptAndFlagged() {
        let diff = plan(["work": .events([
            Self.event("a", Self.at(2026, 12, 5, 22), hours: 8),
            Self.event("b", Self.at(2026, 12, 5, 23, 30), hours: 1.5),
            Self.event("c", Self.at(2026, 12, 7, 9), hours: 8)
        ])])
        #expect(diff.added.count == 3)
        let flagged = Set(diff.added.filter { ["a", "b"].contains($0.sourceUid?.split(separator: "/").first.map(String.init)) }.map(\.id))
        #expect(diff.overlapping == flagged && flagged.count == 2)
    }

    @Test func allDayAndUnusableEventsAreSkipped() {
        let diff = plan(["work": .events([
            Self.event("vacation", Self.at(2026, 12, 8, 0), hours: 24, allDay: true),
            Self.event("marathon", Self.at(2026, 12, 9, 0), hours: 30),
            Self.event("zero", Self.at(2026, 12, 9, 9), hours: 0)
        ])])
        #expect(diff.added.isEmpty && diff.skipped.count == 2)
    }

    @Test func reimportDetectsUnchangedAndModifiedEvents() throws {
        let start = Self.at(2026, 12, 5, 9)
        let first = imported([Self.event("shift", start, hours: 8)])
        let same = plan(["work": .events([Self.event("shift", start, hours: 8)])], existing: first.shifts, origins: first.origins)
        #expect(same.unchanged.count == 1 && !same.hasChanges)
        let longer = plan(["work": .events([Self.event("shift", start, hours: 9)])], existing: first.shifts, origins: first.origins)
        let changed = try #require(longer.changed.first)
        #expect(changed.id == first.shifts[0].id && changed.end == "18:00" && longer.added.isEmpty && longer.retire.isEmpty)
    }

    @Test func movedOccurrenceKeepsItsIdentity() {
        let original = Self.at(2026, 12, 5, 9)
        let first = imported([Self.event("weekly", original, hours: 8)])
        var moved = Self.event("weekly", Self.at(2026, 12, 5, 11), hours: 8)
        moved.occurrenceStart = original
        let diff = plan(["work": .events([moved])], existing: first.shifts, origins: first.origins)
        #expect(diff.changed.map(\.id) == first.shifts.map(\.id) && diff.changed.first?.start == "11:00")
    }

    @Test func cancelledEventIsRetiredWhenItsCalendarWasReadInFull() {
        let first = imported([Self.event("keep", Self.at(2026, 12, 5, 9), hours: 8), Self.event("gone", Self.at(2026, 12, 6, 9), hours: 8)])
        let diff = plan(["work": .events([Self.event("keep", Self.at(2026, 12, 5, 9), hours: 8)])], existing: first.shifts, origins: first.origins)
        #expect(diff.retire.map(\.sourceUid) == ["gone/" + Self.stamp(Self.at(2026, 12, 6, 9))] && diff.kept.isEmpty)
    }

    @Test(arguments: [CalendarAccess.denied, .writeOnly, .restricted, .notDetermined])
    func nothingIsRetiredWithoutFullAccess(access: CalendarAccess) {
        let first = imported([Self.event("gone", Self.at(2026, 12, 6, 9), hours: 8)])
        let diff = plan(["work": .events([])], existing: first.shifts, origins: first.origins, access: access)
        #expect(diff.retire.isEmpty && diff.kept.contains { $0.contains("access") })
    }

    @Test func nothingIsRetiredWhenTheFetchFailsOrTheCalendarIsMissing() {
        let first = imported([Self.event("gone", Self.at(2026, 12, 6, 9), hours: 8)])
        let failed = plan(["work": .failed("Timed out")], existing: first.shifts, origins: first.origins)
        #expect(failed.retire.isEmpty && failed.kept.contains { $0.contains("could not be read") })
        let missing = plan(["work": .missing], existing: first.shifts, origins: first.origins)
        #expect(missing.retire.isEmpty && missing.kept.contains { $0.contains("no longer exists") })
    }

    @Test func shiftsOutsideTheWindowFromOtherSourcesOrCalendarsAreUntouched() {
        let first = imported([Self.event("inside", Self.at(2026, 12, 6, 9), hours: 8)])
        let outside = Shift(employmentId: Self.job.id, date: "2026-11-20", start: "09:00", end: "17:00", breakMinutes: 0,
                            source: "calendar", sourceUid: "old/20261120T160000Z")
        let manual = Shift(employmentId: Self.job.id, date: "2026-12-10", start: "09:00", end: "17:00", breakMinutes: 0)
        let ics = Shift(employmentId: Self.job.id, date: "2026-12-11", start: "09:00", end: "17:00", breakMinutes: 0,
                        source: "ics", sourceUid: "file-uid")
        let otherCalendar = Shift(employmentId: Self.job.id, date: "2026-12-12", start: "09:00", end: "17:00", breakMinutes: 0,
                                  source: "calendar", sourceUid: "home/20261212T160000Z")
        let otherDevice = Shift(employmentId: Self.job.id, date: "2026-12-13", start: "09:00", end: "17:00", breakMinutes: 0,
                                source: "calendar", sourceUid: "phone/20261213T160000Z")
        let otherJob = Shift(employmentId: UUID(), date: "2026-12-14", start: "09:00", end: "17:00", breakMinutes: 0,
                             source: "calendar", sourceUid: "x/20261214T160000Z")
        var origins = first.origins
        origins[outside.id] = "work"
        origins[otherCalendar.id] = "personal"
        origins[otherJob.id] = "work"
        let diff = plan(["work": .events([])], existing: first.shifts + [outside, manual, ics, otherCalendar, otherDevice, otherJob], origins: origins)
        #expect(diff.retire.map(\.id) == first.shifts.map(\.id))
        #expect(diff.kept.contains { $0.contains("not selected") } && diff.kept.contains { $0.contains("another device") })
    }

    @Test func batchesHoldAtMostOneHundredShifts() {
        let shifts = (0..<250).map { _ in Shift(employmentId: Self.job.id, date: "2026-12-05", start: "09:00", end: "17:00", breakMinutes: 0) }
        #expect(CalendarImport.batches(shifts).map(\.count) == [100, 100, 50])
        #expect(CalendarImport.batches([]).isEmpty)
    }

    @Test func effectiveShiftsApplyQueuedDraftsAndRemovals() {
        let confirmed = Shift(employmentId: Self.job.id, date: "2026-12-05", start: "09:00", end: "17:00", breakMinutes: 0)
        var updated = confirmed
        updated.end = "18:00"
        let removed = Shift(employmentId: Self.job.id, date: "2026-12-06", start: "09:00", end: "17:00", breakMinutes: 0)
        var local = LocalWallet(wallet: Wallet(version: 1, accounts: [], entries: [], plans: Plans(shifts: [confirmed, removed])))
        _ = local.enqueue(Mutation(kind: .shift, shifts: [updated]))
        _ = local.enqueue(Mutation(kind: .retire, retire: .init(kind: .shift, id: removed.id)))
        #expect(local.effectiveShifts == [updated])
    }
}
