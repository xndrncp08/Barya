import ActivityKit
import SwiftUI
import WidgetKit

/// Widgets and the work session Live Activity. They read the App Group snapshot the app writes after it
/// syncs; this extension holds no credentials and makes no network requests.
@main
struct BaryaWidgets: WidgetBundle {
    var body: some Widget {
        ShiftsWidget()
        PaychequeWidget()
        AvailableWidget()
        PaydayWidget()
        WorkSessionLiveActivity()
    }
}

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: .now, snapshot: .preview) }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let saved = LiveStore.loadSnapshot()
        completion(SnapshotEntry(date: .now, snapshot: context.isPreview ? saved ?? .preview : saved))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snapshot = LiveStore.loadSnapshot()
        let entries = Self.dates(snapshot, now: .now).map { SnapshotEntry(date: $0, snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }

    /// The figures change only when the app syncs, and it reloads timelines then. Entries advance the
    /// payday countdown at each midnight and the next shift when one ends.
    static func dates(_ snapshot: WidgetSnapshot?, now: Date, calendar: Calendar = .current) -> [Date] {
        var dates: Set<Date> = [now]
        var midnight = calendar.startOfDay(for: now)
        for _ in 0..<7 {
            guard let next = calendar.date(byAdding: .day, value: 1, to: midnight) else { break }
            midnight = next
            dates.insert(next)
        }
        for shift in snapshot?.shifts ?? [] where shift.end > now { dates.insert(shift.end) }
        return Array(dates.sorted().prefix(24))
    }
}

private struct WidgetHost: View {
    let kind: BaryaWidgetKind
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        BaryaWidgetView(kind: kind, snapshot: entry.snapshot, family: family, date: entry.date)
            .containerBackground(for: .widget) { BaryaTokens.surface }
    }
}

struct ShiftsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: LiveStore.shiftsKind, provider: SnapshotProvider()) { WidgetHost(kind: .shifts, entry: $0) }
            .configurationDisplayName("Upcoming shifts")
            .description("Your next recorded shifts.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline, .accessoryCircular])
    }
}

struct PaychequeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: LiveStore.paychequeKind, provider: SnapshotProvider()) { WidgetHost(kind: .paycheque, entry: $0) }
            .configurationDisplayName("Next paycheque")
            .description("The estimated net pay and date of your next paycheque.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct AvailableWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: LiveStore.availableKind, provider: SnapshotProvider()) { WidgetHost(kind: .available, entry: $0) }
            .configurationDisplayName("Available before payday")
            .description("The lowest projected cash before your next estimated paycheque.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct PaydayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: LiveStore.paydayKind, provider: SnapshotProvider()) { WidgetHost(kind: .payday, entry: $0) }
            .configurationDisplayName("Next payday")
            .description("Days until your next estimated payday.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct WorkSessionLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkSessionAttributes.self) { context in
            SessionLockScreenView(employer: context.attributes.employer, currency: context.attributes.currency,
                                  state: context.state, isStale: context.isStale)
                .activityBackgroundTint(BaryaTokens.surface)
                .activitySystemActionForegroundColor(BaryaTokens.text)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.employer).font(.caption.weight(.semibold)).lineLimit(1)
                        SessionStatus(state: context.state).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    SessionAmounts(state: context.state, currency: context.attributes.currency, isStale: context.isStale)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        HStack(alignment: .lastTextBaseline) {
                            SessionClock(state: context.state).font(.title2.weight(.semibold))
                            Spacer()
                            VStack(alignment: .trailing, spacing: 0) {
                                Text("Remaining").font(.caption2).foregroundStyle(.secondary)
                                SessionRemaining(state: context.state).font(.caption.weight(.medium)).multilineTextAlignment(.trailing)
                            }
                        }
                        SessionProgress(state: context.state).tint(BaryaTokens.focus)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.paused ? "pause.fill" : "clock.fill").foregroundStyle(BaryaTokens.accent)
                    .accessibilityLabel(context.state.paused ? "On break" : "Working")
            } compactTrailing: {
                SessionClock(state: context.state)
                    .font(.caption.weight(.semibold))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 56)
            } minimal: {
                if let span = context.state.span, !context.state.ended {
                    ProgressView(timerInterval: span, countsDown: false) { EmptyView() } currentValueLabel: {
                        Image(systemName: context.state.paused ? "pause.fill" : "clock.fill")
                    }
                    .progressViewStyle(.circular)
                    .tint(BaryaTokens.accent)
                } else {
                    Image(systemName: "clock.fill").foregroundStyle(BaryaTokens.accent)
                }
            }
            .keylineTint(BaryaTokens.accent)
        }
    }
}
