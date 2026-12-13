import SwiftUI

/// Sentinel findings, paycheques awaiting a decision, bills due this week and Autopilot messages at one wallet version.
struct Inbox: Codable, Equatable {
    let walletVersion: Int
    let calculationVersion: String
    let anchorDate: String
    let findings: [Finding]
    let paycheques: [PaychequeReview.Item]
    let bills: [Bill]
    let preferences: SentinelPreferences
    var automations: [AutopilotRecord]?

    struct Bill: Codable, Equatable {
        let id: UUID
        let date: String
        let description: String
        let amount: String
    }
}

struct Finding: Codable, Equatable, Identifiable {
    enum Severity: String, Codable, CaseIterable {
        case critical, warning, info
        var title: String {
            switch self {
            case .critical: "Needs action"
            case .warning: "Worth checking"
            case .info: "For your information"
            }
        }
        var icon: String {
            switch self {
            case .critical: "exclamationmark.octagon"
            case .warning: "exclamationmark.triangle"
            case .info: "info.circle"
            }
        }
        var color: Color {
            switch self {
            case .critical: BaryaTokens.negative
            case .warning: BaryaTokens.warning
            case .info: BaryaTokens.instrument
            }
        }
    }

    enum Status: String, Codable { case open, dismissed, snoozed, resolved }

    struct Record: Codable, Equatable {
        let kind: String
        var id: String?
        var date: String?
        let description: String
        var amount: String?
    }

    struct Action: Codable, Equatable {
        let kind: String
        let label: String
    }

    var id: String { fingerprint }
    let fingerprint: String
    let rule: String
    let severity: Severity
    let title: String
    let why: String
    var impact: String?
    let confidence: String
    let limitations: String
    let records: [Record]
    let actions: [Action]
    var status: Status
    var snoozedUntil: String?
}

struct SentinelPreferences: Codable, Equatable {
    var disabled: [String] = []
    var lowBalance: String?

    static let rules: [(key: String, title: String)] = [
        ("missing_paycheque", "Missing paycheques"), ("payroll_discrepancy", "Pay that differs from the estimate"),
        ("cash_shortfall", "Low or negative cash ahead"), ("duplicate_charge", "Possible duplicate charges"),
        ("subscription_increase", "Subscription price increases"), ("large_recurring", "Large recurring costs"),
        ("unusual_spending", "Unusual spending"), ("income_change", "Changes to expected income"),
    ]
}

extension SentinelPreferences {
    // The server sends null rather than an empty list when no rule is turned off.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        disabled = try container.decodeIfPresent([String].self, forKey: .disabled) ?? []
        lowBalance = try container.decodeIfPresent(String.self, forKey: .lowBalance)
    }
}

extension LocalWallet {
    /// Findings with this device's queued decisions applied, so a dismissal shows before it syncs.
    var decidedFindings: [Finding] {
        let queued = Dictionary(queue.compactMap { item in item.mutation.alert.map { ($0.fingerprint, $0) } }, uniquingKeysWith: { _, last in last })
        return (inbox?.findings ?? []).map { finding in
            guard let alert = queued[finding.fingerprint] else { return finding }
            var decided = finding
            decided.status = alert.status
            decided.snoozedUntil = alert.until
            return decided
        }
    }

    /// Decisions waiting for the person: open findings, paycheques to confirm and a blocked sync.
    var inboxAttention: Int {
        decidedFindings.filter { $0.status == .open }.count + (inbox?.paycheques.count ?? 0) + (queue.first?.problem == nil ? 0 : 1)
    }
}

/// Replaces API dates inside Sentinel's sentences with the reader's date format.
func proseDates(_ text: String) -> String {
    text.replacing(/\d{4}-\d{2}-\d{2}/) { displayDay(String($0.output)) }
}

enum InboxDestination { case forecast, decisions, work, paycheques, statement, money }

/// The Inbox headline, shared by Today and the Inbox itself.
func inboxSummary(_ local: LocalWallet, offline: Bool) -> String {
    guard let inbox = local.inbox else {
        return offline ? "Reconnect to see Sentinel findings." : "Checking your plan for anything that needs you…"
    }
    let open = local.decidedFindings.filter { $0.status == .open }.count
    let parts = [open > 0 ? "\(open) \(open == 1 ? "finding" : "findings") to review" : nil,
                 inbox.paycheques.isEmpty ? nil : "\(inbox.paycheques.count) \(inbox.paycheques.count == 1 ? "paycheque" : "paycheques") to confirm"]
    return parts.compactMap { $0 }.joined(separator: " · ").nonEmpty ?? "Nothing needs a decision right now."
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

struct InboxView: View {
    let store: WalletStore
    let go: (InboxDestination) -> Void
    @State private var filter = Filter.all
    @State private var expanded: String?
    @State private var recent: [String: Recent] = [:]
    @State private var showSettings = false
    @State private var showQueue = false
    @State private var decided = 0
    @State private var problem: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Filter: Hashable { case all, severity(Finding.Severity), paycheques, bills }

    /// A decision made here, kept until the inbox is read at a later version so nothing flickers back.
    private struct Recent { let status: Finding.Status; let until: String?; let at: Int }

    private var inbox: Inbox? { store.local.inbox }
    private var offline: Bool { store.connection != .current }
    private var findings: [Finding] {
        store.local.decidedFindings.map { finding in
            guard let mine = recent[finding.fingerprint], let inbox, inbox.walletVersion <= mine.at else { return finding }
            var decided = finding
            decided.status = mine.status
            decided.snoozedUntil = mine.until
            return decided
        }
    }
    private var open: [Finding] { findings.filter { $0.status == .open } }
    private var closed: [Finding] { findings.filter { $0.status != .open } }
    private var entries: [UUID: Entry] {
        Dictionary((store.wallet?.entries ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func shows(_ section: Filter) -> Bool { filter == .all || filter == section }

    var body: some View {
        List {
            Section {
                EnamelPane(style: .forest, spacing: 6) {
                    InstrumentLabel(inbox.map { "Sentinel · ledger v\($0.walletVersion)" + (offline ? " · offline" : "") } ?? "Sentinel")
                    Text(inboxSummary(store.local, offline: offline || store.inboxProblem != nil))
                        .font(.title2.weight(.semibold)).tracking(-0.4)
                        .contentTransition(.numericText())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                if inbox != nil { filters }
            }
            .listRowBackground(Color.clear)

            if !store.local.queue.isEmpty || offline {
                Section("On this device") {
                    if offline && inbox != nil {
                        Label("Showing the last inbox read. Decisions are saved here and sync when you reconnect.", systemImage: "wifi.slash")
                            .font(.subheadline).foregroundStyle(BaryaTokens.muted)
                    }
                    SyncStatus(store: store) { showQueue = true }
                }
                .orbitalRows()
            }
            if let error = problem ?? (inbox == nil ? store.inboxProblem : nil) {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(BaryaTokens.negative) }.orbitalRows()
            }

            ForEach(Finding.Severity.allCases, id: \.self) { severity in
                let group = open.filter { $0.severity == severity }
                if !group.isEmpty && shows(.severity(severity)) {
                    Section {
                        ForEach(group) { finding in row(finding) }
                    } header: {
                        HStack {
                            Label(severity.title, systemImage: severity.icon).foregroundStyle(severity.color)
                            Text("\(group.count)").monospacedDigit().foregroundStyle(BaryaTokens.muted)
                            Spacer()
                            if severity == .info && group.count > 1 {
                                Button("Dismiss all") { group.forEach { decide($0, .dismissed) } }.font(.caption.weight(.semibold))
                            }
                        }
                    }
                    .orbitalRows()
                }
            }

            if let inbox, !inbox.paycheques.isEmpty, shows(.paycheques) {
                ForEach(inbox.paycheques) { item in
                    PaychequeReviewSection(item: item, store: store) { mutation in
                        guard store.enqueue(mutation) else { problem = store.message; return }
                        decided += 1
                        Task { await store.sync() }
                    }
                }
                .orbitalRows()
            }

            if let inbox, !inbox.bills.isEmpty, shows(.bills) {
                Section("Bills due in 7 days") {
                    ForEach(Array(inbox.bills.enumerated()), id: \.offset) { _, bill in
                        Button { go(.forecast) } label: {
                            HStack {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(bill.description)
                                        Text("Due \(displayDay(bill.date)) · planned").font(.caption).foregroundStyle(BaryaTokens.muted)
                                    }
                                } icon: { Image(systemName: "calendar.badge.clock") }
                                Spacer()
                                Text(Money.label(bill.amount, currency: .CAD)).monospacedDigit()
                            }
                        }
                        .foregroundStyle(BaryaTokens.text)
                    }
                }
                .orbitalRows()
            }

            if let messages = inbox?.automations, !messages.isEmpty, filter == .all {
                Section("From Autopilot") {
                    ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                        Label {
                            VStack(alignment: .leading) {
                                Text(message.title ?? "Autopilot")
                                if let detail = message.detail { Text(detail).font(.caption).foregroundStyle(BaryaTokens.muted) }
                            }
                        } icon: { Image(systemName: message.notify == true ? "bell.badge" : "gearshape.2") }
                    }
                }
                .orbitalRows()
            }

            if let inbox, open.isEmpty, inbox.paycheques.isEmpty, store.local.queue.isEmpty {
                Section {
                    Label("You’re up to date. Sentinel rechecks whenever your ledger or plans change.", systemImage: "checkmark.seal")
                        .foregroundStyle(BaryaTokens.positive)
                }
                .orbitalRows()
            }

            if !closed.isEmpty && filter == .all {
                Section {
                    DisclosureGroup("Dismissed and snoozed (\(closed.count))") {
                        ForEach(closed) { finding in
                            HStack {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(proseDates(finding.title))
                                        Text(closedNote(finding)).font(.caption).foregroundStyle(BaryaTokens.muted)
                                    }
                                } icon: { Image(systemName: finding.status == .snoozed ? "alarm" : "tray.and.arrow.down") }
                                Spacer()
                                Button("Reopen") { decide(finding, .open) }.buttonStyle(.borderless)
                                    .accessibilityLabel("Reopen \(proseDates(finding.title))")
                            }
                        }
                    }
                }
                .orbitalRows()
            }

            if let inbox {
                Section {
                    Text("Sentinel reads posted entries, plans, a 60-day forecast and paycheque review at one ledger version. It reports observations and never changes your ledger.")
                    Text("Ledger v\(inbox.walletVersion) · \(inbox.calculationVersion) · \(displayDay(inbox.anchorDate))").monospacedDigit()
                }
                .font(.caption).foregroundStyle(BaryaTokens.muted)
                .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Inbox")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Sentinel settings", systemImage: "slider.horizontal.3") { showSettings = true }.disabled(inbox == nil)
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: open.map(\.id))
        .animation(reduceMotion ? nil : .snappy, value: filter)
        .sensoryFeedback(.success, trigger: decided)
        .sensoryFeedback(.selection, trigger: filter)
        .task(id: store.wallet?.version) { await store.refreshInbox() }
        .refreshable {
            await store.sync()
            await store.refreshInbox(force: true)
        }
        .sheet(isPresented: $showQueue) { QueueView(store: store) }
        .sheet(isPresented: $showSettings) {
            if let inbox {
                SentinelSettings(current: inbox.preferences) { preferences in
                    guard store.enqueue(Mutation(kind: .preferences, preferences: preferences)) else { return store.message ?? "Could not save these settings on the device." }
                    decided += 1
                    Task { await store.sync() }
                    return nil
                }
            }
        }
    }

    private var filters: some View {
        let paycheques = inbox?.paycheques.count ?? 0
        let findings = open
        var options: [(Filter, String, Int)] = [(.all, "All", findings.count + paycheques)]
        for severity in Finding.Severity.allCases {
            let title = severity == .info ? "Notes" : severity.title
            let count = findings.filter { $0.severity == severity }.count
            options.append((.severity(severity), title, count))
        }
        options.append((.paycheques, "Paycheques", paycheques))
        options.append((.bills, "Bills", inbox?.bills.count ?? 0))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.1) { option, title, count in
                    let selected = filter == option
                    Button {
                        filter = option
                    } label: {
                        HStack(spacing: 6) {
                            Text(title)
                            Text("\(count)").monospacedDigit().foregroundStyle(selected ? BaryaTokens.onAccent : BaryaTokens.muted)
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12).frame(minHeight: 36)
                        .foregroundStyle(selected ? BaryaTokens.onAccent : BaryaTokens.text)
                        .background(selected ? BaryaTokens.accent : BaryaTokens.surfaceRaised, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title), \(count)")
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                }
            }
        }
        .scrollClipDisabled()
    }

    private func row(_ finding: Finding) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { expanded == finding.id }, set: { expanded = $0 ? finding.id : nil })) {
            VStack(alignment: .leading, spacing: 10) {
                fact("Why it matters", proseDates(finding.why))
                if let impact = finding.impact { fact("Impact", Money.change(impact, currency: .CAD)) }
                fact("Confidence", "\(finding.confidence.capitalized). \(proseDates(finding.limitations))")
                if !finding.records.isEmpty {
                    Text("Evidence").font(.caption.weight(.semibold)).foregroundStyle(BaryaTokens.muted)
                    ForEach(Array(finding.records.enumerated()), id: \.offset) { _, record in evidence(record) }
                }
                ViewThatFits(in: .horizontal) {
                    HStack { actions(finding) }
                    VStack(alignment: .leading) { actions(finding) }
                }
            }
            .padding(.vertical, 4)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: finding.severity.icon).foregroundStyle(finding.severity.color).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(proseDates(finding.title)).fontWeight(.medium)
                    HStack(spacing: 4) {
                        Text(finding.confidence.capitalized)
                        if let impact = finding.impact {
                            Text("·")
                            Text(Money.change(impact, currency: .CAD)).monospacedDigit()
                                .foregroundStyle((CostInTime.cents(impact) ?? 0) < 0 ? BaryaTokens.negative : BaryaTokens.muted)
                        }
                    }
                    .font(.caption).foregroundStyle(BaryaTokens.muted)
                }
            }
        }
        .swipeActions(edge: .trailing) {
            Button("Dismiss", systemImage: "xmark") { decide(finding, .dismissed) }.tint(BaryaTokens.muted)
            Button("Snooze", systemImage: "alarm") { decide(finding, .snoozed) }.tint(BaryaTokens.pending)
        }
        .swipeActions(edge: .leading) {
            if finding.actions.contains(where: { $0.kind == "resolve" }) {
                Button("Resolve", systemImage: "checkmark") { decide(finding, .resolved) }.tint(BaryaTokens.positive)
            }
        }
        .accessibilityIdentifier("finding-\(finding.rule)")
    }

    private func fact(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(BaryaTokens.muted)
            Text(text).font(.subheadline)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func evidence(_ record: Finding.Record) -> some View {
        let linked = record.id.flatMap(UUID.init(uuidString:)).flatMap { entries[$0] }
        let destination: InboxDestination? = linked != nil ? .money : record.kind == "obligation" ? .forecast
            : ["paycheque", "paycheck", "statement"].contains(record.kind) ? .paycheques : nil
        let content = HStack(spacing: 10) {
            Image(systemName: record.kind == "statement" ? "doc.text" : record.kind == "obligation" ? "calendar.badge.clock" : "receipt")
                .foregroundStyle(BaryaTokens.instrument).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(proseDates(record.description)).font(.subheadline)
                Text([Self.recordNames[record.kind] ?? record.kind, record.date.map(displayDay)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(BaryaTokens.muted)
            }
            Spacer()
            if let amount = record.amount { Text(Money.label(amount, currency: .CAD)).font(.subheadline).monospacedDigit() }
            if destination != nil { Image(systemName: "chevron.right").font(.caption).foregroundStyle(BaryaTokens.muted).accessibilityHidden(true) }
        }
        if let destination {
            Button { go(destination) } label: { content }.buttonStyle(.borderless).foregroundStyle(BaryaTokens.text)
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func actions(_ finding: Finding) -> some View {
        let actions = finding.actions + (finding.actions.contains { $0.kind == "snooze" } ? [] : [.init(kind: "snooze", label: "Snooze 7 days")])
            + (finding.actions.contains { $0.kind == "dismiss" } ? [] : [.init(kind: "dismiss", label: "Dismiss")])
        ForEach(actions, id: \.kind) { action in
            let decision = ["dismiss", "snooze", "resolve"].contains(action.kind)
            Button(action.label) { run(action.kind, finding) }
                .buttonStyle(.bordered)
                .tint(decision ? BaryaTokens.muted : BaryaTokens.accent)
                .lineLimit(1)
                .disabled(action.kind == "review_entry" && !finding.records.contains { $0.id.flatMap(UUID.init(uuidString:)).flatMap { entries[$0] } != nil })
        }
    }

    private func run(_ kind: String, _ finding: Finding) {
        switch kind {
        case "dismiss": decide(finding, .dismissed)
        case "resolve": decide(finding, .resolved)
        case "snooze": decide(finding, .snoozed)
        case "open_forecast": go(.forecast)
        case "decision": go(.decisions)
        case "edit_employment": go(.work)
        case "import_statement": go(.statement)
        case "review_entry": go(.money)
        default: go(.paycheques)
        }
    }

    private func decide(_ finding: Finding, _ status: Finding.Status) {
        let until = status == .snoozed ? addingDays(ledgerDay(.now), 7) : nil
        guard store.enqueue(Mutation(kind: .alert, alert: AlertDecision(fingerprint: finding.fingerprint, status: status, until: until))) else {
            problem = store.message ?? "Could not save this decision on the device."
            return
        }
        problem = nil
        recent[finding.fingerprint] = Recent(status: status, until: until, at: inbox?.walletVersion ?? 0)
        if expanded == finding.id { expanded = nil }
        decided += 1
        Task { await store.sync() }
    }

    private func closedNote(_ finding: Finding) -> String {
        switch finding.status {
        case .snoozed: "Snoozed until \(displayDay(finding.snoozedUntil ?? ledgerDay(.now)))"
        case .resolved: "Resolved"
        default: "Dismissed"
        }
    }

    private static let recordNames = [
        "paycheque": "Estimated paycheque", "paycheck": "Paycheque estimate", "deposit": "Deposit", "entry": "Ledger entry",
        "statement": "Pay statement", "obligation": "Planned bill", "scheduled": "Posted entry",
    ]
}

/// Which Sentinel rules run and the low-cash threshold, saved for every device.
private struct SentinelSettings: View {
    let current: SentinelPreferences
    let save: (SentinelPreferences) -> String?
    @State private var disabled: Set<String> = []
    @State private var threshold = ""
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Watch for") {
                    ForEach(SentinelPreferences.rules, id: \.key) { rule in
                        Toggle(rule.title, isOn: Binding(get: { !disabled.contains(rule.key) }, set: { on in
                            if on { disabled.remove(rule.key) } else { disabled.insert(rule.key) }
                        }))
                    }
                }
                Section {
                    TextField("Warn when projected cash falls below (CAD)", text: $threshold, prompt: Text("0.00"))
                        .keyboardType(.decimalPad).monospacedDigit()
                } header: {
                    Text("Warn when projected cash falls below (CAD)")
                } footer: {
                    Text("A turned-off rule stops producing findings on every device. Decisions you made about earlier findings are kept.")
                }
                if let problem { Text(problem).foregroundStyle(BaryaTokens.negative) }
            }
            .navigationTitle("Sentinel settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { submit() } }
            }
            .onAppear {
                disabled = Set(current.disabled)
                threshold = current.lowBalance ?? ""
            }
        }
    }

    private func submit() {
        var preferences = SentinelPreferences(disabled: SentinelPreferences.rules.map(\.key).filter(disabled.contains))
        if !threshold.isEmpty {
            guard let value = Money.wire(threshold, allowNegative: true), !value.hasPrefix("-") else {
                problem = "Enter a threshold of zero or more with up to two decimal places."
                return
            }
            preferences.lowBalance = value
        }
        problem = save(preferences)
        if problem == nil { dismiss() }
    }
}
