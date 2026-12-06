import Foundation
import Testing
@testable import Barya

struct WorkSessionTests {
    static let start = Date(timeIntervalSince1970: 1_796_500_800) // a fixed instant
    static func session(rate: Int64 = 2150, minutesPlanned: Double? = 480) -> WorkSession {
        WorkSession(employmentId: UUID(), employer: "Synthetic Grocer", rateCents: rate, timeZone: "America/Edmonton",
                    started: start, plannedEnd: minutesPlanned.map { start.addingTimeInterval($0 * 60) })
    }
    static func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    @Test func grossIsPaidMinutesTimesRateInExactMinorUnits() {
        let session = Self.session()
        // 95 × 2150 ÷ 60 = 3404.16…, rounded down to the cent.
        #expect(session.paidMinutes(at: Self.at(95)) == 95)
        #expect(session.grossCents(at: Self.at(95)) == 3404)
        // A partly worked minute is not counted.
        #expect(session.grossCents(at: Self.at(95.9)) == 3404)
        #expect(Self.session(rate: 1999).grossCents(at: Self.at(7)) == 233)
        #expect(session.expectedCents(at: Self.at(95)) == 17200)
        #expect(session.grossCents(at: Self.at(-5)) == 0)
    }

    @Test func breaksPauseAndResumeAreUnpaid() {
        var session = Self.session()
        session.pause(at: Self.at(240))
        #expect(session.isPaused)
        // An open break stops the paid clock.
        #expect(session.paidMinutes(at: Self.at(260)) == 240)
        #expect(session.timerReference(at: Self.at(260)) == Self.start)
        // Expected total assumes the break ends now and no further break is taken.
        #expect(session.expectedCents(at: Self.at(260)) == WorkSession.gross(minutes: 460, rateCents: 2150))
        session.resume(at: Self.at(270))
        #expect(!session.isPaused)
        #expect(session.paidMinutes(at: Self.at(480)) == 450)
        #expect(session.grossCents(at: Self.at(480)) == 16125)
        // The running clock shows paid time: it started 30 minutes late.
        #expect(session.timerReference(at: Self.at(300)) == Self.at(30))
        session.pause(at: Self.at(400))
        session.end(at: Self.at(410))
        #expect(session.ended == Self.at(410) && session.pauses.last?.end == Self.at(410))
        #expect(session.paidMinutes(at: Self.at(999)) == 370)
        // Pausing or resuming an ended session changes nothing.
        let ended = session
        session.resume(at: Self.at(500))
        session.pause(at: Self.at(500))
        #expect(session == ended)
    }

    @Test func overnightSessionBecomesAShiftOnItsStartDate() throws {
        var zone = Calendar(identifier: .gregorian)
        zone.timeZone = TimeZone(identifier: "America/Edmonton")!
        let start = try #require(zone.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 22, minute: 0)))
        var session = WorkSession(employmentId: UUID(), employer: "Night", rateCents: 2400, timeZone: "America/Edmonton",
                                  started: start, plannedEnd: start.addingTimeInterval(8 * 3600))
        session.pause(at: start.addingTimeInterval(4 * 3600))
        session.resume(at: start.addingTimeInterval(4 * 3600 + 47 * 60))
        session.end(at: start.addingTimeInterval(8 * 3600))
        #expect(session.paidMinutes(at: .distantFuture) == 433)
        #expect(session.grossCents(at: .distantFuture) == 17320)
        let draft = try #require(session.shiftDraft(replacing: nil))
        #expect(draft.date == "2026-12-04" && draft.start == "22:00" && draft.end == "06:00" && draft.breakMinutes == 47)
        #expect(draft.source == "manual" && draft.employmentId == session.employmentId)
    }

    @Test func draftsNeedWorkedTimeAndUpdateTheShiftTheyFollow() {
        var brief = Self.session()
        brief.end(at: Self.at(0.5))
        #expect(brief.shiftDraft(replacing: nil) == nil)
        let running = Self.session()
        #expect(running.shiftDraft(replacing: nil) == nil)

        let scheduled = Shift(employmentId: UUID(), date: "2026-12-05", start: "09:00", end: "17:00", breakMinutes: 30,
                              source: "calendar", sourceUid: "uid-1")
        var following = Self.session()
        following.shiftId = scheduled.id
        following.end(at: Self.at(120))
        let update = following.shiftDraft(replacing: scheduled)
        #expect(update?.id == scheduled.id && update?.source == "calendar" && update?.sourceUid == "uid-1")
        let unrelated = Shift(employmentId: UUID(), date: "2026-12-05", start: "09:00", end: "17:00", breakMinutes: 0)
        #expect(following.shiftDraft(replacing: unrelated)?.id != unrelated.id)
    }

    @Test func scheduleChangesMoveThePlannedEnd() throws {
        var session = Self.session()
        var shift = Shift(employmentId: session.employmentId, date: "2026-12-05", start: "09:00", end: "17:00", breakMinutes: 0)
        session.shiftId = shift.id
        shift.end = "18:30"
        let zone = try #require(TimeZone(identifier: "America/Edmonton"))
        let moved = session.rescheduled(with: shift)
        #expect(moved.plannedEnd == ShiftClock.interval(of: shift, in: zone)?.end)
        shift.end = "02:00"
        #expect(session.rescheduled(with: shift).plannedEnd == ShiftClock.interval(of: shift, in: zone)?.end)
        let overnight = try #require(ShiftClock.interval(of: shift, in: zone))
        #expect(overnight.duration == 17 * 3600, "\(overnight)")
        let removed = session.rescheduled(with: nil)
        #expect(removed.shiftId == nil && removed.plannedEnd == session.plannedEnd)
    }
}

struct SessionRecoveryTests {
    let now = WorkSessionTests.at(300)

    @Test func activitiesFollowThePersistedSession() {
        var session = WorkSessionTests.session()
        #expect(SessionRecovery.decide(nil, hasActivity: false, now: now) == .nothing)
        #expect(SessionRecovery.decide(nil, hasActivity: true, now: now) == .endOrphans)
        #expect(SessionRecovery.decide(session, hasActivity: true, now: now) == .refresh)
        // The system ended the activity (for example after eight hours) or the app was terminated before requesting one.
        #expect(SessionRecovery.decide(session, hasActivity: false, now: now) == .restart)
        session.end(at: WorkSessionTests.at(200))
        #expect(SessionRecovery.decide(session, hasActivity: true, now: now) == .endFinal)
        #expect(SessionRecovery.decide(session, hasActivity: false, now: now) == .nothing)
    }

    @Test func forgottenSessionsCloseWhenTheAppLastSawThem() {
        var session = WorkSessionTests.session()
        session.lastSeen = WorkSessionTests.at(500)
        // Still within four hours of the planned end: keep running.
        #expect(SessionRecovery.decide(session, hasActivity: true, now: WorkSessionTests.at(700)) == .refresh)
        #expect(SessionRecovery.decide(session, hasActivity: true, now: WorkSessionTests.at(900)) == .close(at: WorkSessionTests.at(500)))
        // Seen only before the planned end: close at the planned end.
        session.lastSeen = WorkSessionTests.at(100)
        #expect(SessionRecovery.decide(session, hasActivity: false, now: WorkSessionTests.at(900)) == .close(at: WorkSessionTests.at(480)))
        let open = WorkSessionTests.session(minutesPlanned: nil)
        #expect(SessionRecovery.decide(open, hasActivity: false, now: WorkSessionTests.at(15 * 60)) == .restart)
        #expect(SessionRecovery.decide(open, hasActivity: false, now: WorkSessionTests.at(17 * 60)) == .close(at: WorkSessionTests.start))
    }

    @Test func staleDateAndPrivacyShapeTheActivityState() {
        var session = WorkSessionTests.session()
        let now = WorkSessionTests.at(60)
        #expect(WorkSessionAttributes.ContentState.staleDate(for: session, at: now) == now.addingTimeInterval(15 * 60))
        #expect(WorkSessionAttributes.ContentState.staleDate(for: session, at: WorkSessionTests.at(470)) == WorkSessionTests.at(480))
        let shown = WorkSessionAttributes.ContentState(session, at: now, hideAmounts: false)
        #expect(shown.grossCents == 2150 && shown.expectedCents == 17200 && !shown.paused && shown.span != nil)
        let hidden = WorkSessionAttributes.ContentState(session, at: now, hideAmounts: true)
        #expect(hidden.grossCents == nil && hidden.expectedCents == nil && hidden.timerReference == shown.timerReference)
        session.pause(at: now)
        #expect(WorkSessionAttributes.ContentState.staleDate(for: session, at: now) == nil)
        #expect(WorkSessionAttributes.ContentState(session, at: now, hideAmounts: false).stoppedAt == now)
    }

    @Test func aSessionSurvivesTerminationThroughTheAppGroup() throws {
        let suite = "com.barya.ios.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var session = WorkSessionTests.session()
        session.pause(at: WorkSessionTests.at(30))
        defaults.set(try JSONEncoder().encode(session), forKey: LiveStore.sessionKey)
        let relaunched = LiveSessionController(defaults: defaults)
        #expect(relaunched.session == session)
        #expect(relaunched.session?.isPaused == true)
    }
}

struct AvailableBeforePaydayTests {
    static func forecast(points: [(String, String)], events: [String], opening: String = "100.00", comparison: String? = nil) throws -> Forecast {
        let rows = points.map { #"{"date":"\#($0.0)","balance":"\#($0.1)","change":"0.00"}"# }
        return try JSONDecoder().decode(Forecast.self, from: Data("""
            {"walletVersion":9,"calculationVersion":"cash-forecast-v1","currency":"CAD","anchorDate":"2026-12-05",
            "openingBalance":"\(opening)","endingBalance":"\(points.last?.1 ?? opening)","lowestBalance":"0.00",
            "points":[\(rows.joined(separator: ","))],"events":[\(events.joined(separator: ","))],"assumptions":[]
            \(comparison.map { ",\"comparison\":\($0)" } ?? "")}
            """.utf8))
    }

    static let points = [("2026-12-06", "80.00"), ("2026-12-07", "20.00"), ("2026-12-08", "50.00"),
                         ("2026-12-11", "950.00"), ("2026-12-12", "-5.00")]
    static let events = [TodayBriefTests.bill("60.00", "2026-12-07"), TodayBriefTests.paycheck(net: "938.62", regular: 2850, shifts: 6),
                         TodayBriefTests.bill("30.00", "2026-12-11"), TodayBriefTests.bill("955.00", "2026-12-12")]

    @Test func lowestBalanceRunsUntilPaydayWithoutItsDeposit() throws {
        let available = try #require(AvailableBeforePayday(try Self.forecast(points: Self.points, events: Self.events)))
        // On payday a bill clears; without the 938.62 deposit the day reads 11.38, below the 20.00 of the 7th.
        // The overdraft on the 12th falls after payday, so it is outside this instrument.
        #expect(available.cents == 1138 && available.lowestOn == "2026-12-11")
        #expect(available.payday == "2026-12-11" && available.horizon == "2026-12-11")
        #expect(available.bases == [.confirmed, .planned] && available.plannedCount == 2)
        #expect(available.basisLabel == "Posted cash and 2 planned bills")
        #expect(available.change == nil)
    }

    @Test func changeSinceTheReviewedForecastUsesTheSameWindow() throws {
        let comparison = """
            {"fromVersion":7,"endingBalance":"0.00","endingChange":"90.00","openingChange":"0.00","causes":[],"changes":[
            {"date":"2026-12-07","kind":"obligation","description":"Bill","before":"-50.00","after":"-60.00","change":"-10.00"},
            {"date":"2026-12-11","kind":"paycheck","description":"Pay","before":"838.62","after":"938.62","change":"100.00"}]}
            """
        let available = try #require(AvailableBeforePayday(try Self.forecast(points: Self.points, events: Self.events, comparison: comparison)))
        // Before: the 7th was 30.00 and payday without its 838.62 deposit was 21.38, so the low was 21.38.
        #expect(available.change == -1000 && available.reviewedVersion == 7)
    }

    @Test func withoutAPaychequeTheWholeForecastCounts() throws {
        let available = try #require(AvailableBeforePayday(try Self.forecast(points: Self.points, events: [TodayBriefTests.bill("60.00", "2026-12-07")])))
        #expect(available.payday == nil && available.cents == -500 && available.lowestOn == "2026-12-12")
        let today = try #require(AvailableBeforePayday(try Self.forecast(points: [("2026-12-06", "120.00")], events: [], opening: "100.00")))
        #expect(today.cents == 10000 && today.lowestOn == "2026-12-05")
    }
}

struct WidgetSnapshotTests {
    static func local(now: Date) throws -> (LocalWallet, Employment) {
        let job = Employment(name: "Synthetic Grocer", accountId: UUID(), rates: [.init(from: "2026-01-01", amount: "21.50")],
                             frequency: .biweekly, periodEnd: "2026-11-28", payDelayDays: 6)
        let zone = TimeZone(identifier: job.timezone)!
        let later = ShiftClock.day(now.addingTimeInterval(2 * 86400), in: zone)
        let past = ShiftClock.day(now.addingTimeInterval(-3 * 86400), in: zone)
        let soon = ShiftClock.day(now.addingTimeInterval(86400), in: zone)
        var plans = Plans()
        plans.employments = [job]
        plans.shifts = [
            Shift(employmentId: job.id, date: later, start: "09:00", end: "17:00", breakMinutes: 30),
            Shift(employmentId: job.id, date: past, start: "09:00", end: "17:00", breakMinutes: 30),
            Shift(employmentId: job.id, date: soon, start: "22:00", end: "06:00", breakMinutes: 30)
        ]
        return (LocalWallet(wallet: Wallet(version: 9, accounts: [], entries: [], plans: plans)), job)
    }

    @Test func snapshotCarriesOnlyWhatWidgetsShow() throws {
        let now = Date.now
        let (local, _) = try Self.local(now: now)
        let forecast = try AvailableBeforePaydayTests.forecast(points: AvailableBeforePaydayTests.points, events: AvailableBeforePaydayTests.events)
        let snapshot = WidgetSnapshot.make(forecast: forecast, local: local, now: now, hideAmounts: false)
        #expect(snapshot.shifts.count == 2 && snapshot.shifts[0].start < snapshot.shifts[1].start)
        #expect(snapshot.shifts.allSatisfy { $0.end > now && $0.employer == "Synthetic Grocer" })
        #expect(snapshot.paycheque == .init(payDate: "2026-12-11", employer: nil, netCents: 93862))
        #expect(snapshot.available == .init(through: "2026-12-11", cents: 1138))

        let json = try #require(String(data: JSONEncoder().encode(snapshot), encoding: .utf8))
        #expect(json.contains("\"netCents\":93862") && json.contains("\"cents\":1138") && json.contains("\"hideAmounts\":false"))
        #expect(!json.contains("token") && !json.contains("rateCents") && !json.contains("2150"))
        #expect(try JSONDecoder().decode(WidgetSnapshot.self, from: Data(json.utf8)) == snapshot)
    }

    @Test func privacyRemovesAmountsBeforeTheyAreSaved() throws {
        let now = Date.now
        let (local, _) = try Self.local(now: now)
        let forecast = try AvailableBeforePaydayTests.forecast(points: AvailableBeforePaydayTests.points, events: AvailableBeforePaydayTests.events)
        let hidden = WidgetSnapshot.make(forecast: forecast, local: local, now: now, hideAmounts: true)
        let json = try #require(String(data: JSONEncoder().encode(hidden), encoding: .utf8))
        #expect(!json.contains("netCents") && !json.contains("\"cents\"") && !json.contains("93862") && !json.contains("1138"))
        #expect(json.contains("\"hideAmounts\":true"))
        // Dates and shifts remain, so widgets still show time.
        #expect(hidden.paycheque?.payDate == "2026-12-11" && hidden.available?.through == "2026-12-11" && hidden.shifts.count == 2)
        #expect(FinancialSummary.spoken(hidden).contains("hidden by your privacy setting"))
        let shown = WidgetSnapshot.make(forecast: forecast, local: local, now: now, hideAmounts: false)
        #expect(FinancialSummary.spoken(shown).contains("$938.62") && FinancialSummary.spoken(shown).contains("estimated"))
        // Generation time alone is not a change worth reloading widgets for.
        var regenerated = shown
        regenerated.generated = now.addingTimeInterval(60)
        #expect(regenerated.content == shown.content && hidden.content != shown.content)
    }

    @Test func figuresSplitSignWholeAndCents() {
        let locale = Locale(identifier: "en_CA")
        #expect(FigureText.parts(-123456, code: "CAD", locale: locale) == .init(sign: "−", whole: "$1,234", fraction: ".56"))
        #expect(FigureText.parts(5, code: "CAD", signed: true, locale: locale) == .init(sign: "+", whole: "$0", fraction: ".05"))
        #expect(FigureText.plain(0, code: "CAD", signed: true, locale: locale) == "$0.00")
        #expect(FigureText.parts(123456, code: "CAD", locale: Locale(identifier: "fr_CA")).fraction.hasPrefix(","))
    }
}
