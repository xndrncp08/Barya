import SwiftUI

/// The pay period from its first day to the pay date, with shifts as segments: worked shifts are
/// filled, scheduled shifts outlined, and the pay date marked.
struct PayPeriodTrack: View {
    let paycheck: Forecast.Paycheck
    let shifts: [Shift]
    let zone: TimeZone
    let now: Date
    @Environment(\.onEnamel) private var onEnamel
    /// On copper enamel the instrument grey measures 3.9:1; the enamel tone reads about 9:1.
    private var labelTone: Color { onEnamel ? BaryaTokens.enamelInstrument : BaryaTokens.instrument }

    private struct Layout {
        let start: Date
        let periodEnd: Date
        let end: Date
        let payDay: Date
        let segments: [(interval: DateInterval, worked: Bool)]
        let days: [Date]
    }

    private var layout: Layout? {
        let calendar = ShiftClock.calendar(zone)
        guard let start = CivilDay.date(paycheck.periodStart, calendar: calendar),
              let lastDay = CivilDay.date(paycheck.periodEnd, calendar: calendar),
              let payDay = CivilDay.date(paycheck.payDate, calendar: calendar),
              let periodEnd = calendar.date(byAdding: .day, value: 1, to: lastDay),
              let end = calendar.date(byAdding: .day, value: 1, to: max(payDay, lastDay)) else { return nil }
        let segments = shifts.filter { $0.date >= paycheck.periodStart && $0.date <= paycheck.periodEnd }
            .compactMap { ShiftClock.interval(of: $0, in: zone) }
            .sorted { $0.start < $1.start }
            .map { (interval: $0, worked: $0.end <= now) }
        var days: [Date] = []
        var day = start
        while day < end {
            days.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return Layout(start: start, periodEnd: periodEnd, end: end, payDay: payDay, segments: segments, days: days)
    }

    var body: some View {
        if let layout {
            VStack(alignment: .leading, spacing: 8) {
                Canvas { context, size in draw(layout, in: &context, size: size) }
                    .frame(height: 42)
                    .padding(.horizontal, 8)
                    .background(BaryaTokens.surfaceRaised, in: .rect(cornerRadius: 10))
                ViewThatFits(in: .horizontal) {
                    HStack { dates(spaced: true) }
                    VStack(alignment: .leading, spacing: 2) { dates(spaced: false) }
                }
                .font(.caption2.monospaced())
                .foregroundStyle(labelTone)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { legend }
                    VStack(alignment: .leading, spacing: 4) { legend }
                }
                .font(.caption2)
                .foregroundStyle(labelTone)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary(layout))
            .accessibilityIdentifier("pay-period-track")
        }
    }

    private func summary(_ layout: Layout) -> String {
        let worked = layout.segments.filter(\.worked).count
        return "Pay period \(displayDay(paycheck.periodStart)) to \(displayDay(paycheck.periodEnd)), paid \(displayDay(paycheck.payDate)). "
            + "\(worked) \(worked == 1 ? "shift" : "shifts") worked, \(layout.segments.count - worked) scheduled."
    }

    private func draw(_ layout: Layout, in context: inout GraphicsContext, size: CGSize) {
        let span = layout.end.timeIntervalSince(layout.start)
        func x(_ date: Date) -> CGFloat { CGFloat(date.timeIntervalSince(layout.start) / span) * size.width }
        let mid = size.height / 2
        var base = Path()
        base.move(to: CGPoint(x: 0, y: mid))
        base.addLine(to: CGPoint(x: size.width, y: mid))
        context.stroke(base, with: .color(BaryaTokens.border), lineWidth: 1)
        for day in layout.days.dropFirst() {
            var tick = Path()
            let tall = day == layout.periodEnd
            tick.move(to: CGPoint(x: x(day), y: mid - (tall ? 14 : 3)))
            tick.addLine(to: CGPoint(x: x(day), y: mid + (tall ? 14 : 3)))
            context.stroke(tick, with: .color(tall ? BaryaTokens.instrument : BaryaTokens.border), lineWidth: 1)
        }
        for segment in layout.segments {
            let rect = CGRect(x: x(segment.interval.start), y: mid - 7, width: max(3, x(segment.interval.end) - x(segment.interval.start)), height: 14)
            let shape = Path(roundedRect: rect, cornerRadius: 2)
            if segment.worked {
                context.fill(shape, with: .color(BaryaTokens.positive))
            } else {
                context.fill(shape, with: .color(BaryaTokens.surface))
                context.stroke(shape, with: .color(BaryaTokens.text), lineWidth: 1)
            }
        }
        let pay = x(layout.payDay.addingTimeInterval(12 * 3600))
        var diamond = Path()
        diamond.move(to: CGPoint(x: pay, y: mid - 8))
        diamond.addLine(to: CGPoint(x: pay + 7, y: mid))
        diamond.addLine(to: CGPoint(x: pay, y: mid + 8))
        diamond.addLine(to: CGPoint(x: pay - 7, y: mid))
        diamond.closeSubpath()
        context.fill(diamond, with: .color(BaryaTokens.positive))
        if now > layout.start && now < layout.end {
            var marker = Path()
            marker.move(to: CGPoint(x: x(now), y: 0))
            marker.addLine(to: CGPoint(x: x(now), y: size.height))
            context.stroke(marker, with: .color(BaryaTokens.focus), lineWidth: 2)
        }
    }

    @ViewBuilder private func dates(spaced: Bool) -> some View {
        Text(shortDay(paycheck.periodStart)).fixedSize()
        if spaced { Spacer() }
        Text("Ends \(shortDay(paycheck.periodEnd))").fixedSize()
        if spaced { Spacer() }
        Text("Pay \(shortDay(paycheck.payDate))").fixedSize().foregroundStyle(BaryaTokens.positive)
    }

    @ViewBuilder private var legend: some View {
        glyph("Worked") { RoundedRectangle(cornerRadius: 2).fill(BaryaTokens.positive) }
        glyph("Scheduled") { RoundedRectangle(cornerRadius: 2).strokeBorder(BaryaTokens.text, lineWidth: 1) }
        glyph("Now") { Rectangle().fill(BaryaTokens.focus).frame(width: 2) }
        glyph("Pay date") { Image(systemName: "diamond.fill").resizable().foregroundStyle(BaryaTokens.positive) }
    }

    private func glyph<Mark: View>(_ title: String, @ViewBuilder mark: () -> Mark) -> some View {
        HStack(spacing: 4) {
            mark().frame(width: 10, height: 10)
            Text(title).fixedSize()
        }
    }
}

/// Hours, gross, deductions and net for one estimated paycheque, as one readout.
struct PayReadout: View {
    let paycheck: Forecast.Paycheck

    var body: some View {
        let gross = CostInTime.cents(paycheck.gross) ?? 0
        let net = CostInTime.cents(paycheck.net) ?? 0
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { cells(gross: gross, net: net) }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow { cell("Hours") { hours }; cell("Gross") { Figure(gross, scale: .emphasis) } }
                GridRow { cell("Deductions") { Figure(net - gross, scale: .emphasis) }; cell("Net") { Figure(net, scale: .emphasis, tone: BaryaTokens.positive) } }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pay-readout")
    }

    @ViewBuilder private func cells(gross: Int64, net: Int64) -> some View {
        cell("Hours") { hours }
        cell("Gross") { Figure(gross, scale: .emphasis) }
        cell("Deductions") { Figure(net - gross, scale: .emphasis) }
        cell("Net") { Figure(net, scale: .emphasis, tone: BaryaTokens.positive) }
    }

    private var hours: some View {
        Text(CostInTime.hours(Int64(paycheck.regularMinutes + paycheck.overtimeMinutes)))
            .font(.headline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
    }

    private func cell<Value: View>(_ title: String, @ViewBuilder value: () -> Value) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            InstrumentLabel(title)
            value()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Starts, pauses and ends the device's work session, and offers its shift draft for confirmation.
struct WorkSessionPanel: View {
    let store: WalletStore
    let employment: Employment?
    @State private var starting = false
    @State private var confirmingEnd = false
    @State private var feedback = 0
    @AppStorage(LiveStore.hideAmountsKey, store: LiveStore.defaults) private var hideAmounts = false
    private var live: LiveSessionController { LiveSessionController.shared }

    var body: some View {
        Group {
            if let session = live.session {
                if session.isRunning { running(session) } else { ended(session) }
            } else {
                idle
            }
        }
        .sheet(isPresented: $starting) {
            if let employment {
                StartSessionSheet(employment: employment) { end in
                    if live.start(employment, plannedEnd: end) { feedback += 1 }
                }
                .orbitalSheet()
            }
        }
        .confirmationDialog("Record this session as a shift?", isPresented: $confirmingEnd, titleVisibility: .visible) {
            Button("Record shift draft") { finish(record: true) }.accessibilityIdentifier("record-shift-draft")
            Button("End without recording", role: .destructive) { finish(record: false) }.accessibilityIdentifier("skip-shift-draft")
        } message: {
            Text(draftSummary ?? "")
        }
        .sensoryFeedback(.success, trigger: feedback)
        .sensoryFeedback(.impact(weight: .light), trigger: live.session?.isPaused)
        // Crossing the planned end is a threshold worth feeling.
        .sensoryFeedback(.warning, trigger: live.pastPlannedEnd) { _, crossed in crossed }
        .alert("Work session", isPresented: Binding(get: { live.problem != nil }, set: { if !$0 { live.problem = nil } })) {
            Button("OK", role: .cancel) { live.problem = nil }
        } message: {
            Text(live.problem ?? "")
        }
    }

    @ViewBuilder private var idle: some View {
        if let employment, LiveSessionController.hourlyCents(employment, on: ledgerDay(.now)) != nil {
            let scheduled = LiveSessionController.shiftNow(for: employment, in: store.local.effectiveShifts, at: .now)
            VStack(alignment: .leading, spacing: 10) {
                if let scheduled {
                    Button {
                        if live.start(employment, plannedEnd: scheduled.interval.end, following: scheduled.shift) { feedback += 1 }
                    } label: {
                        Label("Start \(scheduled.shift.start)–\(scheduled.shift.end) shift", systemImage: "play.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(BaryaTokens.accent)
                    .foregroundStyle(BaryaTokens.onAccent)
                    .accessibilityIdentifier("start-shift-session")
                }
                // Bordered styles keep each button's tap its own inside a list row.
                Button { starting = true } label: {
                    Label(scheduled == nil ? "Start work session" : "Start a different session", systemImage: "clock")
                }
                .buttonStyle(SecondaryAction())
                .accessibilityIdentifier("start-session")
                .accessibilityHint("Times paid minutes and shows them on the Lock Screen and in the Dynamic Island.")
            }
            .padding(.vertical, 4)
        } else {
            Text("Work sessions time hourly pay. Choose an hourly employer to start one.")
                .font(.subheadline).foregroundStyle(BaryaTokens.muted)
        }
    }

    private func running(_ session: WorkSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.employer).font(.headline)
                    SessionStatus(state: .init(session, at: .now, hideAmounts: false)).font(.caption).foregroundStyle(BaryaTokens.instrument)
                }
                Spacer()
                UnitTag(session.isPaused ? "Break" : "Live", tone: session.isPaused ? BaryaTokens.warning : BaryaTokens.focus)
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let state = WorkSessionAttributes.ContentState(session, at: context.date, hideAmounts: false)
                VStack(alignment: .leading, spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .lastTextBaseline) { clock(state); Spacer(minLength: 12); gross(state, session) }
                        VStack(alignment: .leading, spacing: 8) { clock(state); gross(state, session) }
                    }
                    SessionProgress(state: state).tint(BaryaTokens.focus)
                    HStack {
                        InstrumentLabel("Remaining")
                        SessionRemaining(state: state).font(.footnote.weight(.medium))
                        Spacer()
                        if let end = session.plannedEnd {
                            Text("Ends \(end.formatted(date: .omitted, time: .shortened))").font(.footnote.monospacedDigit())
                                .foregroundStyle(BaryaTokens.instrument)
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                if session.isPaused {
                    Button("Resume", systemImage: "play.fill") { live.resume() }
                        .accessibilityIdentifier("resume-session")
                } else {
                    Button("Break", systemImage: "pause.fill") { live.pause() }
                        .accessibilityIdentifier("pause-session")
                }
                Button("End session", systemImage: "stop.fill") { requestEnd(session) }
                    .accessibilityIdentifier("end-session")
            }
            .buttonStyle(.bordered)
            Label(hideAmounts ? "Lock Screen shows time and progress only." : "Lock Screen shows time, progress and est. gross.",
                  systemImage: hideAmounts ? "eye.slash" : "lock")
                .font(.caption).foregroundStyle(BaryaTokens.muted)
                .accessibilityIdentifier("lock-screen-privacy")
        }
        .padding(.vertical, 4)
    }

    private func clock(_ state: WorkSessionAttributes.ContentState) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            InstrumentLabel("Paid time")
            SessionClock(state: state).font(.system(.largeTitle, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.5)
        }
    }

    private func gross(_ state: WorkSessionAttributes.ContentState, _ session: WorkSession) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            InstrumentLabel("est. gross")
            Figure(state.grossCents ?? 0, code: session.currency, scale: .section)
            if let expected = state.expectedCents {
                Text("of \(FigureText.plain(expected, code: session.currency)) expected").font(.caption.monospacedDigit())
                    .foregroundStyle(BaryaTokens.instrument)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func ended(_ session: WorkSession) -> some View {
        let end = session.ended ?? .now
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(session.employer).font(.headline)
                Spacer()
                UnitTag("Ended")
            }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    InstrumentLabel("Paid time")
                    Text(CostInTime.hours(session.paidMinutes(at: end))).font(.title2.weight(.semibold)).monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    InstrumentLabel("est. gross")
                    Figure(session.grossCents(at: end), code: session.currency, scale: .section)
                }
            }
            .accessibilityElement(children: .combine)
            Text("Ended \(end.formatted(date: .abbreviated, time: .shortened)). Record it as a shift to include it in estimated pay.")
                .font(.caption).foregroundStyle(BaryaTokens.muted)
            HStack(spacing: 10) {
                Button("Review shift draft", systemImage: "square.and.pencil") { requestEnd(session) }
                    .accessibilityIdentifier("review-shift-draft")
                Button("Discard", systemImage: "xmark", role: .destructive) { live.resolve() }
                    .accessibilityIdentifier("discard-session")
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }

    private var existingShift: Shift? {
        store.local.effectiveShifts.first { $0.id == live.session?.shiftId }
    }

    /// The shift that ending now would offer, or nil when there is nothing worth recording.
    private func previewDraft(_ session: WorkSession) -> (session: WorkSession, shift: Shift)? {
        var ending = session
        ending.end(at: .now)
        guard store.wallet != nil, let shift = ending.shiftDraft(replacing: existingShift) else { return nil }
        return (ending, shift)
    }

    private var draftSummary: String? {
        guard let session = live.session, let draft = previewDraft(session) else { return nil }
        let paid = CostInTime.hours(draft.session.paidMinutes(at: draft.session.ended ?? .now))
        let unpaid = draft.shift.breakMinutes == 0 ? "no unpaid break" : "\(draft.shift.breakMinutes) min unpaid break"
        let replaces = draft.shift.id == session.shiftId ? " It updates the recorded shift" : " It joins your sync queue as a manual shift"
        return "\(paid) paid on \(displayDay(draft.shift.date)), \(draft.shift.start) to \(draft.shift.end) with \(unpaid)."
            + replaces + " and changes estimated pay once it syncs."
    }

    private func requestEnd(_ session: WorkSession) {
        if previewDraft(session) == nil {
            finish(record: false)
        } else {
            confirmingEnd = true
        }
    }

    private func finish(record: Bool) {
        if live.session?.isRunning == true { live.end() }
        guard let ended = live.session else { return }
        if record, let shift = ended.shiftDraft(replacing: existingShift), store.enqueue(Mutation(kind: .shift, shifts: [shift])) {
            Task { await store.sync() }
        }
        live.resolve()
        feedback += 1
    }
}

/// Chooses the planned end before a session starts.
struct StartSessionSheet: View {
    let employment: Employment
    let start: (Date?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var hasEnd = true
    @State private var plannedEnd = StartSessionSheet.defaultEnd()

    static func defaultEnd(now: Date = .now) -> Date {
        let later = now.addingTimeInterval(8 * 3600)
        let quarter = TimeInterval(15 * 60)
        return Date(timeIntervalSinceReferenceDate: (later.timeIntervalSinceReferenceDate / quarter).rounded() * quarter)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Employer", value: employment.name)
                    if let rate = LiveSessionController.hourlyCents(employment, on: ledgerDay(.now)) {
                        LabeledContent("Rate today") {
                            HStack(spacing: 4) {
                                Figure(rate)
                                Text("/ h").font(.caption.monospaced()).foregroundStyle(BaryaTokens.instrument)
                            }
                        }
                    }
                    Toggle("Planned end", isOn: $hasEnd)
                    if hasEnd {
                        DatePicker("Ends", selection: $plannedEnd, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                    }
                } footer: {
                    Text("Barya times paid minutes on this iPhone. Take a break to pause unpaid time. When you end the session you can record it as a shift.")
                }
            }
            .navigationTitle("Start work session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") {
                        start(hasEnd ? plannedEnd : nil)
                        dismiss()
                    }
                    .accessibilityIdentifier("confirm-start-session")
                }
            }
        }
    }
}
