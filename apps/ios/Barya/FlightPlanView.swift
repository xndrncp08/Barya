import SwiftUI

struct FlightPlan: Codable, Equatable {
    let walletVersion: Int
    let anchorDate, calculationVersion: String
    let sources: [String]
    let points: [Point]
    let milestones: [Milestone]

    struct Point: Codable, Equatable {
        let date, balance: String
    }

    struct Milestone: Codable, Equatable, Identifiable {
        let id, date, kind, basis, title, action, dependency: String
        let gravityNode: String?
        let attention: Bool
        let metric, amount, proposedDeadline: String?
        let goalId: UUID?

        var impact: String? {
            guard let metric, let amount else { return nil }
            return metric + " · " + Money.label(amount, currency: .CAD)
        }

        var topic: (label: String, icon: String) {
            switch kind {
            case "paycheck": ("Payroll", "banknote")
            case "obligation": ("Bill", "doc.text")
            case "debt": ("Credit", "creditcard")
            case "shortfall": ("Shortfall", "exclamationmark.triangle")
            case "goal": ("Savings", "target")
            case "opportunity": ("Opportunity", "sparkle")
            case "sentinel": ("Sentinel", "antenna.radiowaves.left.and.right")
            default: ("Scheduled", "calendar")
            }
        }
    }

    func proposedGoal(for step: Milestone, in local: LocalWallet) -> SavingsGoal? {
        guard local.queue.isEmpty, local.wallet?.version == walletVersion, anchorDate == ledgerDay(.now),
              let deadline = step.proposedDeadline,
              var goal = local.wallet?.plans.goals?.first(where: { $0.id == step.goalId }) else { return nil }
        goal.deadline = deadline
        return goal
    }
}

private extension Trajectory {
    init(plan: FlightPlan) {
        code = "CAD"
        history = []
        let days = plan.points.compactMap { point -> Point? in
            guard let date = parsedDay(point.date), let cents = CostInTime.cents(point.balance) else { return nil }
            return Point(civil: point.date, date: date, cents: Int(cents), projected: true)
        }
        projection = days
        marks = plan.milestones.enumerated().compactMap { index, step in
            guard step.kind == "paycheck" || step.kind == "obligation",
                  let point = days.first(where: { $0.civil == step.date }),
                  let basis = Forecast.Basis(rawValue: step.basis),
                  let amount = step.amount.flatMap(CostInTime.cents) else { return nil }
            return Mark(id: index, civil: point.civil, date: point.date, balance: point.cents,
                        basis: basis, description: step.title, amount: amount)
        }
    }
}

struct FlightPlanView: View {
    let store: WalletStore
    @Binding var mode: FutureWorkspace.Mode
    let go: (InboxDestination) -> Void
    let openInbox: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Binding var selected: String?
    @State private var filter = "All"
    @State private var error: String?
    @State private var reviewing: SavingsGoal?
    @State private var feedback = 0

    private var online: Bool { store.connection == .current }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text("Flight Plan").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader).id("top")
                    if let error { Text(error).foregroundStyle(BaryaTokens.negative) }
                    if let plan = store.local.flightPlan, plan.walletVersion == store.wallet?.version {
                        roadmap(plan, reader: reader)
                    } else if online && error == nil {
                        ProgressView("Building Flight Plan")
                    } else {
                        ContentUnavailableView("Sync to load Flight Plan", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .padding(16).frame(maxWidth: 650).frame(maxWidth: .infinity)
            }
            .background(OrbitalCanvas())
        }
        .onChange(of: store.wallet?.version) { reviewing = nil }
        .task(id: "\(store.wallet?.version ?? -1)-\(online)-\(ledgerDay(.now))") {
            guard online else { return }
            await load()
        }
        .refreshable { await store.sync(); if online { await load() } }
        .sensoryFeedback(.selection, trigger: selected)
        .sensoryFeedback(.success, trigger: feedback)
    }

    private func load() async {
        do {
            try await store.refreshFlightPlan()
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private func roadmap(_ plan: FlightPlan, reader: ScrollViewProxy) -> some View {
        let all = plan.milestones
        let alerts = all.filter(\.attention)
        let goals = all.filter { $0.kind == "goal" }
        let choices = ["All"] + (alerts.isEmpty ? [] : ["Attention"]) + (goals.isEmpty ? [] : ["Goals"])
        let active = choices.contains(filter) ? filter : "All"
        let steps = active == "Goals" ? goals : active == "Attention" ? alerts : all
        Text("90 days · CAD · \(plan.anchorDate) · v\(plan.walletVersion)")
            .font(.caption.monospaced()).foregroundStyle(BaryaTokens.muted)
        if !online || !store.local.queue.isEmpty || plan.anchorDate != ledgerDay(.now) {
            Text("Saved plan. Pending changes appear after sync.").font(.footnote)
        }
        if choices.count > 1 {
            Picker("Milestones", selection: Binding(get: { active }, set: { filter = $0; selected = nil })) {
                ForEach(choices, id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.segmented)
        }
        if let step = steps.first(where: { $0.id == selected }) ?? steps.first(where: { $0.kind == "shortfall" }) ?? steps.first {
            VStack(spacing: 0) {
                FlightChart(trajectory: Trajectory(plan: plan), day: step.date, alert: step.attention)
                detail(plan, step).id(step.id).transition(.opacity)
            }
            .background(.regularMaterial, in: .rect(cornerRadius: 24))
            .clipShape(.rect(cornerRadius: 24))
            .animation(reduce ? nil : .snappy, value: step.id)
            Text("Milestones · \(steps.count)").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(steps) { item in
                Button {
                    withAnimation(reduce ? nil : .snappy) {
                        selected = item.id
                        reader.scrollTo("top", anchor: .top)
                    }
                } label: {
                    milestone(item, current: item.id == step.id, last: item.id == steps.last?.id)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(item.id == step.id ? .isSelected : [])
            }
        }
        DisclosureGroup("Calculation and sources") {
            Text(([plan.calculationVersion] + plan.sources).joined(separator: "\n")).font(.footnote)
        }
    }

    private func milestone(_ item: FlightPlan.Milestone, current: Bool, last: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.topic.icon)
                .foregroundStyle(current ? Color.white : item.attention ? BaryaTokens.negative : BaryaTokens.focus)
                .frame(width: 36, height: 36)
                .background(current ? Color.indigo.gradient : Color.secondary.opacity(0.12).gradient, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(displayDay(item.date) + " · " + item.topic.label + (item.attention ? " · Review" : ""))
                    .font(.caption.monospaced()).foregroundStyle(BaryaTokens.muted)
                Text(item.title).font(.headline)
                if let impact = item.impact { Text(impact).font(.subheadline.monospacedDigit()) }
            }
            Spacer(minLength: 0)
        }
        .padding(10).contentShape(Rectangle())
        .background(alignment: .leading) {
            if !last {
                Rectangle().fill(BaryaTokens.border).frame(width: 1).padding(.top, 24).offset(x: 28, y: 22)
                    .padding(.bottom, -24)
            }
        }
        .background(BaryaTokens.focus.opacity(current ? 0.1 : 0), in: .rect(cornerRadius: 16))
    }

    private func open(_ target: FutureWorkspace.Mode, from step: FlightPlan.Milestone) {
        selected = step.id
        mode = target
    }

    private func detail(_ plan: FlightPlan, _ step: FlightPlan.Milestone) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(step.topic.label + " · " + displayDay(step.date) + " · " + step.basis, systemImage: step.topic.icon)
                .font(.caption.weight(.medium)).foregroundStyle(BaryaTokens.muted)
            Text(step.title).font(.title2.bold())
            if let impact = step.impact { Text(impact).font(.headline.monospacedDigit()) }
            Text(step.action)
            Text(step.dependency).font(.footnote).foregroundStyle(BaryaTokens.muted)
            if let goal = plan.proposedGoal(for: step, in: store.local) {
                Button("Review deadline") { reviewing = goal }
                    .buttonStyle(.borderedProminent)
                    .alert("Change goal deadline?", isPresented: Binding(get: { reviewing != nil }, set: { if !$0 { reviewing = nil } }), presenting: reviewing) { proposal in
                        Button("Cancel", role: .cancel) {}
                        Button("Confirm deadline") {
                            guard plan.proposedGoal(for: step, in: store.local) == proposal,
                                  store.enqueue(Mutation(kind: .goal, goal: proposal)) else {
                                error = "Sync and review this deadline again."
                                return
                            }
                            feedback += 1
                            Task { await store.sync() }
                        }
                    } message: { proposal in
                        Text("Move \(proposal.name) from \(step.date) to \(proposal.deadline)? This estimate can change. Equal priorities may reorder after sync. No money moves.")
                    }
            }
            HStack {
                switch step.kind {
                case "sentinel": Button("Inbox", action: openInbox)
                case "paycheck": Button("Paycheques") { go(.paycheques) }
                case "obligation": Button("Forecast") { open(.forecast, from: step) }
                case "debt", "scheduled": Button("Money") { go(.money) }
                case "goal": Button("Goals") { open(.goals, from: step) }
                case "opportunity": Button("Multiverse") { open(.multiverse, from: step) }
                default: Button("Decision Lab") { open(.decisions, from: step) }
                }
                Spacer()
                Menu("Explore", systemImage: "arrow.up.right.circle") {
                    Button("Trace in Gravity") { open(.gravity, from: step) }
                    Button("Multiverse") { open(.multiverse, from: step) }
                    Button("Decision Lab") { open(.decisions, from: step) }
                    Button("Goals") { open(.goals, from: step) }
                }
            }.buttonStyle(.bordered).controlSize(.large)
        }.padding(16)
    }
}

private struct FlightChart: View {
    let trajectory: Trajectory
    let day: String
    let alert: Bool
    @State private var scrub: Trajectory.Point?
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let point = scrub ?? trajectory.projection.first { $0.civil == day }
        VStack(alignment: .leading, spacing: 8) {
            if let point {
                Text((point == trajectory.projection.first ? "Opening cash" : "Estimated cash") + " · " + displayDay(point.civil))
                    .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.9))
                Figure(Int64(point.cents), scale: .workspace, tone: .white)
                    .contentTransition(reduce ? .identity : .numericText())
            }
            TrajectoryChart(trajectory: trajectory, height: 144, selection: Binding(get: { point }, set: { scrub = $0 }))
        }
        .padding(16).environment(\.colorScheme, .dark)
        .background {
            ZStack {
                Color(red: 0.04, green: 0.1, blue: 0.18)
                RadialGradient(colors: [(alert ? Color.indigo : .teal).opacity(0.58), .clear],
                               center: .topTrailing, startRadius: 5, endRadius: 320)
                Ellipse().stroke(.white.opacity(0.09)).scaleEffect(1.4).rotationEffect(.degrees(-18))
            }.clipped()
        }
        .onChange(of: day) { scrub = nil }
        .sensoryFeedback(.selection, trigger: scrub?.civil)
    }
}
