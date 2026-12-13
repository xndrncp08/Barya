import Charts
import SwiftUI

struct RecorderRequest: Encodable, Equatable {
    let anchorDate: String
    let fromVersion, toVersion: Int

    init(end: Int) {
        anchorDate = ledgerDay(.now)
        fromVersion = max(0, end - 8)
        toVersion = end
    }
}

struct WalletRecording: Codable, Equatable {
    let walletVersion: Int
    let anchorDate, calculationVersion: String
    let sources: [String]
    let events: [Event]

    struct Event: Codable, Equatable, Identifiable {
        let id: UUID
        let version: Int
        let submittedAt, kind, title, basis, explanation: String
        let forecast: Impact
        let impacts: [Impact]
        let records, path: [String]

        var timestamp: String {
            let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(submittedAt)
            return date?.formatted(date: .abbreviated, time: .standard) ?? submittedAt
        }
    }

    struct Impact: Codable, Equatable {
        let label, basis, before, after, change, detail: String
        let currency: Currency
        let sourceId: String?

        var difference: String {
            let plus = (CostInTime.cents(change) ?? 0) > 0 ? "+" : ""
            return plus + Money.label(change, currency: currency)
        }

        var comparison: String {
            Money.label(before, currency: currency) + " → " + Money.label(after, currency: currency)
        }
    }
}

struct BlackBoxView: View {
    let store: WalletStore
    @Binding var mode: FutureWorkspace.Mode
    @Binding var trace: String?
    let go: (InboxDestination) -> Void
    let openInbox: () -> Void
    var initial: Int?
    @State private var end: Int?
    @State private var page: WalletRecording?
    @State private var error: String?
    @State private var selected: Int?
    @State private var expanded = true
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var latest: Int { store.wallet?.version ?? 0 }
    private var online: Bool { store.connection == .current }
    private var request: RecorderRequest { RecorderRequest(end: min(end ?? latest, latest)) }

    private var recording: WalletRecording? {
        if let page, page.events.last?.version == request.toVersion { return page }
        let saved = store.local.recording
        return saved?.events.last?.version == request.toVersion ? saved : nil
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Text("Black Box").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("Revision history · 90-day CAD outlook").font(.subheadline).foregroundStyle(BaryaTokens.muted)
                if latest == 0 {
                    ContentUnavailableView("Add an account to begin recording wallet history", systemImage: "wallet.bifold")
                } else {
                    Button("Explore history in Replay", systemImage: "backward.end") { mode = .replay }
                    controls
                    if !online || !store.local.queue.isEmpty {
                        Text("Showing recorded revisions. Pending changes appear after sync.").font(.footnote)
                    }
                    if let error { Text(error).foregroundStyle(BaryaTokens.negative) }
                    if let recording, let last = recording.events.last {
                        let event = recording.events.first { $0.version == selected } ?? last
                        RecorderChart(recording: recording, event: event, selected: $selected)
                            .id(request.toVersion)
                        timeline(recording.events, current: event)
                        diagnosis(recording, event)
                            .id(event.id).transition(.opacity)
                    } else if !online {
                        ContentUnavailableView("Sync to retrieve these revisions", systemImage: "arrow.triangle.2.circlepath")
                    } else if error == nil {
                        ProgressView("Replaying wallet revisions")
                    }
                }
            }
            .padding(16).frame(maxWidth: 680).frame(maxWidth: .infinity)
        }
        .background(OrbitalCanvas())
        .task(id: "\(request.toVersion)-\(request.anchorDate)-\(online)") {
            selected = initial
            await load()
        }
        .refreshable { await store.sync(); await load() }
        .sensoryFeedback(.selection, trigger: selected)
    }

    private func load() async {
        guard online, request.toVersion > 0 else { return }
        error = nil
        do {
            page = try await store.blackBox(request)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private var controls: some View {
        HStack {
            Button("Earlier revisions", systemImage: "chevron.left") { end = request.fromVersion }
                .labelStyle(.iconOnly).disabled(request.fromVersion == 0 || !online)
            Text("v\(request.fromVersion) → v\(request.toVersion)").font(.subheadline.monospacedDigit())
            Button("Later revisions", systemImage: "chevron.right") {
                end = request.toVersion + 8 >= latest ? nil : request.toVersion + 8
            }.labelStyle(.iconOnly).disabled(request.toVersion == latest || !online)
            if end != nil { Button("Latest") { end = nil } }
        }
        .buttonStyle(.bordered).controlSize(.large)
    }

    private func timeline(_ events: [WalletRecording.Event], current: WalletRecording.Event) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(events.reversed()) { event in
                        let active = event.id == current.id
                        Button {
                            withAnimation(reduce ? nil : .snappy) { selected = event.version }
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("v\(event.version) · \(event.basis)").font(.caption.monospaced())
                                Text(event.title).font(.headline).lineLimit(2)
                                Text(event.forecast.difference).font(.subheadline.monospacedDigit())
                            }
                            .frame(width: 174, alignment: .leading)
                            .padding(12)
                            .background(active ? BaryaTokens.focus.opacity(0.13) : Color.clear, in: .rect(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(active ? BaryaTokens.focus : BaryaTokens.border))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .id(event.version)
                        .accessibilityIdentifier("revision-\(event.version)")
                    }
                }.padding(2)
            }
            .onChange(of: current.version) { _, next in
                withAnimation(reduce ? nil : .snappy) { proxy.scrollTo(next, anchor: .center) }
            }
        }
    }

    private func diagnosis(_ recording: WalletRecording, _ event: WalletRecording.Event) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("v\(event.version) · \(event.kind) · \(event.basis)").font(.caption.monospaced())
            Text(event.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(event.timestamp).font(.footnote).foregroundStyle(BaryaTokens.muted)
            Text(event.explanation)
            DisclosureGroup("Gravity · " + event.path.joined(separator: " → "), isExpanded: $expanded) {
                let rows = [event.forecast] + event.impacts
                ForEach(rows.indices, id: \.self) { i in
                    let item = rows[i]
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.label).font(.headline)
                        Text(item.basis + " · " + item.currency.rawValue).font(.caption.monospaced())
                        Text(item.comparison).font(.subheadline.monospacedDigit())
                        Text(item.difference).font(.headline.monospacedDigit())
                        if !item.detail.isEmpty { Text(item.detail).font(.footnote).foregroundStyle(BaryaTokens.muted) }
                    }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
                }
            }
            DisclosureGroup("Supporting records") {
                if let entry = store.wallet?.entries.first(where: { $0.id == event.id }) {
                    EntryRow(entry: entry, accountName: store.wallet?.accounts.first { $0.id == entry.accountId }?.name)
                }
                Text(evidence(recording, event)).font(.footnote).textSelection(.enabled)
            }
            Menu("Open the current plan", systemImage: "arrow.up.right") {
                Button("Gravity") { trace = event.path.first; mode = .gravity }
                Button("Flight Plan") { mode = .flightPlan }
                Button("Sentinel", action: openInbox)
                Button("Multiverse") { mode = .multiverse }
                Button("Goals") { mode = .goals }
                Button("Paycheques") { go(.paycheques) }
            }.buttonStyle(.bordered).controlSize(.large)
        }
        .padding(16).background(.regularMaterial, in: .rect(cornerRadius: 22))
    }

    private func evidence(_ recording: WalletRecording, _ event: WalletRecording.Event) -> String {
        var lines = ["Mutation · " + event.id.uuidString, "Recorded · " + event.submittedAt]
        lines += event.records
        for item in event.impacts {
            if let id = item.sourceId { lines.append(item.label + " · " + id) }
        }
        lines.append(recording.calculationVersion)
        lines += recording.sources
        return lines.joined(separator: "\n\n")
    }
}

private struct RecorderChart: View {
    let recording: WalletRecording
    let event: WalletRecording.Event
    @Binding var selected: Int?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Estimated ending cash · " + recording.anchorDate, systemImage: "waveform.path.ecg")
                .font(.caption.monospaced()).foregroundStyle(.white.opacity(0.9))
            if let last = recording.events.last, let cents = CostInTime.cents(last.forecast.after) {
                Figure(cents, scale: .workspace, tone: .white)
            }
            waterfall
            Text("v\(event.version - 1) → v\(event.version) · " + event.forecast.difference)
                .font(.headline.monospacedDigit())
            Text(event.forecast.comparison).font(.subheadline.monospacedDigit())
        }
        .foregroundStyle(.white).padding(16)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.08, green: 0.24, blue: 0.26), Color(red: 0.04, green: 0.07, blue: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [.orange.opacity(0.18), .clear], center: .topTrailing, startRadius: 8, endRadius: 260)
                Ellipse().stroke(.white.opacity(0.08)).scaleEffect(1.35).rotationEffect(.degrees(-16))
            }
        }
        .clipShape(.rect(cornerRadius: 24)).environment(\.colorScheme, .dark)
        .onAppear { withAnimation(reduce ? nil : .easeOut(duration: 0.32)) { revealed = true } }
    }

    private var selection: Binding<String?> {
        Binding(get: { String(event.version) }, set: { value in
            if let value, let version = Int(value) { selected = version }
        })
    }

    private var waterfall: some View {
        Chart(recording.events) { item in
            if let start = CostInTime.cents(item.forecast.before), let finish = CostInTime.cents(item.forecast.after) {
                let color: Color = finish < start ? .orange : .mint
                BarMark(x: .value("Revision", String(item.version)), yStart: .value("Before", start),
                        yEnd: .value("After", finish), width: .ratio(0.64))
                    .foregroundStyle(color.gradient)
                    .opacity(item.id == event.id ? 1 : 0.72)
                    .accessibilityLabel("v\(item.version) " + item.title)
                    .accessibilityValue(item.forecast.comparison)
                PointMark(x: .value("Revision", String(item.version)), y: .value("Close", finish))
                    .symbolSize(item.id == event.id ? 60 : 14)
                    .foregroundStyle(.white).accessibilityHidden(true)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: recording.events.map { String($0.version) }) { value in
                AxisGridLine().foregroundStyle(.white.opacity(0.14))
                AxisValueLabel {
                    if let revision = value.as(String.self) { Text("v\(revision)").font(.caption2.monospaced()).foregroundStyle(.white) }
                }
            }
        }
        .chartXSelection(value: selection)
        .chartPlotStyle { plot in
            plot.mask(alignment: .leading) { Rectangle().scaleEffect(x: revealed || reduce ? 1 : 0, anchor: .leading) }
        }
        .frame(height: 140)
        .accessibilityLabel("Estimated ending cash waterfall")
    }
}
