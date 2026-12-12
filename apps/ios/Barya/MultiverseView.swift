import Charts
import SwiftUI

struct MultiverseView: View {
    let store: WalletStore
    @State private var archived = false
    @State private var editing: Editing?
    @State private var selection: [UUID] = []
    @State private var currency = Currency.CAD
    @State private var days = 90
    @State private var anchor = Date.now
    @State private var result: MultiverseResult?
    @State private var problem: String?
    @State private var showQueue = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scenarios: [SavedScenario] { store.local.effectiveScenarios.filter { !$0.archived || archived } }
    private var request: MultiverseRequest {
        MultiverseRequest(currency: currency, anchorDate: ledgerDay(anchor), days: days,
                          scenarioIds: selection.filter { id in scenarios.contains { $0.id == id } })
    }
    private var pending: Bool { !store.local.queue.isEmpty }

    var body: some View {
        let names = Dictionary(uniqueKeysWithValues: store.local.effectiveScenarios.map { ($0.id, $0.name) })
        List {
            Section {
                Button("New scenario", systemImage: "plus") {
                    editing = Editing(draft: SavedScenario(baseVersion: store.wallet?.version ?? 0), original: nil)
                }
                Toggle("Show archived", isOn: $archived)
                if store.wallet?.plans.scenarios == nil {
                    Text("Connect to load saved scenarios.")
                } else if scenarios.isEmpty {
                    Text("No saved scenarios").foregroundStyle(BaryaTokens.muted)
                }
                ForEach(scenarios) { scenario in
                    HStack {
                        Button {
                            editing = Editing(draft: scenario, original: scenario)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(scenario.name)
                                if let parent = scenario.parentId {
                                    Label(names[parent].map { "Fork of " + $0 } ?? "Parent unavailable", systemImage: "arrow.triangle.branch")
                                        .font(.caption).foregroundStyle(BaryaTokens.muted)
                                }
                                Text([scenario.archived ? "Archived" : nil,
                                      scenario.refresh == "live" ? "Live" : "Pinned · v\(scenario.baseVersion)",
                                      "\(scenario.changes.count) changes"].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(BaryaTokens.muted)
                            }
                        }
                        .buttonStyle(.borderless)
                        Spacer()
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                if selection.contains(scenario.id) { selection.removeAll { $0 == scenario.id } }
                                else { selection = request.scenarioIds + [scenario.id] }
                            }
                        } label: {
                            Image(systemName: selection.contains(scenario.id) ? "checkmark.circle.fill" : "circle")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Compare \(scenario.name)")
                        .accessibilityValue(selection.contains(scenario.id) ? "Selected" : "Unselected")
                        .disabled(request.scenarioIds.count == 4 && !selection.contains(scenario.id))
                    }
                }
                SyncStatus(store: store) { showQueue = true }
            } header: { Text("Saved scenarios") }
            .orbitalRows()
            Section("Compare with current plan") {
                Picker("Currency", selection: $currency) {
                    ForEach(Currency.allCases) { Text($0.rawValue).tag($0) }
                }
                DatePicker("Project from", selection: $anchor, in: ...Date.now, displayedComponents: .date)
                Picker("Horizon", selection: $days) {
                    ForEach([30, 90, 180, 365], id: \.self) { Text("\($0) days").tag($0) }
                }.pickerStyle(.segmented)
                if request.scenarioIds.isEmpty { Text("Select up to four scenarios.").foregroundStyle(BaryaTokens.muted) }
                else if store.connection != .current || pending { Text("Sync the wallet to compare saved scenarios.") }
                else if let problem { Text(problem).foregroundStyle(BaryaTokens.negative) }
                else if let result { comparison(result) }
                else { Text("Calculating projections…") }
            }.orbitalRows()
            NavigationLink("Quick purchase or income preview") { ScenarioView(store: store) }
                .orbitalRows()
        }
        .orbitalList()
        .refreshable { await store.sync(); await evaluate() }
        .task(id: Query(request: request, version: store.wallet?.version, ready: store.connection == .current && !pending)) {
            await evaluate()
        }
        .sheet(isPresented: $showQueue) { QueueView(store: store) }
        .sheet(item: $editing) { item in
            if let wallet = store.wallet {
                ScenarioEditor(draft: item.draft, original: item.original, wallet: wallet, store: store, currency: currency) { updated in
                    if let original = item.original, !store.local.effectiveScenarios.contains(original) {
                        return "This scenario changed while you were editing. Reopen it to review the current version."
                    }
                    guard store.enqueue(Mutation(kind: .scenario, scenario: updated)) else {
                        return store.message ?? "Could not save this scenario on the device."
                    }
                    Task { await store.sync() }
                    return nil
                }
            }
        }
    }

    /// The draft and the saved version it started from, captured together so the sheet never sees one without the other.
    private struct Editing: Identifiable {
        let draft: SavedScenario
        let original: SavedScenario?
        var id: UUID { draft.id }
    }

    private struct Query: Equatable {
        let request: MultiverseRequest
        let version: Int?
        let ready: Bool
    }

    private func evaluate() async {
        let input = request
        result = nil
        problem = nil
        guard !input.scenarioIds.isEmpty, store.connection == .current, !pending else { return }
        do {
            let response = try await store.compare(input)
            guard !Task.isCancelled, input == request else { return }
            result = response
        } catch {
            if !Task.isCancelled, input == request { problem = error.localizedDescription }
        }
    }

    @ViewBuilder private func comparison(_ value: MultiverseResult) -> some View {
        let branches = [value.baseline] + value.branches
        Chart(branches) { branch in
            ForEach(branch.points) { point in
                if let cents = CostInTime.cents(point.balance) {
                    LineMark(x: .value("Day", point.date), y: .value("Cash", cents), series: .value("Branch", branch.id))
                        .foregroundStyle(by: .value("Branch", branch.id))
                }
            }
        }
        .chartLegend(.hidden)
        .chartForegroundStyleScale(domain: branches.map(\.id), range: palette)
        .chartXAxis { AxisMarks(values: [value.anchorDate, value.baseline.points.last?.date ?? value.anchorDate]) }
        .centsAxis(value.currency.rawValue)
        .frame(height: 180)
        .accessibilityLabel("Estimated cash by scenario")
        ForEach(Array(branches.enumerated()), id: \.element.id) { index, branch in
            if index > 0 {
                GravityLink(baseline: value.baseline, branch: branch, currency: value.currency)
            }
            DisclosureGroup {
                ForEach(branch.goals ?? []) { goal in LabeledContent(goal.name, value: goal.outcome) }
                let m = branch.metrics
                metric("Closing balance", m.endingBalance, value.currency)
                metric("Lowest balance", m.lowestBalance, value.currency)
                metric("Debt", m.debt, value.currency)
                metric("Net worth", m.netWorth, value.currency)
                LabeledContent("Shortfall days", value: String(m.shortfallDays))
                LabeledContent("Runway days", value: String(m.runwayDays))
                if let first = m.firstShortfall { LabeledContent("First shortfall", value: first) }
                ForEach(Array(branch.assumptions.enumerated()), id: \.offset) { _, text in Text(text).font(.footnote) }
            } label: {
                VStack(alignment: .leading) {
                    Label(branch.name, systemImage: "chart.line.uptrend.xyaxis").foregroundStyle(palette[index])
                    Text("\(Money.label(branch.metrics.endingBalance, currency: value.currency)) · v\(branch.evaluatedAt)")
                        .font(.subheadline.monospacedDigit())
                }
            }
        }
        Text("Estimated · \(value.anchorDate) · Wallet v\(value.walletVersion) · \(value.calculationVersion)")
            .font(.caption).foregroundStyle(BaryaTokens.muted)
    }
    private var palette: [Color] { [BaryaTokens.chartIncome, BaryaTokens.chartProjection, .orange, .purple, .teal] }
    private func metric(_ title: String, _ amount: String, _ currency: Currency) -> some View {
        LabeledContent(title, value: Money.label(amount, currency: currency)).monospacedDigit()
    }
}

private struct ScenarioEditor: View {
    @State var draft: SavedScenario
    let original: SavedScenario?
    let wallet: Wallet
    let store: WalletStore
    let currency: Currency
    let save: (SavedScenario) -> String?
    @State private var promoting = false
    @State private var problem: String?
    @State private var namingFork = false
    @State private var forkName = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Scenario") {
                    TextField("Scenario name", text: $draft.name)
                    Picker("Evaluation", selection: $draft.refresh) {
                        Text("Live").tag("live")
                        Text("Pinned · v\(draft.baseVersion)").tag("pinned")
                    }
                }
                Section("Hypothetical changes") {
                    ForEach(draft.changes.indices, id: \.self) { index in
                        NavigationLink {
                            AssumptionEditor(change: draft.changes[index], wallet: wallet, offers: draft.changes.compactMap(\.employment)) { draft.changes[index] = $0 }
                        } label: {
                            let item = draft.changes[index]
                            LabeledContent(item.description ?? item.kind.title, value: item.amount ?? item.date ?? "")
                        }
                    }.onDelete { draft.changes.remove(atOffsets: $0) }
                    NavigationLink("Add change") {
                        AssumptionEditor(change: .init(kind: .purchase, date: ledgerDay(.now)), wallet: wallet, offers: draft.changes.compactMap(\.employment)) {
                            draft.changes.append($0)
                        }
                    }.disabled(draft.changes.count >= 40)
                }
                if original != nil {
                    Button(draft.archived ? "Restore scenario" : "Archive scenario", systemImage: "archivebox") {
                        var updated = draft
                        updated.archived.toggle()
                        commit(updated)
                    }
                    Button("Fork scenario", systemImage: "arrow.triangle.branch") {
                        forkName = String(("Fork of " + draft.name).unicodeScalars.prefix(80))
                        namingFork = true
                    }
                    Button("Duplicate scenario", systemImage: "plus.square.on.square") { commit(draft.duplicate()) }
                    Button("Promote to plan", systemImage: "arrow.up.forward.circle") { promoting = true }
                        .disabled(draft != original || draft.changes.isEmpty)
                    if draft != original {
                        Text("Save your edits before promoting.").font(.footnote).foregroundStyle(BaryaTokens.muted)
                    }
                }
                if let problem { Text(problem).foregroundStyle(BaryaTokens.negative) }
            }
            .alert("Fork scenario", isPresented: $namingFork) {
                TextField("Fork name", text: $forkName)
                Button("Cancel", role: .cancel) {}
                Button("Create fork") { commit(draft.fork(named: forkName)) }
                    .disabled(!isSafeLabel(forkName.trimmingCharacters(in: .whitespacesAndNewlines), limit: 80))
            } message: {
                Text("The new branch inherits these assumptions and can be edited independently.")
            }
            .sheet(isPresented: $promoting) {
                if let original { PromoteSheet(scenario: original, store: store, currency: currency) { dismiss() } }
            }
            .navigationTitle(original == nil ? "New scenario" : "Edit scenario")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { commit(draft) }.disabled(!isSafeLabel(draft.name.trimmingCharacters(in: .whitespacesAndNewlines), limit: 80))
                }
            }
        }
    }
    private func commit(_ scenario: SavedScenario) {
        var cleaned = scenario
        cleaned.name = cleaned.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeLabel(cleaned.name, limit: 80) else {
            problem = "Enter a scenario name of up to 80 characters."
            return
        }
        problem = save(cleaned)
        if problem == nil { dismiss() }
    }
}
