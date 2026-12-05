import SwiftUI

/// Estimated paycheques beside the deposits that may pay them. Barya suggests; only the person decides.
struct PaychequeReviewView: View {
    let store: WalletStore
    @State private var review: PaychequeReview?
    @State private var problem: String?
    @State private var feedback = 0

    var body: some View {
        List {
            Section {
                Text("Barya compares each estimated paycheque with income you recorded near its pay date. Nothing is matched until you confirm it.")
                    .font(.subheadline).foregroundStyle(BaryaTokens.muted)
            }
            if let problem {
                Section { Text(problem).foregroundStyle(BaryaTokens.negative) }
            } else if let review {
                if review.paycheques.isEmpty {
                    Section {
                        Text("No paycheques were paid in the last 60 days or are due in the next 14.").foregroundStyle(BaryaTokens.muted)
                    }
                }
                ForEach(review.paycheques) { item in
                    PaychequeReviewSection(item: item, store: store, decide: decide)
                }
            } else {
                // A spinner here makes SwiftUI render on its async thread, where the main-actor color tokens trap.
                Section { Text("Loading paycheques").foregroundStyle(BaryaTokens.muted) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(BaryaTokens.canvas)
        .navigationTitle("Review paycheques")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: feedback)
        .task(id: store.wallet?.version) { await load() }
        .refreshable {
            await store.sync()
            await load()
        }
    }

    private func load() async {
        do {
            review = try await store.reviewPaycheques(anchorDate: ledgerDay(.now))
            problem = nil
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func decide(_ mutation: Mutation) {
        guard store.enqueue(mutation) else { return }
        feedback += 1
        Task { await store.sync() }
    }
}

private struct PaychequeReviewSection: View {
    let item: PaychequeReview.Item
    let store: WalletStore
    let decide: (Mutation) -> Void

    private var entries: [UUID: Entry] {
        Dictionary((store.wallet?.entries ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// A decision about this paycheque still waiting to sync.
    private var pending: Mutation? {
        store.local.queue.map(\.mutation).last { mutation in
            if let link = mutation.reconciliation { return link.employmentId == item.employmentId && link.periodEnd == item.periodEnd }
            if let retire = mutation.retire, retire.kind == .reconciliation {
                return retire.id == item.link?.id || rejected.contains { $0.id == retire.id }
            }
            return false
        }
    }

    private var rejected: [PaychequeLink] {
        (store.wallet?.plans.links ?? []).filter {
            $0.decision == .rejected && $0.employmentId == item.employmentId && $0.periodEnd == item.periodEnd
        }
    }

    var body: some View {
        Section {
            LabeledContent("Expected net pay") {
                Text(Money.label(item.expectedNet, currency: .CAD)).monospacedDigit().fontWeight(.semibold)
            }
            Label(item.status.title, systemImage: item.status.icon)
                .foregroundStyle(item.status == .reconciled ? BaryaTokens.positive : item.status == .missing ? BaryaTokens.negative : BaryaTokens.text)
                .accessibilityIdentifier("review-status")
            if let pending {
                Label(pending.retire != nil ? "Undo waiting to sync" : "Decision waiting to sync", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline).foregroundStyle(BaryaTokens.pending)
            }
            if let link = item.link {
                deposits(link.entryIds)
                LabeledContent("Deposited") { Text(Money.label(link.actual, currency: .CAD)).monospacedDigit() }
                LabeledContent("Difference from estimate") { Text(Money.change(link.difference, currency: .CAD)).monospacedDigit() }
                Button("Undo match", systemImage: "arrow.uturn.backward") {
                    decide(Mutation(kind: .retire, retire: .init(kind: .reconciliation, id: link.id)))
                }
                .disabled(pending != nil)
            }
            ForEach(Array(item.candidates.enumerated()), id: \.offset) { _, candidate in
                candidateRow(candidate)
            }
            ForEach(rejected) { link in
                HStack {
                    Text("You ruled out \(link.entryIds.count == 1 ? "a deposit" : "\(link.entryIds.count) deposits")")
                        .font(.subheadline).foregroundStyle(BaryaTokens.muted)
                    Spacer()
                    Button("Undo") { decide(Mutation(kind: .retire, retire: .init(kind: .reconciliation, id: link.id))) }
                        .disabled(pending != nil)
                }
            }
            if let statement = item.statement {
                statementLines(statement)
            }
        } header: {
            Text("\(item.employer) · \(displayDay(item.payDate))")
        } footer: {
            Text("Period \(displayDay(item.periodStart)) to \(displayDay(item.periodEnd)). The expected amount is an estimate.")
        }
    }

    private func candidateRow(_ candidate: PaychequeReview.Candidate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(candidate.confidence.title, systemImage: candidate.confidence == .strong ? "checkmark.seal" : "questionmark.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(candidate.confidence == .strong ? BaryaTokens.positive : BaryaTokens.pending)
                Spacer()
                Text(Money.label(candidate.actual, currency: .CAD)).monospacedDigit().fontWeight(.semibold)
            }
            deposits(candidate.entryIds)
            Text("\(Money.change(candidate.difference, currency: .CAD)) from estimate · \(candidate.dayOffset == 0 ? "on the pay date" : "\(candidate.dayOffset) days from the pay date")")
                .font(.caption).foregroundStyle(BaryaTokens.muted).monospacedDigit()
            ForEach(candidate.reasons, id: \.self) { reason in
                Label(reason, systemImage: "circle.fill").labelStyle(Bullet()).font(.caption).foregroundStyle(BaryaTokens.muted)
            }
            ViewThatFits(in: .horizontal) {
                HStack { decisionButtons(candidate) }
                VStack(alignment: .leading) { decisionButtons(candidate) }
            }
            .disabled(pending != nil)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func decisionButtons(_ candidate: PaychequeReview.Candidate) -> some View {
        Button("Confirm match", systemImage: "checkmark") { decide(link(candidate, .matched)) }
            .buttonStyle(.borderedProminent)
            .lineLimit(1)
            .accessibilityIdentifier("confirm-match")
        Button("Not this paycheque", systemImage: "xmark") { decide(link(candidate, .rejected)) }
            .buttonStyle(.bordered)
            .lineLimit(1)
            .accessibilityIdentifier("reject-match")
    }

    private func link(_ candidate: PaychequeReview.Candidate, _ decision: PaychequeLink.Decision) -> Mutation {
        Mutation(kind: .reconciliation, reconciliation: PaychequeLink(
            employmentId: item.employmentId, periodEnd: item.periodEnd, decision: decision, entryIds: candidate.entryIds))
    }

    @ViewBuilder private func deposits(_ ids: [UUID]) -> some View {
        ForEach(ids, id: \.self) { id in
            if let entry = entries[id] {
                Text("\(entry.description) · \(displayDay(entry.date)) · \(Money.label(entry.amount, currency: entry.currency))")
                    .font(.subheadline).monospacedDigit()
            }
        }
    }

    private func statementLines(_ statement: PaychequeReview.Comparison) -> some View {
        DisclosureGroup("Statement comparison") {
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Line").gridColumnAlignment(.leading)
                    Text("Estimate")
                    Text("Statement")
                }
                .font(.caption.weight(.semibold)).foregroundStyle(BaryaTokens.muted)
                ForEach(statement.lines, id: \.name) { line in
                    GridRow {
                        Label(line.name, systemImage: line.flagged ? "exclamationmark.triangle" : "checkmark")
                            .labelStyle(FlagLabel(flagged: line.flagged))
                        Text(Money.label(line.expected, currency: .CAD))
                        Text(Money.label(line.statement, currency: .CAD))
                    }
                    .font(.subheadline).monospacedDigit()
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(line.name), estimate \(Money.label(line.expected, currency: .CAD)), statement \(Money.label(line.statement, currency: .CAD))\(line.flagged ? ", differs" : "")")
                }
            }
            Text("Lines that differ by more than $1.00 and 1% are flagged. They often point to a TD1 claim, deduction or hours that differ from your terms.")
                .font(.caption).foregroundStyle(BaryaTokens.muted)
        }
    }
}

private struct Bullet: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.font(.system(size: 4)).accessibilityHidden(true)
            configuration.title
        }
    }
}

private struct FlagLabel: LabelStyle {
    let flagged: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(flagged ? BaryaTokens.negative : BaryaTokens.positive).accessibilityHidden(true)
            configuration.title
        }
    }
}
