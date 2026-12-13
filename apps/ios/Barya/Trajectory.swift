import Charts
import SwiftUI

/// Recorded cash joined to the server projection, plotted in exact minor units.
struct Trajectory: Equatable {
    struct Point: Identifiable, Equatable {
        var id: String { (projected ? "p" : "h") + civil }
        let civil: String
        let date: Date
        let cents: Int
        let projected: Bool
    }

    struct Mark: Identifiable, Equatable {
        let id: Int
        let civil: String
        let date: Date
        /// The day's projected balance, where the mark sits.
        let balance: Int
        let basis: Forecast.Basis
        let description: String
        let amount: Int64
    }

    let history: [Point]
    let projection: [Point]
    let marks: [Mark]
    let code: String

    init(history: [CashPoint], forecast: Forecast?, code: String) {
        self.code = code
        self.history = history.compactMap { point in
            Self.day(point.date).map { Point(civil: point.date, date: $0, cents: Self.cents(point.balance), projected: false) }
        }
        guard let forecast, let anchor = Self.day(forecast.anchorDate) else {
            projection = []
            marks = []
            return
        }
        // The projection starts from today's opening balance so the two lines join.
        let opening = Point(civil: forecast.anchorDate, date: anchor, cents: Int(CostInTime.cents(forecast.openingBalance) ?? 0), projected: true)
        let ahead = forecast.points.compactMap { point in
            Self.day(point.date).map { Point(civil: point.date, date: $0, cents: Int(CostInTime.cents(point.balance) ?? 0), projected: true) }
        }
        projection = [opening] + ahead
        let byDay = Dictionary(projection.map { ($0.civil, $0.cents) }, uniquingKeysWith: { _, last in last })
        marks = forecast.events.enumerated().compactMap { index, event in
            guard let date = Self.day(event.date), let balance = byDay[event.date] else { return nil }
            return Mark(id: index, civil: event.date, date: date, balance: balance, basis: event.basis,
                        description: event.description, amount: CostInTime.cents(event.amount) ?? 0)
        }
    }

    var all: [Point] { history.isEmpty ? projection : history + projection.dropFirst() }
    var isEmpty: Bool { history.isEmpty && projection.isEmpty }
    var low: Point? { all.min { $0.cents < $1.cents } }
    var hasNegative: Bool { all.contains { $0.cents < 0 } }

    /// The plotted day nearest to `date`.
    func nearest(_ date: Date) -> Point? {
        all.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    func summary() -> String {
        var parts: [String] = []
        if let today = projection.first ?? history.last {
            parts.append("\(FigureText.spoken(Int64(today.cents), code: code)) today")
        }
        if let low { parts.append("lowest \(FigureText.spoken(Int64(low.cents), code: code)) on \(displayDay(low.civil))") }
        if let last = projection.last, projection.count > 1 {
            parts.append("projected \(FigureText.spoken(Int64(last.cents), code: code)) on \(displayDay(last.civil))")
        }
        return "Cash trajectory, \(history.count) recorded days and \(max(0, projection.count - 1)) projected days: " + parts.joined(separator: ", ")
    }

    static func cents(_ value: Decimal) -> Int { NSDecimalNumber(decimal: value * 100).intValue }

    static func day(_ civil: String) -> Date? { parsedDay(civil) }
}

/// The trajectory band: history solid, projection dashed, a zero rule and event ticks by basis.
struct TrajectoryChart: View {
    let trajectory: Trajectory
    var height: CGFloat = 180
    /// When bound, a drag scrubs a crosshair across days.
    var selection: Binding<Trajectory.Point?>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    var body: some View {
        let selected = selection?.wrappedValue.flatMap { point in trajectory.all.first { $0.civil == point.civil } }
        return Chart {
            ForEach(trajectory.all) { point in
                AreaMark(x: .value("Date", point.date, unit: .day), y: .value("Balance", point.cents))
                    .foregroundStyle(LinearGradient(colors: [BaryaTokens.positive.opacity(0.24), .clear],
                                                    startPoint: .top, endPoint: .bottom))
                    .alignsMarkStylesWithPlotArea()
                    .interpolationMethod(.linear)
            }
            ForEach(trajectory.history) { point in
                LineMark(x: .value("Date", point.date, unit: .day), y: .value("Balance", point.cents), series: .value("Series", "Recorded"))
                    .foregroundStyle(BaryaTokens.positive)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.linear)
            }
            ForEach(trajectory.projection) { point in
                LineMark(x: .value("Date", point.date, unit: .day), y: .value("Balance", point.cents), series: .value("Series", "Projected"))
                    .foregroundStyle(BaryaTokens.positive)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [4, 5]))
                    .interpolationMethod(.linear)
            }
            RuleMark(y: .value("Zero", 0))
                .foregroundStyle(trajectory.hasNegative ? BaryaTokens.negative.opacity(0.8) : BaryaTokens.border)
                .lineStyle(StrokeStyle(lineWidth: 1))
            if let today = trajectory.projection.first {
                RuleMark(x: .value("Today", today.date, unit: .day))
                    .foregroundStyle(BaryaTokens.instrument.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [1, 3]))
            }
            ForEach(trajectory.marks) { mark in
                PointMark(x: .value("Date", mark.date, unit: .day), y: .value("Balance", mark.balance))
                    .symbol(by: .value("Basis", mark.basis.title))
                    .symbolSize(28)
                    .foregroundStyle(by: .value("Basis", mark.basis.title))
            }
            if let selected {
                RuleMark(x: .value("Selected", selected.date, unit: .day)).foregroundStyle(BaryaTokens.focus).lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("Selected", selected.date, unit: .day), y: .value("Balance", selected.cents))
                    .foregroundStyle(BaryaTokens.focus).symbolSize(60)
                    .annotation(position: .top, spacing: 8, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shortDay(selected.civil)).font(.caption2).foregroundStyle(BaryaTokens.muted)
                            Figure(Int64(selected.cents), code: trajectory.code, scale: .caption)
                        }
                        .padding(.vertical, 5)
                        .padding(.horizontal, 9)
                        .background(.regularMaterial, in: .rect(cornerRadius: 8))
                        .accessibilityHidden(true)
                    }
            }
        }
        .chartSymbolScale(["Confirmed": .circle, "Estimated": .diamond, "Planned": .triangle])
        .chartForegroundStyleScale(["Confirmed": BaryaTokens.text, "Estimated": BaryaTokens.focus, "Planned": BaryaTokens.warning])
        .chartLegend(.hidden)
        .centsAxis(trajectory.code)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(BaryaTokens.border.opacity(0.5))
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    .font(.caption2.monospaced())
                    .foregroundStyle(BaryaTokens.instrument)
            }
        }
        .chartPlotStyle { plot in
            plot.mask(alignment: .leading) {
                Rectangle().scaleEffect(x: revealed || reduceMotion ? 1 : 0, y: 1, anchor: .leading)
            }
        }
        .onAppear { withAnimation(reduceMotion ? nil : .spring(duration: 0.7, bounce: 0)) { revealed = true } }
        // Scrubbing starts after a short hold, so vertical swipes over the chart scroll the page.
        .modifier(Scrubbing(trajectory: trajectory, selection: selection))
        .frame(height: height)
        // Axis text stops growing at xxxLarge so the plot keeps its width; the data stays spoken in full below.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .animation(reduceMotion ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.32), value: trajectory)
        .accessibilityElement()
        .accessibilityLabel(trajectory.summary())
        .accessibilityChartDescriptor(TrajectoryDescriptor(trajectory: trajectory))
        .accessibilityIdentifier("cash-trajectory")
    }
}

/// Scrubs a crosshair across days when a selection is bound. Touch and hold, then slide: a vertical swipe always
/// scrolls the page (the hold fails as soon as the finger moves), a tap selects one day, and after a short hold
/// the selection follows the finger. VoiceOver reads the data through the Audio Graph instead.
private struct Scrubbing: ViewModifier {
    let trajectory: Trajectory
    let selection: Binding<Trajectory.Point?>?

    func body(content: Content) -> some View {
        if let selection {
            content.chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .simultaneousGesture(LongPressGesture(minimumDuration: 0.2)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .onChanged { value in
                                if case .second(true, let drag?) = value { select(drag.location, proxy, geometry, selection) }
                            })
                        .simultaneousGesture(SpatialTapGesture().onEnded { select($0.location, proxy, geometry, selection) })
                        .accessibilityHidden(true)
                }
            }
        } else {
            content
        }
    }

    private func select(_ location: CGPoint, _ proxy: ChartProxy, _ geometry: GeometryProxy, _ selection: Binding<Trajectory.Point?>) {
        guard let plot = proxy.plotFrame else { return }
        let x = location.x - geometry[plot].origin.x
        if let date: Date = proxy.value(atX: x), let point = trajectory.nearest(date) { selection.wrappedValue = point }
    }
}

/// Audio Graph data for the trajectory. Values are spoken from exact cents through each point's label.
struct TrajectoryDescriptor: AXChartDescriptorRepresentable {
    let trajectory: Trajectory

    func makeChartDescriptor() -> AXChartDescriptor {
        let all = trajectory.all
        let low = Double(all.map(\.cents).min() ?? 0) / 100, high = Double(all.map(\.cents).max() ?? 0) / 100
        let x = AXCategoricalDataAxisDescriptor(title: "Day", categoryOrder: all.map(\.civil))
        // Audio Graphs take doubles; they only position the tone, and the spoken label carries the exact amount.
        let y = AXNumericDataAxisDescriptor(title: "Balance in \(trajectory.code)", range: min(low, 0)...max(high, 0.01),
                                            gridlinePositions: [0]) { value in "\(Int(value.rounded())) \(trajectory.code)" }
        func series(_ name: String, _ points: [Trajectory.Point]) -> AXDataSeriesDescriptor {
            AXDataSeriesDescriptor(name: name, isContinuous: true, dataPoints: points.map { point in
                AXDataPoint(x: point.civil, y: Double(point.cents) / 100, additionalValues: [],
                            label: "\(displayDay(point.civil)), \(FigureText.spoken(Int64(point.cents), code: trajectory.code))")
            })
        }
        return AXChartDescriptor(title: "Cash trajectory", summary: trajectory.summary(), xAxis: x, yAxis: y, additionalAxes: [],
                                 series: [series("Recorded", trajectory.history), series("Projected", trajectory.projection)])
    }
}

enum ChartAxis {
    /// Compact axis money, such as $1.2K, from exact cents.
    static func label(_ cents: Int, code: String) -> String {
        let amount = Decimal(cents) / 100
        if #available(iOS 18.0, *) {
            return amount.formatted(.currency(code: code).precision(.significantDigits(1...3)).notation(.compactName))
        }
        return amount.formatted(.currency(code: code).precision(.fractionLength(0)))
    }
}

extension View {
    /// A trailing y-axis that labels exact-cent values as compact money.
    func centsAxis(_ code: String) -> some View {
        chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(BaryaTokens.border.opacity(0.5))
                AxisValueLabel {
                    if let cents = value.as(Int.self) { Text(ChartAxis.label(cents, code: code)) }
                }
                .font(.caption2.monospaced())
                .foregroundStyle(BaryaTokens.instrument)
            }
        }
    }
}
