import SwiftUI

/// A rule: a trigger, optional conditions and virtual actions. Actions never move money or create ledger entries.
struct Automation: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var enabled = false
    var since: Int?
    var trigger = Trigger()
    var conditions: [Condition] = []
    var actions = [Action()]

    struct Trigger: Codable, Equatable {
        var kind = Kind.paychequeReconciled
        var days: Int?
        var threshold: String?

        enum Kind: String, Codable, CaseIterable {
            case paychequeReconciled = "paycheque_reconciled", shiftChanged = "shift_changed", transactionRecorded = "transaction_recorded",
                 billUpcoming = "bill_upcoming", balanceBelow = "balance_below", savingsMilestone = "savings_milestone"
            var title: String {
                switch self {
                case .paychequeReconciled: "A paycheque is confirmed"
                case .shiftChanged: "My shifts change"
                case .transactionRecorded: "A transaction is recorded"
                case .billUpcoming: "A bill is coming up"
                case .balanceBelow: "Projected cash falls below"
                case .savingsMilestone: "Savings reach"
                }
            }
            var symbol: String {
                switch self {
                case .paychequeReconciled: "checkmark.seal"
                case .shiftChanged: "clock"
                case .transactionRecorded: "list.bullet.rectangle"
                case .billUpcoming: "calendar.badge.clock"
                case .balanceBelow: "arrow.down.to.line"
                case .savingsMilestone: "flag.checkered"
                }
            }
            var hasThreshold: Bool { self == .balanceBelow || self == .savingsMilestone }
        }
    }

    struct Condition: Codable, Equatable {
        var field = Field.description
        var op = Op.contains
        var value = ""

        enum Field: String, Codable, CaseIterable { case amount, description }
        enum Op: String, Codable {
            case gt, lt, contains, equals
            var title: String {
                switch self {
                case .gt: "is more than"
                case .lt: "is less than"
                case .contains: "contains"
                case .equals: "is exactly"
                }
            }
        }
    }

    struct Action: Codable, Equatable {
        var kind = Kind.allocate
        var envelope: String? = ""
        var mode: Mode? = .percent
        var amount: String? = "10"
        var category: String?
        var title: String?
        var days: Int?

        enum Kind: String, Codable, CaseIterable {
            case allocate, reserveBills = "reserve_bills", categorize, summary, inboxItem = "inbox_item", notify
            var title: String {
                switch self {
                case .allocate: "Set money aside in an envelope"
                case .reserveBills: "Reserve upcoming bills"
                case .categorize: "Categorize the transaction"
                case .summary: "Add a summary to the inbox"
                case .inboxItem: "Add an inbox item"
                case .notify: "Send a notification"
                }
            }
        }
        enum Mode: String, Codable { case fixed, percent }

        /// A fresh action of a kind, with the web's defaults.
        static func blank(_ kind: Kind) -> Self {
            switch kind {
            case .allocate: Action()
            case .reserveBills: Action(kind: kind, envelope: nil, mode: nil, amount: nil, days: 14)
            default: Action(kind: kind, envelope: nil, mode: nil, amount: nil)
            }
        }
    }

    /// The rule as one sentence, worded as the web describes it.
    var sentence: String {
        let cad = { (value: String) in Money.label(value, currency: .CAD) }
        var when = trigger.kind.title + (trigger.threshold.map { " " + cad($0) } ?? "")
        if trigger.kind == .billUpcoming { when += " within \(trigger.days ?? 7) days" }
        let tests = conditions.map { "\($0.field.rawValue) \($0.op.title) \($0.field == .amount ? cad($0.value) : "“\($0.value)”")" }
        let then = actions.map { action -> String in
            switch action.kind {
            case .allocate: "set aside \(action.mode == .percent ? "\(action.amount ?? "")%" : cad(action.amount ?? "0")) in \(action.envelope ?? "")"
            case .reserveBills: "reserve bills due within \(action.days ?? 14) days"
            case .categorize: "categorize as \(action.category ?? "")"
            case .summary: "add a summary"
            case .inboxItem, .notify: "\(action.kind == .notify ? "notify" : "add to inbox"): \(action.title ?? "")"
            }
        }
        return "When \(when.prefix(1).lowercased() + when.dropFirst())\(tests.isEmpty ? "" : ", if " + tests.joined(separator: " and ")), \(then.joined(separator: ", then "))."
    }
}

extension Automation {
    /// Normalizes amounts to the API's form, or explains what is missing.
    mutating func normalize() -> String? {
        var rule = self
        defer { self = rule }
        rule.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeLabel(rule.name, limit: 80) else { return "Enter a rule name of up to 80 characters." }
        if rule.trigger.kind.hasThreshold {
            guard let amount = rule.trigger.threshold.flatMap({ Money.wire($0, allowNegative: false) }) else { return "Enter the trigger amount." }
            rule.trigger.threshold = amount
        }
        for index in rule.conditions.indices {
            let value = rule.conditions[index].value.trimmingCharacters(in: .whitespacesAndNewlines)
            if rule.conditions[index].field == .amount {
                guard let amount = Money.wire(value, allowNegative: false) else { return "Enter an amount for each amount condition." }
                rule.conditions[index].value = amount
            } else {
                guard isSafeLabel(value, limit: 80) else { return "Enter text for each description condition." }
                rule.conditions[index].value = value
            }
        }
        for index in rule.actions.indices {
            var action = rule.actions[index]
            switch action.kind {
            case .allocate:
                let envelope = (action.envelope ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard isSafeLabel(envelope, limit: 60), let amount = action.amount.flatMap({ Money.wire($0, allowNegative: false) }),
                      action.mode != .percent || (Money.decimal(amount) ?? 0) <= 100 else {
                    return "Each allocation needs an envelope and an amount, or a percent up to 100."
                }
                action.envelope = envelope
                action.amount = amount
            case .categorize:
                let category = (action.category ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard isSafeLabel(category, limit: 40) else { return "Enter a category of up to 40 characters." }
                action.category = category
            case .inboxItem, .notify:
                let title = (action.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard isSafeLabel(title, limit: 120) else { return "Enter a message of up to 120 characters." }
                action.title = title
            case .reserveBills, .summary:
                break
            }
            rule.actions[index] = action
        }
        return nil
    }
}

extension Automation {
    // The server may send null rather than an empty condition list.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        since = try c.decodeIfPresent(Int.self, forKey: .since)
        trigger = try c.decode(Trigger.self, forKey: .trigger)
        conditions = try c.decodeIfPresent([Condition].self, forKey: .conditions) ?? []
        actions = try c.decodeIfPresent([Action].self, forKey: .actions) ?? []
    }
}

struct AutopilotRequest: Encodable, Equatable {
    let anchorDate: String
    let dryRun: Bool
    var automationId: UUID?
}

struct AutopilotRecord: Codable, Equatable {
    let kind: String
    var envelope: String?
    var amount: String?
    var entryId: String?
    var category: String?
    var title: String?
    var detail: String?
    var notify: Bool?
}

struct AutopilotRun: Codable, Equatable {
    let id: String
    let automationId: UUID
    let automation: String
    let triggerKey: String
    let trigger: String
    let status: String
    var error: String?
    let records: [AutopilotRecord]
    let revision: Int
}

struct AutopilotResult: Codable, Equatable {
    let walletVersion: Int
    let dryRun: Bool
    let runs: [AutopilotRun]
    let history: [AutopilotRun]
    let envelopes: [Envelope]
    let rules: [Automation]

    struct Envelope: Codable, Equatable {
        let name: String
        let amount: String
    }
}

extension AutopilotResult {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        walletVersion = try c.decode(Int.self, forKey: .walletVersion)
        dryRun = try c.decode(Bool.self, forKey: .dryRun)
        runs = try c.decodeIfPresent([AutopilotRun].self, forKey: .runs) ?? []
        history = try c.decodeIfPresent([AutopilotRun].self, forKey: .history) ?? []
        envelopes = try c.decodeIfPresent([Envelope].self, forKey: .envelopes) ?? []
        rules = try c.decodeIfPresent([Automation].self, forKey: .rules) ?? []
    }
}

struct AutopilotView: View {
    let store: WalletStore
    @State private var editing: Automation?
    @State private var previewing: UUID?
    @State private var preview: AutopilotResult?
    @State private var previewProblem: String?
    @State private var busy = false
    @State private var ran: AutopilotResult?
    @State private var problem: String?
    @State private var saved = 0
    @State private var showQueue = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var result: AutopilotResult? { store.local.autopilot }
    private var rules: [Automation] { store.local.effectiveRules }
    private var offline: Bool { store.connection != .current }
    private var queued: Set<UUID> { Set(store.local.queue.compactMap { $0.mutation.automation?.id }) }
    private var version: Int { store.wallet?.version ?? 0 }
    private var fresh: Bool { result != nil && rules.isEmpty && result?.history.isEmpty == true && result?.envelopes.isEmpty == true }

    var body: some View {
        List {
            Section {
                // Icon and text laid out explicitly so the note always wraps in full at every text size.
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "lock.shield").accessibilityHidden(true)
                    Text("Autopilot never moves money and never creates ledger entries. Its actions are virtual: envelope allocations, categories and inbox messages. Enabled rules run after each sync while Barya is open, and each event runs a rule only once.")
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.footnote).foregroundStyle(BaryaTokens.muted)
            }
            .listRowBackground(Color.clear)

            if !store.local.queue.isEmpty || offline {
                Section("On this device") {
                    if offline { Label("Rules you save here sync when you reconnect. Previews and runs need a connection.", systemImage: "wifi.slash").font(.subheadline) }
                    SyncStatus(store: store) { showQueue = true }
                }
                .orbitalRows()
            }

            if fresh {
                start
            } else {
                rulesSection
            }
            if let rule = rules.first(where: { $0.id == previewing }) { previewSection(rule) }
            if let problem {
                Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(BaryaTokens.negative) }.orbitalRows()
            }
            if let ran {
                Section {
                    Label("Autopilot ran \(ran.runs.count) \(ran.runs.count == 1 ? "time" : "times") at ledger version \(ran.walletVersion).", systemImage: "checkmark.circle")
                        .foregroundStyle(BaryaTokens.positive)
                }
                .orbitalRows()
            }
            if let result, !fresh {
                Section {
                    if result.envelopes.isEmpty {
                        Text("Allocations from successful runs add up here.").foregroundStyle(BaryaTokens.muted)
                    }
                    ForEach(result.envelopes, id: \.name) { envelope in
                        LabeledContent {
                            Text(Money.label(envelope.amount, currency: .CAD)).monospacedDigit().contentTransition(.numericText())
                        } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(envelope.name)
                                    Text("Set aside by Autopilot; your account balances are unchanged").font(.caption).foregroundStyle(BaryaTokens.muted)
                                }
                            } icon: { Image(systemName: "tray.full") }
                        }
                    }
                } header: {
                    HStack { Text("Envelopes"); Spacer(); Text("Virtual allocations").font(.caption) }
                }
                .orbitalRows()
                Section {
                    if result.history.isEmpty { Text("No runs yet.").foregroundStyle(BaryaTokens.muted) }
                    ForEach(result.history, id: \.id) { run in runRow(run) }
                } header: {
                    HStack {
                        Text("History")
                        Spacer()
                        Button("Run now", systemImage: "play.fill") { Task { await run(nil) } }
                            .font(.caption.weight(.semibold))
                            .disabled(!rules.contains(where: \.enabled) || busy || offline || !store.local.queue.isEmpty)
                    }
                }
                .orbitalRows()
            }
        }
        .headerProminence(.increased)
        .navigationTitle("Autopilot")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New rule", systemImage: "plus") { editing = Automation(since: version) }.disabled(store.wallet == nil)
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: rules)
        .animation(reduceMotion ? nil : .snappy, value: previewing)
        .sensoryFeedback(.success, trigger: saved)
        .task(id: store.wallet?.version) { await store.refreshAutopilot() }
        .task(id: PreviewKey(rule: previewing, version: store.wallet?.version, online: !offline)) { await loadPreview() }
        .refreshable {
            await store.sync()
            await store.refreshAutopilot(force: true)
        }
        .sheet(isPresented: $showQueue) { QueueView(store: store) }
        .sheet(item: $editing) { rule in
            RuleEditor(rule: rule, version: version, isNew: !rules.contains { $0.id == rule.id }) { save($0) }
        }
    }

    private struct PreviewKey: Equatable { let rule: UUID?; let version: Int?; let online: Bool }

    private var start: some View {
        let sample = Automation(name: "Payday savings", since: version, actions: [.init(envelope: "Savings")])
        return Section {
            Text("A rule pairs a trigger with optional conditions and virtual actions: envelope allocations, categories and inbox messages. You preview every rule before it is enabled.")
            VStack(alignment: .leading, spacing: 8) {
                InstrumentLabel("Example rule")
                // Rows rather than a grid, so each clause wraps instead of truncating at large text sizes.
                ForEach([("When", "a paycheque is confirmed"), ("If", "always"), ("Then", "set aside 10% in Savings")], id: \.0) { step, clause in
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            InstrumentLabel(step).frame(minWidth: 40, alignment: .leading)
                            Text(clause).fixedSize(horizontal: false, vertical: true)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            InstrumentLabel(step)
                            Text(clause).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.vertical, 4)
            Button("Use this example", systemImage: "wand.and.stars") { editing = sample }
            Button("New rule", systemImage: "plus") { editing = Automation(since: version) }
        } header: { Text("Rules") }
        .orbitalRows()
    }

    private var rulesSection: some View {
        Section("Rules") {
            if result == nil && rules.isEmpty {
                if offline || store.autopilotProblem != nil {
                    Text(offline ? "Reconnect to manage Autopilot." : store.autopilotProblem ?? "").foregroundStyle(BaryaTokens.muted)
                } else {
                    Label("Loading rules…", systemImage: "hourglass").foregroundStyle(BaryaTokens.muted)
                }
            } else if rules.isEmpty {
                Text("No rules yet. A rule pairs a trigger with optional conditions and one or more actions.").foregroundStyle(BaryaTokens.muted)
            }
            ForEach(rules) { rule in ruleRow(rule) }
        }
        .orbitalRows()
    }

    private func ruleRow(_ rule: Automation) -> some View {
        let state = busy && store.autopilotHold == rule.id ? "Enabling" : queued.contains(rule.id) ? "Waiting to sync" : rule.enabled ? "Enabled" : "Off"
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: rule.trigger.kind.symbol)
                .foregroundStyle(rule.enabled ? BaryaTokens.positive : BaryaTokens.instrument)
                .symbolEffect(.bounce, value: rule.enabled)
                .frame(width: 24)
                .accessibilityHidden(true)
            Button { editing = rule } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(rule.name).fontWeight(.medium)
                        Text(state).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(rule.enabled ? BaryaTokens.positive : BaryaTokens.muted)
                            .overlay(Capsule().stroke(rule.enabled ? BaryaTokens.positive : BaryaTokens.border))
                    }
                    Text(rule.sentence).font(.caption).foregroundStyle(BaryaTokens.muted).multilineTextAlignment(.leading)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit rule")
            Spacer(minLength: 4)
            if rule.enabled {
                Button("Turn off") { turnOff(rule) }.buttonStyle(.borderless).disabled(busy)
            } else {
                Button("Preview") {
                    previewing = rule.id
                    ran = nil
                }
                .buttonStyle(.bordered).disabled(offline || busy)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rule-\(rule.name)")
    }

    private func previewSection(_ rule: Automation) -> some View {
        Section {
            if busy {
                Label("Enabling the rule on Barya, then running it once. Autopilot waits on this device until it finishes.", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(BaryaTokens.muted)
            } else if let previewProblem {
                Text(previewProblem).foregroundStyle(BaryaTokens.negative)
            } else if let preview {
                Text(preview.runs.isEmpty ? "Nothing matches this rule yet. It will run when a matching event happens."
                     : "If you \(rule.enabled ? "keep" : "enable") this rule, it runs \(preview.runs.count) \(preview.runs.count == 1 ? "time" : "times") now:")
                ForEach(preview.runs, id: \.id) { run in runRow(run) }
                if rule.enabled {
                    Button("Keep enabled and run", systemImage: "play.fill") { Task { await run(rule.id) } }.buttonStyle(.borderedProminent)
                    Button("Turn off instead") { turnOff(rule) }
                } else {
                    Button("Enable and run", systemImage: "play.fill") { Task { await enableAndRun(rule) } }
                        .buttonStyle(.borderedProminent).disabled(offline)
                    Button("Close preview") { previewing = nil }
                }
            } else {
                Label("Previewing the rule…", systemImage: "hourglass").foregroundStyle(BaryaTokens.muted)
            }
        } header: {
            HStack {
                Text("Dry run: \(rule.name)")
                Spacer()
                Text("Preview · writes nothing").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(Capsule().stroke(BaryaTokens.chartProjection))
            }
        }
        .orbitalRows()
    }

    private func runRow(_ run: AutopilotRun) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(run.automation).fontWeight(.medium)
                Spacer()
                Label(run.status == "succeeded" ? "Succeeded" : "Failed", systemImage: run.status == "succeeded" ? "checkmark.circle" : "xmark.octagon")
                    .font(.caption).foregroundStyle(run.status == "succeeded" ? BaryaTokens.positive : BaryaTokens.negative)
            }
            Text(run.trigger + (run.revision > 0 ? " · version \(run.revision)" : "")).font(.caption).foregroundStyle(BaryaTokens.muted)
            if run.status != "succeeded" { Text("Failed: \(run.error ?? "unknown error")").font(.caption).foregroundStyle(BaryaTokens.negative) }
            ForEach(Array(run.records.enumerated()), id: \.offset) { _, record in
                Text(record.kind == "allocation" ? "\(record.envelope ?? ""): \(Money.label(record.amount ?? "0", currency: .CAD))"
                     : record.kind == "category" ? "Categorized as \(record.category ?? "")"
                     : (record.title ?? "") + (record.detail.map { " · " + $0 } ?? ""))
                    .font(.footnote).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func loadPreview() async {
        preview = nil
        previewProblem = nil
        guard let previewing, !offline else { return }
        do {
            let result = try await store.autopilot(dryRun: true, only: previewing)
            if !Task.isCancelled { preview = result }
        } catch {
            if !Task.isCancelled { previewProblem = error.localizedDescription }
        }
    }

    private func save(_ rule: Automation, sync: Bool = true) -> String? {
        guard store.enqueue(Mutation(kind: .automation, automation: rule)) else { return store.message ?? "Could not save this rule on the device." }
        saved += 1
        if sync { Task { await store.sync() } }
        return nil
    }

    private func turnOff(_ rule: Automation) {
        var off = rule
        off.enabled = false
        if previewing == rule.id { previewing = nil }
        problem = save(off)
    }

    /// Holds foreground runs on this device, enables the previewed rule and runs it once the change has synced.
    private func enableAndRun(_ rule: Automation) async {
        store.autopilotHold = rule.id
        busy = true
        ran = nil
        defer { store.autopilotHold = nil; busy = false }
        var enabled = rule
        enabled.enabled = true
        if let failure = save(enabled, sync: false) { problem = failure; return }
        await store.sync()
        guard store.local.queue.isEmpty, store.connection == .current else {
            problem = "The rule is enabled on this device. Autopilot runs it after the change syncs."
            return
        }
        await run(rule.id)
    }

    private func run(_ only: UUID?) async {
        busy = true
        problem = nil
        defer { busy = false }
        do {
            ran = try await store.autopilot(dryRun: false, only: only)
            previewing = nil
            saved += 1
            await store.sync()
            await store.refreshAutopilot(force: true)
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Creates or edits a rule. Saving queues the rule for every device and keeps its enabled state.
private struct RuleEditor: View {
    @State private var rule: Automation
    @State private var history: Bool
    @State private var problem: String?
    let version: Int
    let isNew: Bool
    let save: (Automation) -> String?
    @Environment(\.dismiss) private var dismiss

    init(rule: Automation, version: Int, isNew: Bool, save: @escaping (Automation) -> String?) {
        _rule = State(initialValue: rule)
        _history = State(initialValue: rule.since == 0)
        self.version = version
        self.isNew = isNew
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Rule name", text: $rule.name, prompt: Text("e.g. Payday split")).accessibilityLabel("Rule name") }
                Section("When") {
                    Picker("Trigger", selection: Binding(get: { rule.trigger.kind }, set: { kind in
                        rule.trigger = .init(kind: kind, days: kind == .billUpcoming ? 7 : nil, threshold: kind.hasThreshold ? "500.00" : nil)
                    })) {
                        ForEach(Automation.Trigger.Kind.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }
                    if rule.trigger.kind == .billUpcoming {
                        Stepper("Days ahead: \(rule.trigger.days ?? 7)", value: Binding(get: { rule.trigger.days ?? 7 }, set: { rule.trigger.days = $0 }), in: 1...30)
                    }
                    if rule.trigger.kind.hasThreshold {
                        TextField("Amount (CAD)", text: Binding(get: { rule.trigger.threshold ?? "" }, set: { rule.trigger.threshold = $0 }))
                            .keyboardType(.decimalPad).monospacedDigit()
                    }
                    Toggle("Include events already in my ledger", isOn: $history)
                }
                Section("If") {
                    if rule.conditions.isEmpty { Text("Always, unless you add a condition.").foregroundStyle(BaryaTokens.muted) }
                    ForEach(Array(rule.conditions.enumerated()), id: \.offset) { index, _ in condition(index) }
                        .onDelete { rule.conditions.remove(atOffsets: $0) }
                    Button("Add condition", systemImage: "plus") { rule.conditions.append(.init()) }.disabled(rule.conditions.count >= 8)
                }
                Section("Then") {
                    ForEach(Array(rule.actions.enumerated()), id: \.offset) { index, _ in action(index) }
                        .onDelete { offsets in if rule.actions.count > offsets.count { rule.actions.remove(atOffsets: offsets) } }
                    Button("Add action", systemImage: "plus") { rule.actions.append(.blank(.summary)) }.disabled(rule.actions.count >= 8)
                }
                Section {
                    Text(Automation(name: rule.name, enabled: rule.enabled, trigger: rule.trigger, conditions: rule.conditions, actions: rule.actions).sentence
                         + " Saving keeps the rule \(rule.enabled ? "enabled" : "off"); preview it to see what it would do before enabling.")
                        .font(.footnote).foregroundStyle(BaryaTokens.muted)
                    if let problem { Text(problem).foregroundStyle(BaryaTokens.negative) }
                }
            }
            .navigationTitle(isNew ? "New rule" : "Edit rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save rule") { submit() } }
            }
        }
    }

    private func conditionBinding(_ index: Int) -> Binding<Automation.Condition> {
        Binding(get: { rule.conditions.indices.contains(index) ? rule.conditions[index] : .init() },
                set: { if rule.conditions.indices.contains(index) { rule.conditions[index] = $0 } })
    }

    private func actionBinding(_ index: Int) -> Binding<Automation.Action> {
        Binding(get: { rule.actions.indices.contains(index) ? rule.actions[index] : .init() },
                set: { if rule.actions.indices.contains(index) { rule.actions[index] = $0 } })
    }

    private func optional(_ value: Binding<String?>) -> Binding<String> {
        Binding(get: { value.wrappedValue ?? "" }, set: { value.wrappedValue = $0 })
    }

    @ViewBuilder private func condition(_ index: Int) -> some View {
        let item = conditionBinding(index)
        Picker("Field", selection: Binding(get: { item.wrappedValue.field }, set: { field in
            item.wrappedValue.field = field
            item.wrappedValue.op = field == .amount ? .gt : .contains
        })) {
            Text("Amount").tag(Automation.Condition.Field.amount)
            Text("Description").tag(Automation.Condition.Field.description)
        }
        Picker("Test", selection: item.op) {
            ForEach(item.wrappedValue.field == .amount ? [Automation.Condition.Op.gt, .lt] : [.contains, .equals], id: \.self) { Text($0.title).tag($0) }
        }
        TextField("Value", text: item.value).keyboardType(item.wrappedValue.field == .amount ? .decimalPad : .default).accessibilityLabel("Value")
    }

    @ViewBuilder private func action(_ index: Int) -> some View {
        let item = actionBinding(index)
        Picker("Action", selection: Binding(get: { item.wrappedValue.kind }, set: { item.wrappedValue = .blank($0) })) {
            ForEach(Automation.Action.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        switch item.wrappedValue.kind {
        case .allocate:
            TextField("Envelope", text: optional(item.envelope)).accessibilityLabel("Envelope")
            Picker("As", selection: Binding(get: { item.wrappedValue.mode ?? .percent }, set: { item.wrappedValue.mode = $0 })) {
                Text("Percent of the event").tag(Automation.Action.Mode.percent)
                Text("Fixed amount").tag(Automation.Action.Mode.fixed)
            }
            TextField(item.wrappedValue.mode == .fixed ? "Amount (CAD)" : "Percent", text: optional(item.amount)).keyboardType(.decimalPad).monospacedDigit()
                .accessibilityLabel(item.wrappedValue.mode == .fixed ? "Amount (CAD)" : "Percent")
        case .reserveBills:
            Stepper("Bills due within \(item.wrappedValue.days ?? 14) days", value: Binding(get: { item.wrappedValue.days ?? 14 }, set: { item.wrappedValue.days = $0 }), in: 1...31)
        case .categorize:
            TextField("Category", text: optional(item.category)).accessibilityLabel("Category")
        case .inboxItem, .notify:
            TextField("Message", text: optional(item.title)).accessibilityLabel("Message")
        case .summary:
            EmptyView()
        }
    }

    private func submit() {
        var cleaned = rule
        cleaned.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.since = history ? 0 : (rule.since.flatMap { $0 > 0 ? $0 : nil } ?? version)
        if let failure = cleaned.normalize() { problem = failure; return }
        problem = save(cleaned)
        if problem == nil { dismiss() }
    }

}
