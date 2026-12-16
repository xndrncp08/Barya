import SwiftUI

/// Future: the forecast, recorded history (Chronos), what-if comparisons (Multiverse) and Decision Lab.
struct FutureWorkspace: View {
    let store: WalletStore
    @Binding var mode: Mode
    let go: (InboxDestination) -> Void
    let openInbox: () -> Void
    @State private var pulseRevision: Int?
    @State private var trace: String?
    @State private var flightID: String?

    private var milestone: FlightPlan.Milestone? {
        guard let plan = store.local.flightPlan, plan.walletVersion == store.wallet?.version,
              plan.anchorDate == ledgerDay(.now) else { return nil }
        return plan.milestones.first { $0.id == flightID }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Mode: String, CaseIterable, Identifiable {
        case forecast = "Forecast", replay = "Replay", pulse = "Pulse", flightPlan = "Flight Plan", blackBox = "Black Box", gravity = "Gravity", goals = "Goals", history = "History", multiverse = "Multiverse", decisions = "Decisions"
        var id: Self { self }
        var icon: String {
            switch self {
            case .forecast: "chart.line.uptrend.xyaxis"
            case .replay: "backward.end"
            case .pulse: "waveform.path.ecg"
            case .flightPlan: "point.topleft.down.to.point.bottomright.curvepath"
            case .blackBox: "record.circle"
            case .gravity: "circle.hexagongrid"
            case .goals: "target"
            case .history: "clock.arrow.circlepath"
            case .multiverse: "arrow.triangle.branch"
            case .decisions: "flask"
            }
        }
    }

    private func destinations(_ items: [Mode]) -> some View {
        ForEach(items) { item in
            Button(item.rawValue, systemImage: item.icon) { mode = item }
                .accessibilityAddTraits(item == mode ? .isSelected : [])
        }
    }

    var body: some View {
        Group {
            if store.wallet == nil {
                WalletUnavailable(store: store)
            } else {
                switch mode {
                case .forecast: FutureView(store: store, open: { mode = $0 })
                case .replay: ReplayView(store: store).id(store.session?.user.id)
                case .pulse: PulseView(store: store, mode: $mode, trace: $trace, flightID: $flightID, revision: $pulseRevision, openInbox: openInbox)
                case .flightPlan: FlightPlanView(store: store, mode: $mode, go: go, openInbox: openInbox, selected: $flightID)
                case .blackBox: BlackBoxView(store: store, mode: $mode, trace: $trace, go: go, openInbox: openInbox, initial: pulseRevision)
                case .gravity: GravityView(store: store, initial: trace ?? milestone?.gravityNode ?? "Forecast")
                case .goals: GoalsView(store: store)
                case .history: ChronosView(store: store)
                case .multiverse: MultiverseView(store: store)
                case .decisions: DecisionLabView(store: store)
                }
            }
        }
        .transition(.opacity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: mode)
        .onChange(of: mode) { previous, next in
            if next != .blackBox { pulseRevision = nil }
            if next != .gravity { trace = nil }
            if previous != .flightPlan && next != .flightPlan { flightID = nil }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if mode != .flightPlan, let milestone {
                Button { mode = .flightPlan } label: {
                    VStack(alignment: .leading) {
                        Label("Flight Plan · " + displayDay(milestone.date), systemImage: "arrow.backward")
                        Text(milestone.title + (milestone.impact.map { " · " + $0 } ?? ""))
                            .foregroundStyle(.primary).lineLimit(2)
                    }
                    .font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                    .frame(minHeight: 48)
                }.background(.thinMaterial)
            }
        }
        .navigationTitle("Future")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 2) {
                let primary: [Mode] = [.forecast, .goals, .pulse]
                let visible = primary.contains(mode) ? primary : [.forecast, mode]
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(visible) { item in
                            Button { mode = item } label: {
                                Text(item.rawValue)
                                    .font(.subheadline.weight(item == mode ? .semibold : .regular))
                                    .foregroundStyle(item == mode ? BaryaTokens.text : BaryaTokens.muted)
                                    .padding(.horizontal, 9).frame(minHeight: 44)
                                    .background(.thinMaterial.opacity(item == mode ? 1 : 0), in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .accessibilityAddTraits(item == mode ? .isSelected : [])
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                Spacer(minLength: 0)
                Menu {
                    Section("Plan") { destinations([.forecast, .goals, .flightPlan]) }
                    Section("Understand") { destinations([.pulse, .gravity, .blackBox]) }
                    Section("Look back") { destinations([.replay, .history]) }
                    Section("Compare") { destinations([.multiverse, .decisions]) }
                } label: {
                    Label("Tools", systemImage: "square.grid.2x2").font(.subheadline).foregroundStyle(BaryaTokens.text).frame(minHeight: 44)
                }.accessibilityLabel("All tools")
            }
            .padding(.horizontal, 12)
            .background(.bar)
            .sensoryFeedback(.selection, trigger: mode)
        }
    }
}

/// Chronos: recorded daily cash, scrubbed with a slider or a drag on the chart.
struct ChronosView: View {
    let store: WalletStore
    @State private var currency = Currency.CAD
    @State private var days = 30
    @State private var offset = 0.0

    var body: some View {
        if let wallet = store.wallet { history(wallet) }
    }

    private func history(_ wallet: Wallet) -> some View {
        let points = wallet.cashHistory(in: currency, days: days)
        let selected = points[max(0, points.count - 1 - Int(offset))]
        let trajectory = Trajectory(history: points, forecast: nil, code: currency.rawValue)
        return List {
            Section {
                Picker("Currency", selection: $currency) {
                    ForEach(Currency.allCases) { item in Text(item.rawValue).tag(item) }
                }
                Picker("History", selection: $days) {
                    ForEach([7, 30, 90], id: \.self) { day in Text("\(day) days").tag(day) }
                }
                .onChange(of: days) { _, _ in offset = 0 }
            }
            .orbitalRows()
            Section {
                HStack(alignment: .firstTextBaseline) {
                    Text(displayDay(selected.date)).font(.subheadline).foregroundStyle(BaryaTokens.instrument)
                    Spacer()
                    Figure(Int64(Trajectory.cents(selected.balance)), code: currency.rawValue, scale: .section)
                }
                .accessibilityElement(children: .combine)
                TrajectoryChart(trajectory: trajectory, height: 200, selection: Binding(
                    get: { trajectory.history.first { $0.civil == selected.date } },
                    set: { point in
                        if let point, let index = points.firstIndex(where: { $0.date == point.civil }) {
                            offset = Double(points.count - 1 - index)
                        }
                    }))
                Slider(value: $offset, in: 0...Double(days - 1), step: 1) {
                    Text("Explore earlier days")
                }
                .accessibilityValue(Text("\(displayDay(selected.date)), \(Money.label(selected.balance, currency: currency))"))
            } header: {
                Text("Historical cash balance")
            } footer: {
                Text("Includes posted cash, chequing and savings activity through the selected day.")
            }
            .orbitalRows()
        }
        .orbitalList()
        .sensoryFeedback(.selection, trigger: offset)
    }
}
