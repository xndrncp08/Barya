import Charts
import SwiftUI

struct PulseReport: Codable, Equatable {
    let walletVersion: Int
    let anchorDate, generatedAt, calculationVersion: String
    let sources: [String]
    let indicators: [Indicator]

    struct Indicator: Codable, Equatable, Identifiable {
        let id, name, unit, basis, formula, threshold, gravityNode: String
        let alert, milestoneId, recommendation: String?
        let points: [Reading]

        var lastChange: Reading? {
            for (previous, next) in zip(points, points.dropFirst()).reversed() {
                if previous.value != next.value || previous.state != next.state { return next }
            }
            return nil
        }

        func amount(_ point: Reading) -> Int64? {
            guard let value = point.value else { return nil }
            return unit == "days" ? Int64(value) : CostInTime.cents(value)
        }

        func display(_ point: Reading) -> String {
            guard let value = point.value else { return "—" }
            return unit == "days" ? value + " days" : Money.label(value, currency: .CAD)
        }

        func change(_ point: Reading) -> String? {
            guard let previous = points.first(where: { $0.version == point.version - 1 }),
                  let old = amount(previous), let current = amount(point) else { return nil }
            let (delta, overflow) = current.subtractingReportingOverflow(old)
            guard !overflow else { return nil }
            if delta == 0 { return "Unchanged" }
            let label = unit == "days" ? "\(delta) days" : Money.label(Decimal(delta) / 100, currency: .CAD)
            return (delta > 0 ? "+" : "") + label + " vs v\(previous.version)"
        }
    }

    struct Reading: Codable, Equatable, Identifiable {
        var id: Int { version }
        let version: Int
        let value: String?
        let state, note: String

        var status: String { state == "insufficient" ? "Insufficient data" : state.capitalized }
        var tint: Color {
            switch state {
            case "healthy": .mint
            case "critical": .orange
            case "caution": .yellow
            default: .secondary
            }
        }
    }
}

struct PulseView: View {
    let store: WalletStore
    @Binding var mode: FutureWorkspace.Mode
    @Binding var trace: String?
    @Binding var flightID: String?
    @Binding var revision: Int?
    let openInbox: () -> Void
    @State private var focus = "liquidity"
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var cursor: Int?
    @State private var error: String?
    @State private var refreshed = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var online: Bool { store.connection == .current }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error { Text(error).font(.footnote).foregroundStyle(BaryaTokens.negative) }
                if let report = store.local.pulse, report.walletVersion == store.wallet?.version {
                    reportView(report)
                } else if !online || error != nil {
                    ContentUnavailableView("Sync to load Pulse", systemImage: "waveform.path.ecg")
                } else {
                    ProgressView("Reading Pulse")
                }
            }
            .padding(16).frame(maxWidth: 700).frame(maxWidth: .infinity)
        }
        .background(OrbitalCanvas())
        .task(id: "\(store.wallet?.version ?? -1)-\(online)-\(ledgerDay(.now))") {
            cursor = nil
            await load()
        }
        .refreshable { await store.sync(); await load() }
        .sensoryFeedback(.selection, trigger: focus)
        .sensoryFeedback(.selection, trigger: cursor)
    }

    private func load() async {
        refreshed = false
        guard online else { return }
        error = nil
        do {
            try await store.refreshPulse()
            refreshed = true
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private func reportView(_ report: PulseReport) -> some View {
        let saved = !online || !refreshed || report.anchorDate != ledgerDay(.now)
        let stamp = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(report.generatedAt)
        let time = stamp?.formatted(date: .omitted, time: .shortened) ?? report.generatedAt
        Text((saved ? "Saved reading · " : "Updated ") + time)
            .font(.caption).foregroundStyle(BaryaTokens.muted)
            .accessibilityLabel((saved ? "Saved reading, " : "Updated ") + time + ", ledger version \(report.walletVersion)")
        if saved || !store.local.queue.isEmpty {
            Text("As of \(report.anchorDate). Pending changes appear after sync.").font(.footnote)
        }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(report.indicators) { metric in
                    if let last = metric.points.last { tile(metric, last) }
                }
            }.padding(2)
        }
        if let metric = report.indicators.first(where: { $0.id == focus }),
           let point = metric.points.first(where: { $0.version == cursor }) ?? metric.points.last {
            VStack(alignment: .leading, spacing: 0) {
                instrument(metric, point)
                notes(metric, point, report.walletVersion)
            }
            .background(.regularMaterial)
            .clipShape(.rect(cornerRadius: 24))
            .id(metric.id).transition(.opacity)
        }
        DisclosureGroup("Data and assumptions") {
            Text("Each point uses \(report.anchorDate) across recent wallet revisions. Revisions are events and may be unevenly spaced. Thresholds are review rules for recorded CAD data. Unrecorded activity can change the picture.")
            Text(([report.calculationVersion] + report.sources).joined(separator: "\n"))
        }.font(.footnote)
    }

    private func tile(_ metric: PulseReport.Indicator, _ last: PulseReport.Reading) -> some View {
        Button {
            withAnimation(reduce ? nil : .snappy) { focus = metric.id; cursor = nil }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(metric.name).font(.subheadline.weight(.semibold))
                HStack {
                    Text(metric.display(last)).font(.headline.monospacedDigit())
                    Spacer(minLength: 0)
                    if !typeSize.isAccessibilitySize {
                        PulseTrace(metric: metric, cursor: .constant(nil), compact: true)
                            .frame(width: 60, height: 28).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                HStack {
                    Circle().fill(last.tint.gradient).frame(width: 8, height: 8)
                    Text(last.status).font(.caption)
                }
            }
            .frame(width: typeSize.isAccessibilitySize ? 300 : 184, alignment: .leading)
            .padding(12).background(.regularMaterial, in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(metric.id == focus ? BaryaTokens.focus : BaryaTokens.border))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(metric.name)
        .accessibilityValue(metric.display(last) + " · " + last.status)
        .accessibilityAddTraits(metric.id == focus ? .isSelected : [])
    }

    private func instrument(_ metric: PulseReport.Indicator, _ point: PulseReport.Reading) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())) {
                Label(metric.name, systemImage: "waveform.path.ecg").font(.headline)
                if !typeSize.isAccessibilitySize { Spacer() }
                Text(point.status).font(.caption.weight(.medium)).foregroundStyle(point.tint)
            }
            if metric.unit == "CAD", let cents = metric.amount(point) {
                Figure(cents, scale: .workspace, tone: .white)
                    .contentTransition(reduce ? .identity : .numericText())
            } else {
                Text(metric.display(point)).font(.largeTitle.monospacedDigit())
            }
            Text("v\(point.version) · " + metric.basis + (metric.change(point).map { " · " + $0 } ?? ""))
                .font(.caption.monospacedDigit())
            PulseTrace(metric: metric, cursor: $cursor, compact: false)
                .frame(height: 140)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(metric.name + " by revision")
                .accessibilityValue("v\(point.version), " + metric.display(point) + ", " + point.status)
                .accessibilityAdjustableAction { direction in
                    guard let index = metric.points.firstIndex(of: point) else { return }
                    let next = direction == .increment ? index + 1 : index - 1
                    if metric.points.indices.contains(next) { cursor = metric.points[next].version }
                }
        }
        .padding(18).foregroundStyle(.white)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.05, green: 0.12, blue: 0.2), .indigo.opacity(0.42)], startPoint: .bottomLeading, endPoint: .topTrailing)
                    .background(Color.black)
                RadialGradient(colors: [point.tint.opacity(0.25), .clear], center: .bottomLeading, startRadius: 0, endRadius: 300)
                Ellipse().stroke(.white.opacity(0.08)).scaleEffect(1.4).rotationEffect(.degrees(-15))
            }.clipped()
        }
        .environment(\.colorScheme, .dark)
    }

    private func notes(_ metric: PulseReport.Indicator, _ point: PulseReport.Reading, _ version: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let last = metric.lastChange, last.version != point.version {
                Button("Last change · v\(last.version)") { cursor = last.version }
            }
            Text(point.note).font(.headline)
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Text(metric.formula).font(.subheadline)
                    Text(metric.threshold).font(.footnote).foregroundStyle(BaryaTokens.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("How it’s measured").foregroundStyle(BaryaTokens.text)
            }
            if point.version > 0 {
                Button("Explain v\(point.version) in Black Box") { revision = point.version; mode = .blackBox }
            }
            Button("Gravity · " + metric.gravityNode) { trace = metric.gravityNode; mode = .gravity }
            Divider()
            Text("Current plan · v\(version)").font(.caption.monospaced())
            if let alert = metric.alert { Text(alert).font(.subheadline) }
            if let action = metric.recommendation { Text(action).font(.subheadline) }
            HStack {
                Button("Sentinel", action: openInbox)
                Button("Flight Plan") { flightID = metric.milestoneId; mode = .flightPlan }
            }
        }
        .padding(16).buttonStyle(.borderless)
    }
}

private struct PulseTrace: View {
    let metric: PulseReport.Indicator
    @Binding var cursor: Int?
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var revealed = false

    private var selection: Binding<String?> {
        Binding(get: { cursor.map(String.init) }, set: { if let value = $0 { cursor = Int(value) } })
    }

    var body: some View {
        let current = cursor ?? metric.points.last?.version
        let active = metric.points.first { $0.version == current }
        let tint = compact ? BaryaTokens.focus : active?.tint ?? .mint
        if let floor = metric.points.compactMap(metric.amount).min() {
            Chart(metric.points) { point in
                let x = String(point.version)
                if !compact && point.version == current {
                    RuleMark(x: .value("Revision", x)).foregroundStyle(.white.opacity(0.55)).lineStyle(.init(dash: [3, 4]))
                }
                if let amount = metric.amount(point) {
                    let group = metric.points.last { $0.version < point.version && $0.value == nil }?.version ?? -1
                    AreaMark(x: .value("Revision", x), yStart: .value("Low", floor), yEnd: .value(metric.name, amount), series: .value("Segment", group))
                        .foregroundStyle(.linearGradient(colors: [tint.opacity(0.34), .clear], startPoint: .top, endPoint: .bottom))
                        .alignsMarkStylesWithPlotArea().accessibilityHidden(true)
                    LineMark(x: .value("Revision", x), y: .value(metric.name, amount), series: .value("Segment", group))
                        .foregroundStyle(tint).lineStyle(.init(lineWidth: compact ? 1.5 : 2.5))
                        .accessibilityHidden(true)
                    PointMark(x: .value("Revision", x), y: .value(metric.name, amount))
                        .symbolSize(compact ? 6 : point.version == current ? 58 : 20)
                        .foregroundStyle(!compact && point.version == current ? Color.white : tint)
                        .accessibilityLabel("Revision \(x)").accessibilityValue(metric.display(point))
                }
            }
            .chartXScale(domain: metric.points.map { String($0.version) })
            .chartYScale(domain: .automatic(includesZero: false), range: .plotDimension(padding: compact ? 2 : 7))
            .chartYAxis(.hidden)
            .chartXAxis {
                if !compact {
                    AxisMarks(values: metric.points.map { String($0.version) }) { value in
                        AxisGridLine().foregroundStyle(.white.opacity(0.12))
                        AxisValueLabel {
                            if let label = value.as(String.self) { Text("v" + label).font(.caption2.monospaced()).foregroundStyle(.white) }
                        }
                    }
                }
            }
            .chartXSelection(value: selection)
            .chartPlotStyle { plot in
                plot.mask(alignment: .leading) { Rectangle().scaleEffect(x: compact || reduce || revealed ? 1 : 0, anchor: .leading) }
            }
            .onAppear { withAnimation(reduce || compact ? nil : .easeOut(duration: 0.32)) { revealed = true } }
            .accessibilityLabel(metric.name + " by revision")
        } else {
            Text(compact ? "···" : "Waiting for enough history").font(.footnote)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
