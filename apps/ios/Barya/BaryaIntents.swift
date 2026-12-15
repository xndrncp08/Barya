import AppIntents
import SwiftUI

nonisolated enum IntentProblem: Error, CustomLocalizedStringResourceConvertible {
    case walletUnavailable, noAccount, invalidAmount, invalidDescription, noHourlyEmployment, noSession, saveFailed, sessionRefused(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .walletUnavailable: "Open Barya and sign in to load your wallet first."
        case .noAccount: "Add an account in that currency in Barya first."
        case .invalidAmount: "Use a positive amount with up to two decimal places."
        case .invalidDescription: "Use a description of up to 160 characters."
        case .noHourlyEmployment: "Set up hourly employment in Barya's Work tab first."
        case .noSession: "No work session is running."
        case .saveFailed: "Barya could not save this on the device."
        case .sessionRefused(let reason): "\(reason)"
        }
    }
}

extension AppIntent {
    /// Asks the person to confirm before anything is written.
    @MainActor func confirm(_ dialog: IntentDialog) async throws {
        if #available(iOS 18.0, *) {
            try await requestConfirmation(actionName: .add, dialog: dialog)
        } else {
            try await requestConfirmation(result: .result(dialog: dialog), confirmationActionName: .add)
        }
    }
}

/// Adds an expense draft to the offline queue after confirmation; it syncs like any entry made in the app.
struct LogExpenseIntent: AppIntent {
    static var title: LocalizedStringResource { "Log an expense" }
    static var description: IntentDescription { IntentDescription("Adds an expense to Barya's sync queue after you confirm it.") }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Amount")
    var amount: IntentCurrencyAmount

    @Parameter(title: "Description")
    var label: String

    static var parameterSummary: some ParameterSummary { Summary("Log \(\.$amount) for \(\.$label)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = WalletStore.shared
        await store.start()
        guard store.walletAccessible, let wallet = store.wallet else { throw IntentProblem.walletUnavailable }
        guard let currency = Currency(rawValue: amount.currencyCode.uppercased()),
              let account = wallet.accounts.first(where: { $0.currency == currency && $0.kind != .credit })
                ?? wallet.accounts.first(where: { $0.currency == currency }) else { throw IntentProblem.noAccount }
        guard let wire = Money.wire(NSDecimalNumber(decimal: amount.amount).stringValue, locale: Money.wireLocale, allowNegative: false),
              let cents = CostInTime.cents(wire) else { throw IntentProblem.invalidAmount }
        let description = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeLabel(description, limit: 160) else { throw IntentProblem.invalidDescription }
        let figure = FigureText.plain(cents, code: currency.rawValue)
        try await confirm("Log \(figure) for \(description) from \(account.name)?")
        let mutation = Mutation(kind: .expense, currency: currency, amount: wire, description: description,
                                date: ledgerDay(.now), accountId: account.id)
        guard store.walletAccessible, store.wallet?.accounts.contains(where: { $0.id == account.id }) == true else {
            throw IntentProblem.walletUnavailable
        }
        guard store.enqueue(mutation) else { throw IntentProblem.saveFailed }
        await store.sync()
        return .result(dialog: "Logged \(figure) for \(description). It syncs from this device's queue.")
    }
}

nonisolated struct EmploymentEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Employer" }
    static var defaultQuery: EmploymentQuery { EmploymentQuery() }

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

nonisolated struct EmploymentQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [EmploymentEntity] {
        await Self.hourly().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [EmploymentEntity] { await Self.hourly() }

    @MainActor private static func hourly() async -> [EmploymentEntity] {
        await WalletStore.shared.start()
        guard WalletStore.shared.walletAccessible else { return [] }
        return WalletStore.shared.local.effectiveEmployments.filter { $0.payType == .hourly }.map { EmploymentEntity(id: $0.id, name: $0.name) }
    }
}

/// Starts timing work now, following a recorded shift in progress or starting within the hour when there is one.
struct StartWorkSessionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Start work session" }
    static var description: IntentDescription { IntentDescription("Starts timing a work session and shows it on the Lock Screen.") }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Employer")
    var employer: EmploymentEntity?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = WalletStore.shared
        await store.start()
        guard store.walletAccessible, store.wallet != nil else { throw IntentProblem.walletUnavailable }
        let jobs = store.local.effectiveEmployments.filter { $0.payType == .hourly }
        guard let job = employer.flatMap({ chosen in jobs.first { $0.id == chosen.id } }) ?? jobs.first else {
            throw IntentProblem.noHourlyEmployment
        }
        let live = LiveSessionController.shared
        let scheduled = LiveSessionController.shiftNow(for: job, in: store.local.effectiveShifts, at: .now)
        guard live.start(job, plannedEnd: scheduled?.interval.end, following: scheduled?.shift) else {
            throw IntentProblem.sessionRefused(live.problem ?? "Barya could not start a session.")
        }
        if let end = scheduled?.interval.end {
            return .result(dialog: "Started timing work at \(job.name) until \(end.formatted(date: .omitted, time: .shortened)).")
        }
        return .result(dialog: "Started timing work at \(job.name).")
    }
}

/// Ends the running session. A shift draft is added only if the person confirms it.
nonisolated struct EndWorkSessionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "End work session" }
    static var description: IntentDescription { IntentDescription("Ends the running work session and offers to record it as a shift.") }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let live = LiveSessionController.shared
        guard let running = live.session, running.isRunning else { throw IntentProblem.noSession }
        live.end()
        guard let ended = live.session, let at = ended.ended else { throw IntentProblem.noSession }
        let worked = CostInTime.hours(ended.paidMinutes(at: at))
        let store = WalletStore.shared
        await store.start()
        guard store.walletAccessible, let owner = store.session?.user.id else {
            return .result(dialog: "Ended your session. Open Barya to review the shift.")
        }
        let existing = store.local.effectiveShifts.first { $0.id == ended.shiftId }
        guard store.wallet != nil, let draft = ended.shiftDraft(replacing: existing) else {
            live.resolve()
            return .result(dialog: "Ended your session after \(worked) of paid time.")
        }
        do {
            try await confirm("Record \(worked) at \(ended.employer), \(draft.start) to \(draft.end), as a shift draft?")
        } catch {
            live.resolve()
            return .result(dialog: "Ended your session after \(worked). No shift was recorded.")
        }
        guard store.walletAccessible, store.session?.user.id == owner else { throw IntentProblem.walletUnavailable }
        guard store.enqueue(Mutation(kind: .shift, shifts: [draft])) else { throw IntentProblem.saveFailed }
        live.resolve()
        await store.sync()
        return .result(dialog: "Ended your session and queued a \(worked) shift draft.")
    }
}

/// Reads the cached snapshot the app wrote after its last sync. Figures are estimates.
nonisolated struct ShowFinancialSummaryIntent: AppIntent {
    static var title: LocalizedStringResource { "Show financial summary" }
    static var description: IntentDescription {
        IntentDescription("Shows the estimated cash available before payday and your next estimated paycheque from Barya's last sync.")
    }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        guard WalletStore.shared.walletAccessible else { throw IntentProblem.walletUnavailable }
        let snapshot = LiveStore.loadSnapshot()
        return .result(dialog: IntentDialog(stringLiteral: FinancialSummary.spoken(snapshot)), view: FinancialSummaryView(snapshot: snapshot))
    }
}

nonisolated enum FinancialSummary {
    static func spoken(_ snapshot: WidgetSnapshot?) -> String {
        guard let snapshot else { return "Open Barya once to sync, then ask again." }
        var lines: [String] = []
        if let available = snapshot.available {
            let horizon = available.through.map { "before payday on \(CivilDay.short($0))" } ?? "over the next 60 days"
            lines.append(available.cents.map { "Estimated available \(horizon): \(FigureText.plain($0, code: snapshot.currency))." }
                         ?? "Estimated available \(horizon) is hidden by your privacy setting.")
        }
        if let pay = snapshot.paycheque {
            lines.append(pay.netCents.map { "Next paycheque, estimated: \(FigureText.plain($0, code: snapshot.currency)) on \(CivilDay.short(pay.payDate))." }
                         ?? "Next paycheque, estimated, on \(CivilDay.short(pay.payDate)).")
        }
        if lines.isEmpty { lines.append("Barya has no forecast cached yet.") }
        lines.append("As of \(snapshot.generated.formatted(date: .abbreviated, time: .shortened)).")
        return lines.joined(separator: " ")
    }
}

struct FinancialSummaryView: View {
    let snapshot: WidgetSnapshot?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            BaryaWidgetView(kind: .available, snapshot: snapshot, family: .systemSmall, date: .now)
            BaryaWidgetView(kind: .paycheque, snapshot: snapshot, family: .systemSmall, date: .now)
        }
        .padding()
    }
}

nonisolated struct BaryaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LogExpenseIntent(), phrases: ["Log an expense in \(.applicationName)", "Add an expense to \(.applicationName)"],
                    shortTitle: "Log expense", systemImageName: "plus.circle")
        AppShortcut(intent: StartWorkSessionIntent(), phrases: ["Start a work session in \(.applicationName)", "Start work in \(.applicationName)"],
                    shortTitle: "Start work session", systemImageName: "clock")
        AppShortcut(intent: EndWorkSessionIntent(), phrases: ["End my work session in \(.applicationName)", "Stop work in \(.applicationName)"],
                    shortTitle: "End work session", systemImageName: "clock.badge.checkmark")
        AppShortcut(intent: ShowFinancialSummaryIntent(),
                    phrases: ["Show my \(.applicationName) summary", "What can I spend before payday in \(.applicationName)"],
                    shortTitle: "Financial summary", systemImageName: "gauge.with.needle")
    }
}
