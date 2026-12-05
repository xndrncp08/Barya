import SwiftUI
import UIKit

/// Imports shifts from calendars on this device, such as a Dayforce schedule subscribed to in Apple Calendar.
struct CalendarImportView: View {
    let store: WalletStore
    var employmentId: UUID?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var access = CalendarSync.source.access
    @State private var calendars: [CalendarInfo] = []
    @State private var link: CalendarLink?
    @State private var diff: CalendarDiff?
    @State private var done: String?
    @State private var feedback = 0

    private var employments: [Employment] { store.wallet?.plans.employments ?? [] }

    var body: some View {
        Form {
            Section {
                Text("Barya reads the calendars you choose on this iPhone to record your shifts. If you use Dayforce, subscribe to or export its schedule into Apple Calendar first. Barya never asks for your employer password.")
                    .font(.subheadline)
            }
            switch access {
            case .authorized:
                if employments.isEmpty {
                    Section { Text("Set up an employer in Work before importing shifts.").foregroundStyle(BaryaTokens.muted) }
                } else if link != nil {
                    options
                    preview
                }
            case .notDetermined:
                Section {
                    Button("Allow calendar access", systemImage: "calendar.badge.checkmark") {
                        Task { await request() }
                    }
                    .accessibilityIdentifier("allow-calendar")
                } footer: {
                    Text("iOS asks for full access because Barya must read existing events. It only reads the calendars you select here and never changes them.")
                }
            case .denied, .restricted, .writeOnly:
                Section {
                    Label(access == .writeOnly ? "Barya can add events but cannot read them." : "Calendar access is off for Barya.",
                          systemImage: "calendar.badge.exclamationmark")
                    Button("Open Settings", systemImage: "gear") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                } footer: {
                    Text("Allow full calendar access in Settings to import shifts. Shifts already imported stay as they are; Barya does not remove them while access is off.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(BaryaTokens.canvas)
        .navigationTitle("Import from Calendar")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: feedback)
        .onAppear(perform: refreshAccess)
        .onChange(of: phase) { _, value in if value == .active { refreshAccess() } }
        .onChange(of: link) { _, _ in diff = nil }
    }

    private var options: some View {
        Group {
            Section {
                Picker("Employer", selection: Binding(get: { link?.employmentId }, set: { if let id = $0 { link?.employmentId = id } })) {
                    ForEach(employments) { Text($0.name).tag(Optional($0.id)) }
                }
                if calendars.isEmpty {
                    Text("No calendars were found on this device.").foregroundStyle(BaryaTokens.muted)
                }
                ForEach(calendars) { calendar in
                    Toggle(isOn: Binding(
                        get: { link?.calendarIds.contains(calendar.id) == true },
                        set: { on in
                            link?.calendarIds.removeAll { $0 == calendar.id }
                            if on { link?.calendarIds.append(calendar.id) }
                        }
                    )) {
                        Text(calendar.title)
                        if !calendar.account.isEmpty { Text(calendar.account) }
                    }
                    .accessibilityIdentifier("calendar-\(calendar.title)")
                }
            } header: {
                Text("Calendars")
            } footer: {
                Text("Select only calendars that hold this job's shifts. Every timed event in them becomes a shift; all-day events are skipped.")
            }
            Section {
                Stepper(value: binding(\.daysBack), in: 0...60) { Text("From \(link?.daysBack ?? 14) days ago") }
                Stepper(value: binding(\.daysAhead), in: 1...120) { Text("To \(link?.daysAhead ?? 60) days ahead") }
                Stepper(value: binding(\.breakMinutes), in: 0...120, step: 5) {
                    Text("Unpaid break: \(link?.breakMinutes ?? 30) min for shifts over 5 hours")
                }
                Toggle("Keep in sync", isOn: binding(\.keepInSync))
            } header: {
                Text("Window")
            } footer: {
                Text("With Keep in sync, Barya checks these calendars when you open it, and occasionally in the background when iOS allows. iOS decides when background refresh runs.")
            }
        }
    }

    @ViewBuilder private var preview: some View {
        Section {
            Button("Preview changes", systemImage: "eye") { diff = link.flatMap { CalendarSync.preview(link: $0, store: store) } }
                .disabled(link?.calendarIds.isEmpty != false)
                .accessibilityIdentifier("preview-calendar")
            if let done {
                Label(done, systemImage: "checkmark.circle").foregroundStyle(BaryaTokens.positive)
            }
        }
        if let diff {
            Section {
                LabeledContent("New shifts", value: String(diff.added.count))
                LabeledContent("Changed shifts", value: String(diff.changed.count))
                LabeledContent("Unchanged", value: String(diff.unchanged.count))
                LabeledContent("Removed from calendar", value: String(diff.retire.count))
                ForEach(diff.skipped + diff.kept, id: \.self) { note in
                    Text(note).font(.caption).foregroundStyle(BaryaTokens.muted)
                }
                let overlaps = diff.writes.filter { diff.overlapping.contains($0.id) }.count
                if overlaps > 0 {
                    Label("\(overlaps) \(overlaps == 1 ? "shift overlaps" : "shifts overlap") another recorded or imported shift. Both are kept; check them before importing.",
                          systemImage: "exclamationmark.triangle")
                        .font(.subheadline).foregroundStyle(BaryaTokens.pending)
                }
                Button(diff.hasChanges ? "Import \(diff.writes.count + diff.retire.count) changes" : "Nothing to import", systemImage: "square.and.arrow.down") {
                    apply(diff)
                }
                .disabled(!diff.hasChanges)
                .accessibilityIdentifier("import-calendar")
            } header: {
                Text("Preview")
            } footer: {
                Text("Shifts are saved on this device first and sync in batches of up to 100. Re-importing updates the same shifts instead of adding copies.")
            }
            rows("New", diff.added, diff)
            rows("Changed", diff.changed, diff)
            rows("Will be removed", diff.retire, diff)
        }
    }

    @ViewBuilder private func rows(_ title: String, _ shifts: [Shift], _ diff: CalendarDiff) -> some View {
        if !shifts.isEmpty {
            Section(title) {
                ForEach(shifts) { shift in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(displayDay(shift.date)).monospacedDigit()
                            Spacer()
                            if diff.overlapping.contains(shift.id) {
                                Label("Overlaps", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(BaryaTokens.pending)
                            }
                        }
                        Text("\(shift.start) to \(shift.end)\(shift.end <= shift.start ? " next day" : "") · \(shift.breakMinutes) min break")
                            .font(.caption).foregroundStyle(BaryaTokens.muted).monospacedDigit()
                        if let title = diff.titles[shift.id], !title.isEmpty {
                            Text(title).font(.caption).foregroundStyle(BaryaTokens.muted)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<CalendarLink, Value>) -> Binding<Value> where Value: ExpressibleByIntegerLiteral & Equatable {
        Binding(get: { link?[keyPath: path] ?? 0 }, set: { link?[keyPath: path] = $0 })
    }

    private func binding(_ path: WritableKeyPath<CalendarLink, Bool>) -> Binding<Bool> {
        Binding(get: { link?[keyPath: path] ?? false }, set: { link?[keyPath: path] = $0 })
    }

    private func refreshAccess() {
        access = CalendarSync.source.access
        guard access == .authorized else { return }
        calendars = CalendarSync.source.calendars()
        guard link == nil, let user = store.session?.user.id, let first = employmentId ?? employments.first?.id else { return }
        var saved = CalendarLink.load(user: user) ?? CalendarLink(employmentId: first, calendarIds: [])
        if !employments.contains(where: { $0.id == saved.employmentId }) { saved.employmentId = first }
        link = saved
    }

    private func request() async {
        access = await CalendarSync.source.requestAccess()
        refreshAccess()
    }

    private func apply(_ diff: CalendarDiff) {
        guard let link, CalendarSync.apply(diff, link: link, store: store) else { return }
        // Saving records the new origins; keep the editable copy in step without clearing the confirmation.
        if let user = store.session?.user.id { self.link = CalendarLink.load(user: user) }
        feedback += 1
        done = "\(diff.writes.count) shifts saved and \(diff.retire.count) removed. They sync with your wallet."
        self.diff = nil
        Task { await store.sync() }
    }
}
