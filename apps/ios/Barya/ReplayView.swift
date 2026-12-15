import Charts
import SwiftUI

struct ReplayRequest: Encodable, Equatable {
    var toVersion: Int?
    var throughDate: String?
}

struct ReplayPage: Codable, Equatable {
    let walletVersion: Int
    let generatedAt: String
    let frames: [Frame]

    struct Frame: Codable, Equatable, Identifiable {
        let date: String
        let event: WalletRecording.Event
        let values: [String: String]
        let indicators: [PulseReport.Indicator]
        let nodes: [GravityNode]
        let milestones: [FlightPlan.Milestone]
        let sources: [String]
        let targetDate: String
        let expected, actual: String?
        var id: Int { event.version }
        var magnitude: UInt64 { CostInTime.cents(event.forecast.change)?.magnitude ?? 0 }
        var difference: String? {
            guard let expected, let actual, let estimate = Money.decimal(expected),
                  let recorded = Money.decimal(actual) else { return nil }
            return Money.label(recorded - estimate, currency: .CAD)
        }
    }
}

private enum Channel: String, CaseIterable {
    case cash, income, spending, debt, goals, forecast
    var label: String {
        switch self {
        case .cash: "Cash"
        case .income: "Income · 30d"
        case .spending: "Spending · 30d"
        case .debt: "Card debt"
        case .goals: "Goals · day 90"
        case .forecast: "Cash · day 90"
        }
    }
    var basis: String {
        switch self {
        case .goals: "reconstructed virtual estimate"
        case .forecast: "reconstructed estimate"
        default: "posted"
        }
    }
}

struct ReplayView: View {
    let store: WalletStore
    @State private var request = ReplayRequest()
    @State private var page: ReplayPage?
    @State private var error: String?
    @State private var loading = false
    private var online: Bool { store.connection == .current }
    private var version: Int { store.wallet?.version ?? 0 }
    private var history: ReplayPage? {
        if let page, page.walletVersion == version { return page }
        guard let saved = store.local.playback, saved.walletVersion <= version else { return nil }
        return saved
    }
    private var utcDate: Binding<Date> {
        Binding(get: {
            guard let day = request.throughDate ?? history?.frames.last?.date else { return .now }
            return (try? Date(day, strategy: Date.ISO8601FormatStyle().year().month().day())) ?? .now
        }, set: {
            request = ReplayRequest(throughDate: $0.formatted(.iso8601.year().month().day()))
        })
    }

    private var title: some View {
        Text("Replay").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader).fixedSize()
    }

    private var datePicker: some View {
        DatePicker("Through UTC", selection: utcDate, in: ...Date.now, displayedComponents: .date)
            .environment(\.timeZone, .gmt)
            .font(.caption).disabled(!online)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        title
                        datePicker
                    }
                    VStack(alignment: .leading) {
                        title
                        datePicker
                    }
                }
                HStack {
                    Button("Older") { request = ReplayRequest(toVersion: (history?.frames.first?.id ?? 1) - 1) }
                        .disabled((history?.frames.first?.id ?? 1) <= 1)
                    Button("Newer") { request = ReplayRequest(toVersion: min(version, (history?.frames.last?.id ?? 0) + 8)) }
                        .disabled((history?.frames.last?.id ?? version) >= version)
                    Button("Latest") {
                        if request == ReplayRequest() { Task { await load() } }
                        else { request = ReplayRequest() }
                    }
                }.buttonStyle(.bordered).disabled(!online || loading)
                if let error { Text(error).font(.footnote).foregroundStyle(BaryaTokens.negative) }
                if loading {
                    ProgressView("Reconstructing history")
                } else if let history {
                    if let first = history.frames.first, let last = history.frames.last {
                        let saved = !online || page == nil || error != nil
                        let timestamp = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(history.generatedAt)
                        let time = timestamp?.formatted(date: .abbreviated, time: .standard) ?? history.generatedAt
                        Text((saved ? "Saved playback" : "Reconstructed") + " · " + time + " · v\(first.id)–\(last.id)")
                            .font(.caption.monospacedDigit()).foregroundStyle(BaryaTokens.muted)
                        if !store.local.queue.isEmpty { Text("Pending changes excluded").font(.caption) }
                        ReplayPlayer(frames: history.frames, selection: last.id).id(last.event.id)
                    } else {
                        Text("No wallet revisions through this date.")
                    }
                } else {
                    ContentUnavailableView("Sync to load Replay", systemImage: "backward.end")
                }
            }.padding(16).frame(maxWidth: 740).frame(maxWidth: .infinity)
        }
        .background(OrbitalCanvas())
        .task(id: "\(request.toVersion ?? 0)-\(request.throughDate ?? "")-\(version)-\(online)") { await load() }
        .refreshable {
            let previous = version
            let wasOnline = online
            await store.sync()
            if wasOnline && online && version == previous && !loading { await load() }
        }
    }

    private func load() async {
        error = nil
        loading = online
        guard online else { return }
        let target = request
        do {
            let result = try await store.replay(target)
            guard target == request, online else { return }
            page = result
        }
        catch {
            guard !Task.isCancelled, target == request, online else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }
}

private struct ReplayPlayer: View {
    let frames: [ReplayPage.Frame]
    @State var selection: Int
    @State private var channel = Channel.cash
    @State private var playing = false
    @State private var speed = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var size
    private var first: Int { frames[0].id }
    private var last: Int { first + frames.count - 1 }
    private var current: ReplayPage.Frame { frames[selection - first] }
    private var event: WalletRecording.Event { current.event }
    private var tint: Color { current.indicators.contains { $0.points.first?.state == "critical" } ? .orange : .mint }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            instrument
            events
            evidence
        }
        .sensoryFeedback(.selection, trigger: selection) { _, _ in !playing }
        .sensoryFeedback(.selection, trigger: channel)
        .onChange(of: scene) { _, next in if next != .active { playing = false } }
        .task(id: "\(playing)-\(speed)") {
            while playing && selection < last {
                do { try await Task.sleep(for: .seconds(1.8 / speed)) } catch { return }
                guard !Task.isCancelled, playing, selection < last else { return }
                selection += 1
                if selection == last { playing = false }
            }
        }
    }

    private func jump(_ value: Int) {
        playing = false
        selection = min(last, max(first, value))
    }

    private func display(_ value: String?) -> String {
        value.map { Money.label($0, currency: .CAD) } ?? "Unavailable"
    }

    private var instrument: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(current.date)
                Spacer()
                Text("v\(selection) · " + event.submittedAt.dropFirst(11).prefix(8) + " UTC")
            }.font(.caption.monospacedDigit()).foregroundStyle(tint)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: size.isAccessibilitySize ? 1 : 3)) {
                ForEach(Channel.allCases, id: \.self) { item in
                    Button { channel = item } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.label).font(.caption2)
                            Text(display(current.values[item.rawValue])).font(.footnote.weight(.medium).monospacedDigit())
                                .contentTransition(reduce ? .identity : .numericText())
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(6).background(.white.opacity(0.07), in: .rect(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(item == channel ? tint : .white.opacity(0.12)))
                    }
                    .buttonStyle(.plain).accessibilityLabel(item.label).accessibilityValue(display(current.values[item.rawValue]))
                    .accessibilityAddTraits(item == channel ? .isSelected : [])
                }
            }
            Text(channel.label + " · " + channel.basis + " · CAD").font(.caption)
            if let value = current.values[channel.rawValue], let cents = CostInTime.cents(value) {
                Figure(cents, scale: .workspace, tone: .white).contentTransition(reduce ? .identity : .numericText())
            } else { Text("Unavailable").font(.title) }
            trajectory
            controls
        }
        .animation(reduce ? nil : .snappy, value: selection)
        .animation(reduce ? nil : .snappy, value: channel)
        .padding(14).foregroundStyle(.white)
        .background {
            ZStack {
                LinearGradient(colors: [.indigo.opacity(0.45), Color(red: 0.03, green: 0.09, blue: 0.14)], startPoint: .topTrailing, endPoint: .bottomLeading).background(.black)
                RadialGradient(colors: [tint.opacity(0.22), .clear], center: .bottomLeading, startRadius: 0, endRadius: 360)
                Ellipse().stroke(.white.opacity(0.08)).scaleEffect(1.35).rotationEffect(.degrees(-32))
            }
        }
        .clipShape(.rect(cornerRadius: 24))
        .environment(\.colorScheme, .dark)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button("Previous revision", systemImage: "backward.end.fill") { jump(selection - 1) }.disabled(selection == first)
            Button(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") {
                if selection == last { selection = first }
                playing.toggle()
            }
            .buttonStyle(.borderedProminent).tint(tint).foregroundStyle(.black).disabled(first == last)
            Button("Next revision", systemImage: "forward.end.fill") { jump(selection + 1) }.disabled(selection == last)
            Picker("Playback speed", selection: $speed) {
                ForEach([0.5, 1, 2, 4], id: \.self) { value in Text(value.formatted() + "×").tag(value) }
            }.pickerStyle(.menu).tint(.white)
        }
        .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.large)
        .frame(maxWidth: .infinity)
    }

    private func amount(_ frame: ReplayPage.Frame) -> Int64? {
        frame.values[channel.rawValue].flatMap(CostInTime.cents)
    }

    private var trajectory: some View {
        let floor = frames.compactMap(amount).min() ?? 0
        let selectionBinding = Binding<String?>(get: { String(selection) }, set: { if let s = $0, let v = Int(s) { jump(v) } })
        return Chart(frames) { frame in
            let x = String(frame.id)
            if selection == frame.id {
                RuleMark(x: .value("Revision", x)).foregroundStyle(.white.opacity(0.7)).lineStyle(.init(dash: [3, 4]))
            }
            if let value = amount(frame) {
                let group = frames.last { $0.id < frame.id && amount($0) == nil }?.id ?? -1
                AreaMark(x: .value("Revision", x), yStart: .value("Low", floor), yEnd: .value("CAD", value), series: .value("Group", group))
                    .foregroundStyle(.linearGradient(colors: [tint.opacity(0.52), .clear], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Revision", x), y: .value("CAD", value), series: .value("Group", group)).foregroundStyle(tint)
                PointMark(x: .value("Revision", x), y: .value("CAD", value))
                    .symbolSize(frame.id == selection ? 58 : 16).foregroundStyle(frame.id == selection ? Color.white : tint)
            }
        }
        .chartXScale(domain: frames.map { String($0.id) })
        .chartYScale(domain: .automatic(includesZero: false), range: .plotDimension(padding: 8))
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: frames.map { String($0.id) }) { value in
                AxisGridLine().foregroundStyle(.white.opacity(0.1))
                AxisValueLabel { if let v = value.as(String.self) { Text("v" + v).font(.caption2.monospaced()).foregroundStyle(.white) } }
            }
        }
        .chartXSelection(value: selectionBinding)
        .frame(height: 116)
        .accessibilityElement(children: .ignore).accessibilityLabel("Wallet revision")
        .accessibilityValue("v\(selection) · " + event.title + " · " + display(current.values[channel.rawValue]))
        .accessibilityAdjustableAction { jump(selection + ($0 == .increment ? 1 : -1)) }
    }

    private var events: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Day 90 impact").font(.headline)
                Spacer()
                if let peak = frames.max(by: { $0.magnitude < $1.magnitude }), peak.magnitude > 0 {
                    Button("Largest · v\(peak.id)") { jump(peak.id) }.buttonStyle(.bordered)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(frames) { frame in
                            Button { jump(frame.id) } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("v\(frame.id) · " + frame.event.forecast.difference).font(.caption.monospacedDigit())
                                    Text(frame.event.title).font(.subheadline).lineLimit(2)
                                }
                                .frame(width: 152, alignment: .leading).padding(12)
                                .background(.regularMaterial, in: .rect(cornerRadius: 16))
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(selection == frame.id ? BaryaTokens.focus : .clear))
                            }
                            .id(frame.id).buttonStyle(.plain)
                            .accessibilityAddTraits(selection == frame.id ? .isSelected : [])
                            .accessibilityIdentifier("event-\(frame.id)")
                        }
                    }.padding(2)
                }
                .onChange(of: selection, initial: true) { _, next in
                    withAnimation(reduce ? nil : .snappy) { proxy.scrollTo(next, anchor: .center) }
                }
            }
        }
    }

    private var evidence: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Black Box · " + event.basis + " · v\(selection)").font(.caption.monospaced())
            Text(event.title).font(.title2.bold())
            Text(event.explanation)
            DisclosureGroup("Before and after") {
                ForEach(Array(([event.forecast] + event.impacts).enumerated()), id: \.offset) { _, item in
                    Text(verbatim: "\(item.label) · \(item.basis) · \(item.currency.rawValue) \(item.comparison) \(item.detail)")
                }
                ForEach(event.records, id: \.self) { Text($0) }
            }
            Divider()
            Text("30-day check · " + current.targetDate).font(.caption.monospaced())
            Text("Reconstructed estimate · " + display(current.expected)).font(.headline)
            if let difference = current.difference {
                Text("Recorded " + display(current.actual) + " · Difference " + difference)
            } else {
                Text("Outcome unavailable. Requires a closed day and a later cash posting by that cutoff.")
            }
            Text("This estimate uses current rules on records known then. Only CAD cash recorded by the end of that UTC day counts. Missing imports can affect the result.").font(.footnote)
            DisclosureGroup("Gravity · dependencies") {
                ForEach(current.nodes) { node in
                    let inputs = node.inputs.isEmpty ? "" : " ← \(node.inputs.joined(separator: ", "))"
                    Text(verbatim: "\(node.id) · \(node.label(.CAD))\(inputs)\n\(node.detail)")
                }
            }
            DisclosureGroup("Pulse · indicators") {
                ForEach(current.indicators) { metric in
                    if let point = metric.points.first {
                        Text(verbatim: "\(metric.name) · \(point.status) · \(metric.display(point))\n\(point.note) \(metric.threshold)")
                    }
                }
            }
            DisclosureGroup("Flight Plan · milestones") {
                ForEach(current.milestones) { step in
                    Text(verbatim: "\(step.date) · \(step.title) · \(step.basis)\n\(step.action) \(step.dependency)")
                }
            }
            DisclosureGroup("How Replay works") {
                Text("Each revision uses its UTC submission date. Posted income and spending cover 30 days including that date. Missing entries can understate totals. Estimates use current engines on records known then. Black Box holds the date fixed to isolate changes. Original forecasts and past Sentinel alerts are unavailable.")
                Text(current.sources.joined(separator: "\n"))
            }
        }
        .font(.subheadline).padding(16).background(.regularMaterial, in: .rect(cornerRadius: 22))
        .simultaneousGesture(TapGesture().onEnded { playing = false })
    }
}
