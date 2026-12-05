import ActivityKit
import Foundation
import Observation
import WidgetKit

extension WorkSessionAttributes.ContentState {
    /// The activity state for a session. Amounts are left out entirely when the privacy setting hides them.
    init(_ session: WorkSession, at now: Date, hideAmounts: Bool) {
        self.init(
            started: session.started,
            timerReference: session.timerReference(at: now),
            stoppedAt: session.isPaused ? session.pauses.last?.start : session.ended,
            plannedEnd: session.plannedEnd,
            paused: session.isPaused,
            ended: session.ended != nil,
            grossCents: hideAmounts ? nil : session.grossCents(at: now),
            expectedCents: hideAmounts ? nil : session.expectedCents(at: now),
            asOf: now
        )
    }

    /// When the shown estimate should be marked out of date: a few refresh intervals after it was made while
    /// working, or at the planned end, whichever is first. Paused and ended states do not go stale.
    static func staleDate(for session: WorkSession, at now: Date) -> Date? {
        guard session.isRunning, !session.isPaused else { return nil }
        let estimate = now.addingTimeInterval(LiveSessionController.refreshInterval * 3)
        guard let plannedEnd = session.plannedEnd, plannedEnd > now else { return estimate }
        return min(estimate, plannedEnd)
    }
}

/// Runs at most one work session on this device, keeps it in the App Group so it survives termination,
/// and mirrors it to a Live Activity. The activity is updated on state changes and otherwise at most
/// once per refresh interval; the clocks it shows are drawn by the system.
@Observable
final class LiveSessionController {
    static let shared = LiveSessionController()
    static let refreshInterval: TimeInterval = 5 * 60

    private(set) var session: WorkSession?
    /// True once a running session passes its planned end.
    private(set) var pastPlannedEnd = false
    var problem: String?
    private var lastPush: Date?
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = LiveStore.defaults) {
        self.defaults = defaults
        #if DEBUG
        if ProcessInfo.processInfo.environment["BARYA_RESET_LIVE"] == "1" {
            for key in [LiveStore.sessionKey, LiveStore.hideAmountsKey, LiveStore.snapshotKey] { defaults?.removeObject(forKey: key) }
        }
        #endif
        session = defaults?.data(forKey: LiveStore.sessionKey).flatMap { try? JSONDecoder().decode(WorkSession.self, from: $0) }
    }

    /// The recorded shift in progress or starting within the next hour, which a session can follow.
    static func shiftNow(for employment: Employment, in shifts: [Shift], at now: Date) -> (shift: Shift, interval: DateInterval)? {
        let zone = TimeZone(identifier: employment.timezone) ?? .current
        return shifts.filter { $0.employmentId == employment.id }
            .compactMap { shift in ShiftClock.interval(of: shift, in: zone).map { (shift, $0) } }
            .filter { $0.1.end > now && $0.1.start.timeIntervalSince(now) <= 3600 }
            .min { $0.1.start < $1.1.start }
    }

    /// The hourly rate in effect today, in minor units, or nil for salaried terms.
    static func hourlyCents(_ employment: Employment, on day: String) -> Int64? {
        guard employment.payType == .hourly, let rate = employment.rate(on: day) else { return nil }
        return CostInTime.cents(rate)
    }

    @discardableResult
    func start(_ employment: Employment, plannedEnd: Date?, following shift: Shift? = nil, at now: Date = .now) -> Bool {
        guard session == nil else {
            problem = "End the current work session before starting another."
            return false
        }
        guard let rate = Self.hourlyCents(employment, on: ledgerDay(now)) else {
            problem = "Work sessions estimate hourly pay. Salaried terms are not timed."
            return false
        }
        var started = now
        #if DEBUG
        if let minutes = ProcessInfo.processInfo.environment["BARYA_SESSION_BACKDATE_MINUTES"].flatMap(Double.init), shift == nil {
            started = now.addingTimeInterval(-minutes * 60)
        }
        #endif
        let next = WorkSession(employmentId: employment.id, employer: employment.name, rateCents: rate, timeZone: employment.timezone,
                               started: started, plannedEnd: plannedEnd.flatMap { $0 > started ? $0 : nil }, shiftId: shift?.id,
                               lastSeen: now)
        guard save(next) else { return false }
        pastPlannedEnd = false
        push(at: now)
        return true
    }

    func pause(at now: Date = .now) { change(at: now) { $0.pause(at: now) } }
    func resume(at now: Date = .now) { change(at: now) { $0.resume(at: now) } }
    func end(at now: Date = .now) { change(at: now) { $0.end(at: now) } }

    /// Forgets an ended session once the person has decided about its shift draft.
    func resolve() {
        guard session?.ended != nil else { return }
        defaults?.removeObject(forKey: LiveStore.sessionKey)
        session = nil
        pastPlannedEnd = false
    }

    /// Ends the session and its activity at once, as when signing out.
    func discard() {
        defaults?.removeObject(forKey: LiveStore.sessionKey)
        session = nil
        Self.end { _ in true }
    }

    /// Reconciles the saved session with Live Activities after launch or a return to the foreground.
    func recover(at now: Date = .now) {
        let current = session?.id
        let hasActivity = Activity<WorkSessionAttributes>.activities.contains { $0.attributes.sessionId == current }
        Self.end { $0.sessionId != current }
        switch SessionRecovery.decide(session, hasActivity: hasActivity, now: now) {
        case .refresh, .restart, .endFinal:
            push(at: now)
        case .close(let at):
            change(at: now) { $0.end(at: at) }
        case .endOrphans, .nothing:
            break
        }
    }

    /// Called while the app is active: records that the session was seen and refreshes the estimate when due.
    func tick(at now: Date = .now) {
        guard let session, session.isRunning else { return }
        let crossed = session.plannedEnd.map { now >= $0 } ?? false
        if crossed != pastPlannedEnd {
            pastPlannedEnd = crossed
            push(at: now)
        } else if !session.isPaused, lastPush.map({ now.timeIntervalSince($0) >= Self.refreshInterval }) ?? true {
            push(at: now)
        }
    }

    /// Records when Barya last saw the session running, before the app leaves the foreground.
    func markSeen(at now: Date = .now) {
        guard var next = session, next.isRunning else { return }
        next.lastSeen = now
        save(next)
    }

    /// Follows a schedule change made on another device to the shift this session tracks.
    func reschedule(with shifts: [Shift], at now: Date = .now) {
        guard let session, session.shiftId != nil else { return }
        let next = session.rescheduled(with: shifts.first { $0.id == session.shiftId })
        guard next != session, save(next) else { return }
        push(at: now)
    }

    /// Re-renders the activity after the privacy setting changes.
    func privacyChanged(at now: Date = .now) {
        if session != nil { push(at: now) }
    }

    private func change(at now: Date, _ update: (inout WorkSession) -> Void) {
        guard var next = session else { return }
        update(&next)
        guard next != session, save(next) else { return }
        push(at: now)
    }

    @discardableResult
    private func save(_ next: WorkSession) -> Bool {
        guard let data = try? JSONEncoder().encode(next) else { return false }
        defaults?.set(data, forKey: LiveStore.sessionKey)
        session = next
        return true
    }

    private func push(at now: Date) {
        guard let session else { return }
        lastPush = now
        let state = WorkSessionAttributes.ContentState(session, at: now, hideAmounts: LiveStore.hideAmounts)
        let content = ActivityContent(state: state, staleDate: WorkSessionAttributes.ContentState.staleDate(for: session, at: now))
        let id = session.id
        let exists = Activity<WorkSessionAttributes>.activities.contains { $0.attributes.sessionId == id }
        if session.ended != nil {
            Self.end(content, dismissal: .after(now.addingTimeInterval(30 * 60))) { $0.sessionId == id }
        } else if exists {
            Task {
                for activity in Activity<WorkSessionAttributes>.activities where activity.attributes.sessionId == id {
                    await activity.update(content)
                }
            }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            let attributes = WorkSessionAttributes(sessionId: session.id, employer: session.employer, currency: session.currency)
            // The session runs and is timed in the app even when the system declines an activity.
            _ = try? Activity.request(attributes: attributes, content: content)
        }
    }
}

extension LiveSessionController {
    /// Ends matching activities. They are looked up inside the task, so no activity object crosses actors.
    fileprivate static func end(_ content: ActivityContent<WorkSessionAttributes.ContentState>? = nil,
                                dismissal: ActivityUIDismissalPolicy = .immediate,
                                where match: @escaping @Sendable (WorkSessionAttributes) -> Bool) {
        Task {
            for activity in Activity<WorkSessionAttributes>.activities where match(activity.attributes) {
                await activity.end(content, dismissalPolicy: dismissal)
            }
        }
    }
}

extension WidgetSnapshot {
    /// What widgets show, from the forecast and the plans this device holds, with the privacy setting applied.
    static func make(forecast: Forecast?, local: LocalWallet, now: Date, hideAmounts: Bool) -> WidgetSnapshot {
        let employments = Dictionary(local.effectiveEmployments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shifts = local.effectiveShifts.compactMap { shift -> UpcomingShift? in
            guard let job = employments[shift.employmentId],
                  let interval = ShiftClock.interval(of: shift, in: TimeZone(identifier: job.timezone) ?? .current),
                  interval.end > now else { return nil }
            return UpcomingShift(employer: job.name, start: interval.start, end: interval.end)
        }
        .sorted { $0.start < $1.start }
        let pay = forecast?.events.first { $0.kind == "paycheck" }
        let available = forecast.flatMap(AvailableBeforePayday.init)
        let snapshot = WidgetSnapshot(
            generated: now,
            currency: forecast?.currency.rawValue ?? "CAD",
            hideAmounts: hideAmounts,
            shifts: Array(shifts.prefix(4)),
            paycheque: pay.map { .init(payDate: $0.date, employer: $0.paycheck.flatMap { employments[$0.employmentId]?.name },
                                       netCents: CostInTime.cents($0.amount)) },
            available: available.map { .init(through: $0.payday, cents: $0.cents) }
        )
        return snapshot.applyingPrivacy(hideAmounts)
    }
}

extension WalletStore {
    /// Writes the widget snapshot from a fresh CAD forecast and reloads widget timelines only when it changed.
    func refreshWidgets(now: Date = .now) async {
        guard session != nil, wallet != nil else { return }
        guard let forecast = try? await forecast(ForecastRequest(currency: .CAD, anchorDate: ledgerDay(now), days: 60)) else { return }
        let snapshot = WidgetSnapshot.make(forecast: forecast, local: local, now: now, hideAmounts: LiveStore.hideAmounts)
        if LiveStore.save(snapshot) { WidgetCenter.shared.reloadAllTimelines() }
    }

    /// Removes cached widget figures, as on sign-out.
    static func clearWidgets() {
        LiveStore.defaults?.removeObject(forKey: LiveStore.snapshotKey)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
