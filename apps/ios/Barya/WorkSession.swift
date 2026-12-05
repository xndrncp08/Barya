import Foundation

/// A work session timed on this device. Times are absolute instants, so overnight and daylight-saving
/// shifts measure the time actually worked. Pauses are unpaid.
nonisolated struct WorkSession: Codable, Equatable, Sendable, Identifiable {
    struct Pause: Codable, Equatable, Sendable {
        var start: Date
        var end: Date?
    }

    var id = UUID()
    var employmentId: UUID
    var employer: String
    var currency = "CAD"
    /// The hourly rate in minor units.
    var rateCents: Int64
    var timeZone = TimeZone.current.identifier
    var started: Date
    var plannedEnd: Date?
    var pauses: [Pause] = []
    var ended: Date?
    /// The recorded shift this session follows, when it was started from one.
    var shiftId: UUID?
    /// The last moment the app saw this session running, used to close one abandoned while the app was gone.
    var lastSeen: Date?

    var isRunning: Bool { ended == nil }
    var isPaused: Bool { ended == nil && pauses.last.map { $0.end == nil } == true }

    private func stop(_ now: Date) -> Date { max(started, ended ?? now) }

    /// Unpaid seconds inside the session up to `now`.
    func unpaidSeconds(at now: Date) -> Int64 {
        let stop = stop(now)
        return pauses.reduce(0) { total, pause in
            let from = max(pause.start, started), to = min(pause.end ?? stop, stop)
            return total + max(0, Int64(to.timeIntervalSince(from)))
        }
    }

    func paidSeconds(at now: Date) -> Int64 {
        max(0, Int64(stop(now).timeIntervalSince(started)) - unpaidSeconds(at: now))
    }

    /// Whole paid minutes; a partly worked minute is not counted.
    func paidMinutes(at now: Date) -> Int64 { paidSeconds(at: now) / 60 }

    /// Estimated gross in minor units: paid minutes × hourly rate ÷ 60, rounded down to the cent.
    func grossCents(at now: Date) -> Int64 { Self.gross(minutes: paidMinutes(at: now), rateCents: rateCents) }

    static func gross(minutes: Int64, rateCents: Int64) -> Int64 { minutes * rateCents / 60 }

    /// Gross at the planned end if no further pause is taken. An open pause is counted until `now`.
    func expectedCents(at now: Date) -> Int64? {
        guard let plannedEnd else { return nil }
        if ended != nil { return grossCents(at: now) }
        var projected = self
        if isPaused { projected.pauses[projected.pauses.count - 1].end = now }
        projected.ended = max(plannedEnd, now)
        return projected.grossCents(at: now)
    }

    /// The instant a running clock would have started from to show the paid time now. It moves only when a pause ends.
    func timerReference(at now: Date) -> Date {
        let reference = isPaused ? pauses[pauses.count - 1].start : (ended ?? now)
        return reference.addingTimeInterval(-TimeInterval(paidSeconds(at: reference)))
    }

    mutating func pause(at now: Date) {
        guard isRunning, !isPaused else { return }
        pauses.append(Pause(start: max(now, started)))
    }

    mutating func resume(at now: Date) {
        guard isPaused else { return }
        pauses[pauses.count - 1].end = max(now, pauses[pauses.count - 1].start)
    }

    mutating func end(at now: Date) {
        guard isRunning else { return }
        let stop = max(now, started)
        if isPaused { pauses[pauses.count - 1].end = stop }
        ended = stop
    }

    /// The scheduled end when the shift this session follows changes or is removed on another device.
    func rescheduled(with shift: Shift?) -> WorkSession {
        guard shiftId != nil, isRunning else { return self }
        var next = self
        guard let shift else {
            next.shiftId = nil
            return next
        }
        next.plannedEnd = ShiftClock.interval(of: shift, in: TimeZone(identifier: timeZone) ?? .current)?.end ?? plannedEnd
        return next
    }

    /// A shift for the worked time, or nil when under a minute or longer than a day. A session started from
    /// a recorded shift updates that shift rather than adding another.
    func shiftDraft(replacing existing: Shift?) -> Shift? {
        guard let ended, ended.timeIntervalSince(started) < 24 * 3600 else { return nil }
        let zone = TimeZone(identifier: timeZone) ?? .current
        let start = ShiftClock.clock(started, in: zone), end = ShiftClock.clock(ended, in: zone)
        guard start != end, paidMinutes(at: ended) > 0 else { return nil }
        let breakMinutes = Int(min(720, (unpaidSeconds(at: ended) + 30) / 60))
        var shift = Shift(employmentId: employmentId, date: ShiftClock.day(started, in: zone), start: start, end: end, breakMinutes: breakMinutes)
        if let existing, existing.id == shiftId {
            shift.id = existing.id
            shift.source = existing.source
            shift.sourceUid = existing.sourceUid
        }
        return shift
    }
}

/// Civil dates and clock times of shifts in their employment's time zone.
nonisolated enum ShiftClock {
    static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    static func day(_ date: Date, in zone: TimeZone) -> String {
        let parts = calendar(zone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func clock(_ date: Date, in zone: TimeZone) -> String {
        let parts = calendar(zone).dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// The instants a shift starts and ends. An end at or before the start is on the next day.
    static func interval(of shift: Shift, in zone: TimeZone) -> DateInterval? {
        let day = shift.date.split(separator: "-").compactMap { Int($0) }
        let start = shift.start.split(separator: ":").compactMap { Int($0) }
        let end = shift.end.split(separator: ":").compactMap { Int($0) }
        let calendar = calendar(zone)
        guard day.count == 3, start.count == 2, end.count == 2,
              let from = calendar.date(from: DateComponents(year: day[0], month: day[1], day: day[2], hour: start[0], minute: start[1])),
              var to = calendar.date(from: DateComponents(year: day[0], month: day[1], day: day[2], hour: end[0], minute: end[1])) else {
            return nil
        }
        if to <= from { to = calendar.date(byAdding: .day, value: 1, to: to) ?? to }
        return DateInterval(start: from, end: to)
    }
}

/// What to do with a persisted session and any Live Activity when Barya launches or returns.
nonisolated enum SessionRecovery {
    enum Action: Equatable {
        /// No session: end activities left behind.
        case endOrphans
        /// The session ended: end its activity with the final state.
        case endFinal
        /// Running with an activity: refresh it.
        case refresh
        /// Running without an activity (ended by the system or never started): request a new one.
        case restart
        /// Running far past its planned end with Barya gone: end it when the app last saw it, for review.
        case close(at: Date)
        case nothing
    }

    /// How long past the planned end a session may run before it is treated as forgotten.
    static let grace: TimeInterval = 4 * 3600
    /// The longest a session without a planned end may run unattended.
    static let unplannedLimit: TimeInterval = 16 * 3600

    static func decide(_ session: WorkSession?, hasActivity: Bool, now: Date) -> Action {
        guard let session else { return hasActivity ? .endOrphans : .nothing }
        if session.ended != nil { return hasActivity ? .endFinal : .nothing }
        let limit = session.plannedEnd.map { $0.addingTimeInterval(grace) } ?? session.started.addingTimeInterval(unplannedLimit)
        if now > limit {
            let seen = session.lastSeen ?? session.started
            return .close(at: min(max(seen, session.plannedEnd ?? seen), now))
        }
        return hasActivity ? .refresh : .restart
    }
}
