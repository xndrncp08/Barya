import SwiftUI
import WidgetKit

// MARK: - Work session Live Activity

/// The paid-time clock, drawn and advanced by the system without app updates.
struct SessionClock: View {
    let state: WorkSessionAttributes.ContentState

    var body: some View {
        Text(timerInterval: state.timerReference...Date.distantFuture, pauseTime: state.stoppedAt, countsDown: false, showsHours: true)
            .monospacedDigit()
    }
}

/// Time left until the planned end, drawn by the system.
struct SessionRemaining: View {
    let state: WorkSessionAttributes.ContentState

    var body: some View {
        if let span = state.span, !state.ended {
            Text(timerInterval: span, countsDown: true, showsHours: true).monospacedDigit()
        } else {
            Text(state.ended ? "Ended" : "No planned end")
        }
    }
}

struct SessionProgress: View {
    let state: WorkSessionAttributes.ContentState

    var body: some View {
        if let span = state.span {
            if state.ended {
                ProgressView(value: 1).progressViewStyle(.linear)
            } else {
                ProgressView(timerInterval: span, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.linear)
            }
        }
    }
}

struct SessionStatus: View {
    let state: WorkSessionAttributes.ContentState

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: state.ended ? "checkmark.circle" : state.paused ? "pause.circle" : "clock").accessibilityHidden(true)
            Text(state.ended ? "Ended" : state.paused ? "On break" : "Working")
        }
    }
}

/// Estimated gross so far and expected total, or nothing at all when amounts are hidden.
struct SessionAmounts: View {
    let state: WorkSessionAttributes.ContentState
    let currency: String
    var isStale = false

    var body: some View {
        if let gross = state.grossCents {
            VStack(alignment: .trailing, spacing: 2) {
                Figure(gross, code: currency, scale: .emphasis)
                Text(isStale ? "est. gross as of \(state.asOf.formatted(date: .omitted, time: .shortened))" : "est. gross")
                    .font(.caption2).foregroundStyle(BaryaTokens.muted)
                if let expected = state.expectedCents {
                    Text("of \(FigureText.plain(expected, code: currency)) expected")
                        .font(.caption2.monospacedDigit()).foregroundStyle(BaryaTokens.muted)
                }
            }
        }
    }
}

/// The Lock Screen presentation, also shown in Barya's privacy settings as a preview.
struct SessionLockScreenView: View {
    let employer: String
    let currency: String
    let state: WorkSessionAttributes.ContentState
    var isStale = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(employer).font(.subheadline.weight(.semibold)).lineLimit(1)
                    SessionStatus(state: state).font(.caption).foregroundStyle(BaryaTokens.muted)
                }
                Spacer(minLength: 8)
                SessionAmounts(state: state, currency: currency, isStale: isStale)
            }
            HStack(alignment: .lastTextBaseline) {
                SessionClock(state: state).font(.system(size: 34, weight: .semibold)).foregroundStyle(BaryaTokens.text)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text("Remaining").font(.caption2).foregroundStyle(BaryaTokens.muted)
                    SessionRemaining(state: state).font(.subheadline.weight(.medium)).multilineTextAlignment(.trailing)
                }
            }
            SessionProgress(state: state).tint(BaryaTokens.focus)
            if isStale && !state.ended {
                Text("Open Barya to refresh this session.").font(.caption2).foregroundStyle(BaryaTokens.muted)
            }
        }
        .padding(16)
        .foregroundStyle(BaryaTokens.text)
    }
}

// MARK: - Widgets

enum BaryaWidgetKind: String, CaseIterable {
    case shifts, paycheque, available, payday
}

/// Every Barya widget's content for one family, read from the cached snapshot only.
struct BaryaWidgetView: View {
    let kind: BaryaWidgetKind
    let snapshot: WidgetSnapshot?
    let family: WidgetFamily
    let date: Date

    var body: some View {
        if let snapshot {
            content(snapshot)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("Barya").font(.caption.weight(.semibold))
                Text("Open Barya to sync").font(.caption2)
            }
        }
    }

    @ViewBuilder private func content(_ snapshot: WidgetSnapshot) -> some View {
        switch (kind, family) {
        case (.shifts, .accessoryInline):
            if let next = snapshot.shifts(after: date).first {
                Label("Shift \(next.start.formatted(.dateTime.weekday(.abbreviated).hour().minute()))", systemImage: "briefcase")
            } else {
                Label("No shifts scheduled", systemImage: "briefcase")
            }
        case (.shifts, .accessoryRectangular), (.shifts, .accessoryCircular):
            AccessoryShift(shift: snapshot.shifts(after: date).first, family: family)
        case (.shifts, _):
            ShiftsCard(shifts: Array(snapshot.shifts(after: date).prefix(family == .systemSmall ? 1 : 3)), date: date, small: family == .systemSmall)
        case (.payday, .accessoryInline):
            if let pay = snapshot.paycheque, let days = CivilDay.days(until: pay.payDate, from: date) {
                Label(days == 0 ? "Payday today" : "Payday in \(days) d", systemImage: "banknote")
            } else {
                Label("No payday estimated", systemImage: "banknote")
            }
        case (.payday, .accessoryCircular):
            AccessoryPaydayRing(pay: snapshot.paycheque, date: date)
        case (.payday, .accessoryRectangular):
            AccessoryPayday(pay: snapshot.paycheque, date: date)
        case (.payday, _):
            PaydayCard(snapshot: snapshot, date: date, small: family == .systemSmall)
        case (.paycheque, _):
            PaychequeCard(snapshot: snapshot, small: family == .systemSmall)
        case (.available, _):
            AvailableCard(snapshot: snapshot, small: family == .systemSmall)
        }
    }
}

private struct CardHeader: View {
    let title: String
    let icon: String

    var body: some View {
        Label(title, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(BaryaTokens.instrument)
            .lineLimit(1)
    }
}

private struct HiddenAmount: View {
    var body: some View {
        Label("Amount hidden", systemImage: "eye.slash").font(.footnote.weight(.medium)).foregroundStyle(BaryaTokens.muted)
    }
}

private struct ShiftsCard: View {
    let shifts: [WidgetSnapshot.UpcomingShift]
    let date: Date
    let small: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardHeader(title: small ? "Next shift" : "Upcoming shifts", icon: "briefcase")
            if shifts.isEmpty {
                Text("No shifts scheduled").font(.footnote).foregroundStyle(BaryaTokens.muted)
            }
            // Medium places shifts side by side so three fit without clipping.
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(shifts.enumerated()), id: \.offset) { _, shift in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(shift.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                            .font(small ? .headline : .subheadline.weight(.semibold))
                        Text(shift.start.formatted(date: .omitted, time: .shortened)).font(.caption.monospacedDigit())
                        Text("to \(shift.end.formatted(date: .omitted, time: .shortened))").font(.caption.monospacedDigit())
                        Text(shift.employer).font(.caption2).foregroundStyle(BaryaTokens.muted).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PaychequeCard: View {
    let snapshot: WidgetSnapshot
    let small: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardHeader(title: "Next paycheque", icon: "banknote")
            if let pay = snapshot.paycheque {
                if let net = pay.netCents {
                    Figure(net, code: snapshot.currency, scale: small ? .section : .workspace)
                } else {
                    HiddenAmount()
                }
                HStack(spacing: 6) {
                    Text(CivilDay.short(pay.payDate)).font(.footnote.weight(.medium))
                    UnitTag("Estimate")
                }
                if let employer = pay.employer, !small {
                    Text("Net from \(employer)").font(.caption2).foregroundStyle(BaryaTokens.muted)
                }
            } else {
                Text("No paycheque in the forecast").font(.footnote).foregroundStyle(BaryaTokens.muted)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AvailableCard: View {
    let snapshot: WidgetSnapshot
    let small: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardHeader(title: small ? "Before payday" : "Available before payday", icon: "gauge.with.needle")
            if let available = snapshot.available {
                if let cents = available.cents {
                    Figure(cents, code: snapshot.currency, scale: small ? .section : .workspace,
                           tone: cents < 0 ? BaryaTokens.negative : BaryaTokens.text)
                } else {
                    HiddenAmount()
                }
                HStack(spacing: 6) {
                    Text(available.through.map { "until \(CivilDay.short($0))" } ?? "next 60 days").font(.footnote.weight(.medium))
                    UnitTag("Est")
                }
                if !small {
                    Text("Lowest projected cash before your next estimated paycheque").font(.caption2).foregroundStyle(BaryaTokens.muted)
                }
            } else {
                Text("Open Barya to project cash").font(.footnote).foregroundStyle(BaryaTokens.muted)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PaydayCard: View {
    let snapshot: WidgetSnapshot
    let date: Date
    let small: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardHeader(title: "Next payday", icon: "calendar")
            if let pay = snapshot.paycheque, let days = CivilDay.days(until: pay.payDate, from: date) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(days == 0 ? "Today" : "\(days)").font(.system(size: 40, weight: .semibold)).monospacedDigit()
                    if days > 0 { Text(days == 1 ? "day" : "days").font(.subheadline).foregroundStyle(BaryaTokens.muted) }
                }
                Text(CivilDay.short(pay.payDate)).font(.footnote.weight(.medium))
                if !small {
                    HStack(spacing: 6) {
                        if let net = pay.netCents { Figure(net, code: snapshot.currency, scale: .emphasis) } else { HiddenAmount() }
                        UnitTag("Estimate")
                    }
                }
            } else {
                Text("No payday estimated").font(.footnote).foregroundStyle(BaryaTokens.muted)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AccessoryShift: View {
    let shift: WidgetSnapshot.UpcomingShift?
    let family: WidgetFamily

    var body: some View {
        if family == .accessoryCircular {
            VStack(spacing: 0) {
                Image(systemName: "briefcase").font(.caption)
                Text(shift.map { $0.start.formatted(.dateTime.hour().minute()) } ?? "–").font(.caption2.monospacedDigit())
                    .minimumScaleFactor(0.6)
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Label("Next shift", systemImage: "briefcase").font(.caption.weight(.semibold))
                if let shift {
                    Text(shift.start.formatted(.dateTime.weekday(.abbreviated).hour().minute())).font(.headline).monospacedDigit()
                    Text("until \(shift.end.formatted(date: .omitted, time: .shortened)) · \(shift.employer)").font(.caption2).lineLimit(1)
                } else {
                    Text("None scheduled").font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AccessoryPayday: View {
    let pay: WidgetSnapshot.Paycheque?
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label("Next payday", systemImage: "banknote").font(.caption.weight(.semibold))
            if let pay, let days = CivilDay.days(until: pay.payDate, from: date) {
                Text(days == 0 ? "Today" : days == 1 ? "Tomorrow" : "In \(days) days").font(.headline)
                Text("\(CivilDay.short(pay.payDate)) · estimate").font(.caption2)
            } else {
                Text("Not estimated").font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AccessoryPaydayRing: View {
    let pay: WidgetSnapshot.Paycheque?
    let date: Date

    var body: some View {
        let days = pay.flatMap { CivilDay.days(until: $0.payDate, from: date) }
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Text(days.map(String.init) ?? "–").font(.title3.weight(.semibold)).monospacedDigit()
                Text("days").font(.caption2)
            }
        }
        .accessibilityLabel(days.map { "Payday in \($0) days" } ?? "No payday estimated")
    }
}
