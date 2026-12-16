import Charts
import SwiftUI

struct SavingsGoal: Codable, Equatable, Identifiable {
    enum Strategy: String, Codable, CaseIterable {
        case weekly, payday
    }

    var id = UUID()
    var name = ""
    var target = ""
    var deadline: String
    var startDate = ledgerDay(.now)
    var priority = 3
    var strategy = Strategy.weekly
    var amount: String?
    var percent: Int?
    var envelope: String?
}

struct GoalProjection: Codable, Equatable, Identifiable {
    let id: UUID
    let name, target, deadline, funded, projected, explanation: String
    let completion, requiredWeekly, shortfall: String?
    let points: [Point]

    struct Point: Codable, Equatable, Identifiable {
        var id: String { date }
        let date, amount: String
    }

    var outcome: String {
        (completion.map(displayDay) ?? "Beyond forecast") + " · " + Money.label(projected, currency: .CAD) + " projected"
    }
}

struct SavedGoalForecast: Codable, Equatable {
    let version: Int
    let day: String
    let goals: [GoalProjection]
}

struct GoalsView: View {
    let store: WalletStore
    @State private var editing: SavingsGoal?
    @State private var comparison: SavedScenario?
    @State private var error: String?
    @State private var feedback = 0

    private struct Revision: Equatable {
        let version: Int?
        let online: Bool
        let day: String
    }

    private var online: Bool { store.connection == .current }

    var body: some View {
        let goals = store.local.effectiveGoals.sorted {
            ($0.priority, $0.deadline, $0.id.uuidString) < ($1.priority, $1.deadline, $1.id.uuidString)
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Pane {
                    Text("Savings goals").font(.title.weight(.semibold)).tracking(-0.8).accessibilityAddTraits(.isHeader)
                    Text("Set aside CAD cash virtually and leave room for scheduled bills.").foregroundStyle(BaryaTokens.muted)
                    Button("New goal", systemImage: "plus") {
                        let date = Calendar.current.date(byAdding: .day, value: 90, to: .now) ?? .now
                        editing = SavingsGoal(deadline: ledgerDay(date))
                    }
                    .buttonStyle(PrimaryAction())
                }
                if !online {
                    Text("You can edit goals offline. Saved projections show their calculation date.").foregroundStyle(BaryaTokens.muted)
                } else if let error {
                    Text(error).foregroundStyle(BaryaTokens.negative)
                }
                if goals.isEmpty {
                    ContentUnavailableView("No goals yet", systemImage: "scope",
                                           description: Text("Choose a target and see what fits around upcoming pay and bills.").foregroundStyle(BaryaTokens.muted))
                }
                ForEach(goals) { goal in
                    let queued = store.local.queue.contains { $0.mutation.goal?.id == goal.id }
                    Pane {
                        HStack {
                            Text(goal.name).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                            Spacer()
                            Button("Edit goal", systemImage: "pencil") { editing = goal }.labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        Text("\(Money.label(goal.target, currency: .CAD)) by \(displayDay(goal.deadline)) · Priority \(goal.priority)")
                        if goal.strategy == .weekly {
                            Text("\(Money.label(goal.amount ?? "0", currency: .CAD)) weekly").foregroundStyle(BaryaTokens.muted)
                        } else {
                            Text("\(goal.percent ?? 0)% of net pay").foregroundStyle(BaryaTokens.muted)
                        }
                        if let envelope = goal.envelope {
                            Text("Autopilot envelope: \(envelope)").foregroundStyle(BaryaTokens.muted)
                        }
                        if queued {
                            Label("Waiting to sync", systemImage: "clock")
                        } else if let projection = store.local.goalForecast, projection.version == store.wallet?.version,
                                  let item = projection.goals.first(where: { $0.id == goal.id }) {
                            GoalTrajectory(goal: item)
                            Text("As of \(displayDay(projection.day))").accessibilityLabel("As of \(displayDay(projection.day)), ledger version \(projection.version)").font(.caption).foregroundStyle(BaryaTokens.instrument)
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 650)
            .frame(maxWidth: .infinity)
        }
        .background(OrbitalCanvas())
        .task(id: Revision(version: store.wallet?.version, online: online, day: ledgerDay(.now))) {
            guard online, !goals.isEmpty else { return }
            do {
                try await store.refreshGoals()
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .refreshable { await store.sync() }
        .sensoryFeedback(.success, trigger: feedback)
        .sheet(item: $editing, onDismiss: {
            if let comparison { showingComparison = comparison }
        }) { goal in
            GoalEditor(goal: goal, saved: goals.contains { $0.id == goal.id }, online: online, save: save) { alternative in
                comparison = SavedScenario(name: String((alternative.name + " strategy").prefix(80)), baseVersion: store.wallet?.version ?? 0, goal: alternative)
            }
            .orbitalSheet()
        }
        .sheet(item: $showingComparison, onDismiss: { comparison = nil }) { scenario in
            GoalComparison(store: store, scenario: scenario, save: save).orbitalSheet()
        }
    }

    @State private var showingComparison: SavedScenario?

    private func save(_ mutation: Mutation) -> Bool {
        guard store.enqueue(mutation) else { return false }
        feedback += 1
        Task { await store.sync() }
        return true
    }
}

private struct GoalTrajectory: View {
    let goal: GoalProjection
    @State private var selected: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let point = selected.flatMap { date in goal.points.first { $0.date == ledgerDay(date) } } ?? goal.points.first
        let amount = CostInTime.cents(point?.amount ?? goal.funded) ?? 0
        VStack(alignment: .leading, spacing: 8) {
            InstrumentLabel("Estimated set-aside through \(displayDay(point?.date ?? goal.deadline))")
            Figure(amount, scale: .workspace, tone: BaryaTokens.positive)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion || selected != nil ? nil : .smooth(duration: 0.2), value: amount)
            Chart {
                ForEach(goal.points) { item in
                    if let date = parsedDay(item.date), let minor = CostInTime.cents(item.amount) {
                        AreaMark(x: .value("Day", date, unit: .day), y: .value("Funding", minor))
                            .foregroundStyle(.linearGradient(colors: [BaryaTokens.positive.opacity(0.28), .clear], startPoint: .top, endPoint: .bottom))
                            .alignsMarkStylesWithPlotArea()
                            .accessibilityHidden(true)
                        LineMark(x: .value("Day", date, unit: .day), y: .value("Estimated funding", minor))
                            .foregroundStyle(BaryaTokens.positive)
                            .lineStyle(.init(lineWidth: 2, dash: [5, 3]))
                            .accessibilityLabel(displayDay(item.date))
                            .accessibilityValue(Money.label(item.amount, currency: .CAD))
                    }
                }
                RuleMark(y: .value("Target", CostInTime.cents(goal.target) ?? 0))
                    .foregroundStyle(BaryaTokens.instrument).lineStyle(.init(dash: [2, 4]))
                if let selected {
                    RuleMark(x: .value("Selected", selected, unit: .day)).foregroundStyle(BaryaTokens.focus)
                }
            }
            .centsAxis("CAD")
            .chartXSelection(value: $selected)
            .frame(height: 164)
            .accessibilityLabel("\(goal.name) estimated funding")
            Text(goal.outcome).font(.subheadline.weight(.semibold))
            if let weekly = goal.requiredWeekly {
                Text("\(Money.label(weekly, currency: .CAD)) needed each week")
            }
            if let shortfall = goal.shortfall, (CostInTime.cents(shortfall) ?? 0) > 0 {
                Text("\(Money.label(shortfall, currency: .CAD)) short by the deadline").foregroundStyle(BaryaTokens.negative)
            }
            Text(goal.explanation).font(.footnote).foregroundStyle(BaryaTokens.muted)
        }
        .sensoryFeedback(.selection, trigger: point?.date)
    }
}

private struct GoalEditor: View {
    @State var goal: SavingsGoal
    let saved: Bool
    let online: Bool
    let save: (Mutation) -> Bool
    let compare: (SavingsGoal) -> Void
    @Environment(\.dismiss) private var dismiss

    private var prepared: SavingsGoal {
        var value = goal
        value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let envelope = value.envelope?.trimmingCharacters(in: .whitespacesAndNewlines)
        value.envelope = envelope?.isEmpty == false ? envelope : nil
        value.target = Money.wire(value.target, allowNegative: false) ?? ""
        if value.strategy == .weekly {
            value.percent = nil
            value.amount = Money.wire(value.amount ?? "", allowNegative: false)
        } else { value.amount = nil }
        return value
    }

    private var valid: Bool {
        let value = prepared
        let maximum: Int64 = 10_000_000_000
        return value.deadline >= value.startDate && isSafeLabel(value.name, limit: 80) && (value.envelope.map { isSafeLabel($0, limit: 60) } ?? true)
            && (1...maximum).contains(CostInTime.cents(value.target) ?? 0)
            && (value.strategy == .weekly ? (1...maximum).contains(CostInTime.cents(value.amount ?? "") ?? 0)
                : (1...100).contains(value.percent ?? 0))
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Goal name", text: $goal.name)
                TextField("Target (CAD)", text: $goal.target).keyboardType(.decimalPad)
                DatePicker("Deadline", selection: Binding(
                    get: { parsedDay(goal.deadline) ?? .now }, set: { goal.deadline = ledgerDay($0) }
                ), displayedComponents: .date)
                Picker("Priority", selection: $goal.priority) {
                    ForEach(1...5, id: \.self) { number in Text(number == 1 ? "1 · Highest" : String(number)).tag(number) }
                }
                Picker("Funding strategy", selection: $goal.strategy) {
                    Text("Weekly amount").tag(SavingsGoal.Strategy.weekly)
                    Text("Share of net pay").tag(SavingsGoal.Strategy.payday)
                }
                if goal.strategy == .weekly {
                    TextField("Weekly contribution (CAD)", text: Binding(
                        get: { goal.amount ?? "" }, set: { goal.amount = $0 }
                    )).keyboardType(.decimalPad)
                } else {
                    TextField("Share of net pay (%)", value: $goal.percent, format: .number).keyboardType(.numberPad)
                }
                TextField("Autopilot envelope (optional)", text: Binding(
                    get: { goal.envelope ?? "" }, set: { goal.envelope = $0 }
                ))
                Button("Save goal") { if save(Mutation(kind: .goal, goal: prepared)) { dismiss() } }.disabled(!valid)
                if online {
                    Button("Compare strategy") { compare(prepared); dismiss() }.disabled(!valid)
                }
                if saved {
                    Button("Remove goal", role: .destructive) {
                        if save(Mutation(kind: .retire, retire: .init(kind: .goal, id: goal.id))) { dismiss() }
                    }
                }
            }
            .navigationTitle(saved ? "Edit goal" : "New savings goal")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct GoalComparison: View {
    let store: WalletStore
    let scenario: SavedScenario
    let save: (Mutation) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var result: MultiverseResult?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(BaryaTokens.negative) }
                else if let result {
                    Section("Current plan") {
                        ForEach(result.baseline.goals ?? []) { goal in LabeledContent(goal.name, value: goal.outcome) }
                    }
                    Section("Hypothetical strategy") {
                        ForEach(result.branches.first?.goals ?? []) { goal in LabeledContent(goal.name, value: goal.outcome) }
                    }
                    Button("Save to Multiverse") {
                        if save(Mutation(kind: .scenario, scenario: scenario)) { dismiss() }
                    }
                } else { ProgressView("Comparing strategies") }
            }
            .orbitalList()
            .navigationTitle("Compare funding")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task {
                do {
                    result = try await store.compare(MultiverseRequest(currency: .CAD, anchorDate: ledgerDay(.now), days: 365, draft: scenario))
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        }
    }
}
