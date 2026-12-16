import SwiftUI

/// Today: what you can spend before payday, where cash is heading, and what comes next.
struct Dashboard: View {
    let store: WalletStore
    let showWallet: () -> Void
    let showQueue: () -> Void
    let edit: (Mutation.Kind) -> Void
    let settings: SettingsView
    @Binding var showInbox: Bool
    let go: (InboxDestination) -> Void
    @State private var selectedCurrency = Currency.CAD
    @State private var forecasts: [Currency: Forecast] = [:]
    @State private var problem: String?
    @State private var chartPoint: Trajectory.Point?
    @State private var showDetails = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // The scroll view runs under the status bar so the hero's enamel reaches the top edge.
        GeometryReader { outer in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if let wallet = store.wallet, wallet.accounts.isEmpty {
                        HeroStage(topInset: outer.safeAreaInsets.top) { header }
                        Pane { setup(wallet) }.padding(.horizontal, 16)
                    } else if let wallet = store.wallet {
                        let forecast = forecasts[selectedCurrency]
                        HeroStage(topInset: outer.safeAreaInsets.top) {
                            header
                            VStack(alignment: .leading, spacing: 12) { instrument(wallet, forecast) }
                        }
                        // The inbox floats over the hero's edge, the one glass element on the page.
                        inboxRow
                            .padding(14)
                            .glassSurface(cornerRadius: 22)
                            .padding(.horizontal, 16)
                            .padding(.top, -44)
                        // Home answers four questions in order: what is coming, where cash is heading, what is next, what to do.
                        Group {
                            if let forecast {
                                EditorialSection("Coming up") { TodayBriefCard(brief: TodayBrief(forecast), currency: selectedCurrency) }
                            }
                            EditorialSection("Forecast", trailing: { TrajectoryLegend().fixedSize() }) {
                                TrajectoryChart(trajectory: Trajectory(history: wallet.cashHistory(in: selectedCurrency, days: 30),
                                                                       forecast: forecast, code: selectedCurrency.rawValue), selection: $chartPoint)
                            }
                            if let forecast { EditorialSection("Next up") { events(forecast) } }
                            actions(wallet)
                        }
                        .padding(.horizontal, 16)
                    } else {
                        HeroStage(topInset: outer.safeAreaInsets.top) { header }
                        WalletUnavailable(store: store).padding(16)
                    }
                }
                .padding(.bottom, 16)
                .frame(maxWidth: 740)
                .frame(maxWidth: .infinity)
            }
            .ignoresSafeArea(edges: .top)
        }
        .background(OrbitalCanvas())
        .foregroundStyle(BaryaTokens.text)
        .toolbar(.hidden, for: .navigationBar)
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            await store.sync()
            await loadForecasts()
            await store.refreshInbox(force: true)
        }
        .task(id: ForecastKey(version: store.wallet?.version, currency: selectedCurrency)) { await loadForecasts() }
        .task(id: store.wallet?.version) { await store.refreshInbox() }
        .navigationDestination(isPresented: $showInbox) { InboxView(store: store, go: go) }
        .onChange(of: selectedCurrency) { chartPoint = nil }
        .sensoryFeedback(.selection, trigger: chartPoint?.civil)
        .onChange(of: availableCurrencies, initial: true) { _, values in
            if !values.contains(selectedCurrency) { selectedCurrency = values[0] }
        }
    }

    private struct ForecastKey: Equatable {
        let version: Int?
        let currency: Currency
    }

    private var reviewedKey: String? {
        store.session.map { "forecast-seen-\($0.user.id.uuidString)-\(selectedCurrency.rawValue)" }
    }

    /// The selected currency's forecast, compared with the version last reviewed in Future.
    private func loadForecasts() async {
        guard let wallet = store.wallet else { return }
        let reviewed = reviewedKey.flatMap { UserDefaults.standard.object(forKey: $0) as? Int }
        for currency in [selectedCurrency] {
            var request = ForecastRequest(currency: currency, anchorDate: ledgerDay(.now), days: 60)
            if currency == selectedCurrency, let reviewed, reviewed < wallet.version { request.compareVersion = reviewed }
            do {
                do {
                    forecasts[currency] = try await store.forecast(request)
                } catch let error as APIError where error.code == "cursor_ahead" && request.compareVersion != nil {
                    request.compareVersion = nil
                    forecasts[currency] = try await store.forecast(request)
                }
                if currency == selectedCurrency { problem = nil }
            } catch {
                if currency == selectedCurrency && !Task.isCancelled && forecasts[currency] == nil { problem = error.localizedDescription }
            }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { title; Spacer(minLength: 8); SyncStatus(store: store, action: showQueue); settingsLink }
            VStack(alignment: .leading, spacing: 4) { title; HStack { SyncStatus(store: store, action: showQueue); Spacer(); settingsLink } }
        }
    }

    private var title: some View {
        HStack(spacing: 10) {
            Image("Orbit").resizable().scaledToFit().frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Today").font(.title.weight(.semibold)).tracking(-0.8).fixedSize().accessibilityAddTraits(.isHeader)
                Text(Date.now.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                    .font(.subheadline).foregroundStyle(BaryaTokens.enamelInstrument)
            }
        }
    }

    /// Sentinel's headline; the full Inbox opens from here or from `barya://today/inbox`.
    private var inboxRow: some View {
        let count = store.local.inboxAttention
        return Button { showInbox = true } label: {
            HStack(spacing: 12) {
                // At accessibility sizes the icon and the count, which the summary already states, leave the text room.
                if !typeSize.isAccessibilitySize { inboxIcon(count) }
                VStack(alignment: .leading, spacing: 2) {
                    InstrumentLabel("Inbox")
                    Text(inboxSummary(store.local, offline: store.connection != .current || (store.local.inbox == nil && store.inboxProblem != nil)))
                        .font(.subheadline).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if count > 0 && !typeSize.isAccessibilitySize {
                    Text("\(count)").font(.subheadline.weight(.semibold)).monospacedDigit()
                        .padding(.horizontal, 8).frame(minWidth: 28, minHeight: 24)
                        .foregroundStyle(BaryaTokens.onAccent).background(BaryaTokens.accent, in: Capsule())
                        .contentTransition(.numericText())
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(BaryaTokens.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Inbox, " + inboxSummary(store.local, offline: store.connection != .current))
        .accessibilityIdentifier("inbox-row")
    }

    private func inboxIcon(_ count: Int) -> some View {
        Image(systemName: count > 0 ? "tray.full" : "tray")
            .font(.title3).foregroundStyle(count > 0 ? BaryaTokens.focus : BaryaTokens.instrument)
            .padding(8)
            .background(BaryaTokens.surfaceRaised, in: .rect(cornerRadius: 9))
            .symbolEffect(.bounce, value: reduceMotion ? 0 : count)
    }

    /// A new wallet's first steps; the instrument means little until an account holds a balance.
    private func setup(_ wallet: Wallet) -> some View {
        let steps: [(title: String, detail: String, done: Bool, action: String, run: () -> Void)] = [
            ("Add an account and its balance", "Chequing, savings, cash or a credit card. The opening balance starts your ledger.", !wallet.accounts.isEmpty, "Add account", { edit(.account) }),
            ("Add your work", "Your employer, pay rate and pay schedule, so Barya can estimate each paycheque.", !wallet.plans.employments.isEmpty, "Open Work", { go(.work) }),
            ("See where your cash is heading", "The forecast combines your balance, paycheques and bills for the weeks ahead.", false, "Open Future", { go(.forecast) }),
        ]
        return VStack(alignment: .leading, spacing: 14) {
            InstrumentLabel("Welcome to Barya")
            Text("Set up your wallet").font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text("Three steps connect your money, your work and the time ahead. Nothing is shared with a bank; you enter what Barya needs.")
                .foregroundStyle(BaryaTokens.muted)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: step.done ? "checkmark.circle.fill" : "\(index + 1).circle")
                        .font(.title2).foregroundStyle(step.done ? BaryaTokens.positive : BaryaTokens.instrument)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(step.title).font(.headline)
                        Text(step.detail).font(.subheadline).foregroundStyle(BaryaTokens.muted)
                        if index == 0 {
                            Button(step.action, action: step.run).buttonStyle(PrimaryAction())
                        } else {
                            Button(step.action, action: step.run).buttonStyle(SecondaryAction())
                        }
                    }
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Step \(index + 1)\(step.done ? ", done" : ""): \(step.title)")
            }
        }
    }

    private var settingsLink: some View {
        NavigationLink { settings } label: {
            Image(systemName: "gearshape").font(.title3).frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Settings")
    }

    private var availableCurrencies: [Currency] {
        let used = Set(store.wallet?.accounts.map(\.currency) ?? [])
        return used.isEmpty ? [.CAD] : Currency.allCases.filter { used.contains($0) }
    }

    // MARK: Primary instrument

    private let instrumentDetail = BaryaTokens.parchment.opacity(0.9)

    @ViewBuilder private func instrument(_ wallet: Wallet, _ forecast: Forecast?) -> some View {
        let balance = Trajectory.cents(wallet.cashHistory(in: selectedCurrency, days: 1).last?.balance ?? 0)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) { instrumentTitle.fixedSize(); Spacer(); currencyPicker; detailsButton(forecast) }
            VStack(alignment: .leading, spacing: 6) { instrumentTitle; HStack { currencyPicker; detailsButton(forecast) } }
        }
        if let forecast, let available = AvailableBeforePayday(forecast) {
            VStack(alignment: .leading, spacing: 8) {
                Figure(available.cents, code: selectedCurrency.rawValue, scale: .instrument,
                       tone: available.cents < 0 ? BaryaTokens.negative : BaryaTokens.text)
                    .contentTransition(reduceMotion ? .identity : .numericText(value: Double(available.cents)))
                    .animation(reduceMotion ? nil : .spring(duration: 0.6, bounce: 0), value: available.cents)
                    .accessibilityIdentifier("available-before-payday")
                Text(horizon(available, forecast)).font(.subheadline).foregroundStyle(instrumentDetail)
                change(available, forecast)
                // Confirmed cash appears here only when it differs from the headline; it is always in the details.
                if Int64(balance) != available.cents {
                    HStack(spacing: 6) {
                        Text("Cash today").font(.footnote).foregroundStyle(instrumentDetail)
                        Figure(Int64(balance), code: selectedCurrency.rawValue, scale: .body)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("available-balance")
                }
            }
            .sheet(isPresented: $showDetails) { details(available, forecast, balance: Int64(balance)) }
        } else if let problem {
            Label(problem, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(BaryaTokens.negative)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("Projecting cash").font(.subheadline).foregroundStyle(instrumentDetail)
                Capsule().fill(BaryaTokens.surfaceRaised).frame(width: 166, height: 36).accessibilityHidden(true)
                Capsule().fill(BaryaTokens.surfaceRaised).frame(width: 122, height: 9).accessibilityHidden(true)
            }
            .frame(minHeight: 130, alignment: .topLeading)
        }
    }

    @ViewBuilder private func detailsButton(_ forecast: Forecast?) -> some View {
        if forecast != nil {
            Button { showDetails = true } label: {
                Image(systemName: "info.circle").font(.body).frame(minWidth: 44, minHeight: 44)
            }
            .foregroundStyle(instrumentDetail)
            .accessibilityLabel("Forecast details")
        }
    }

    /// The full disclosure behind the headline: basis, low point, confirmed cash and the versions that reproduce it.
    private func details(_ available: AvailableBeforePayday, _ forecast: Forecast, balance: Int64) -> some View {
        let code = selectedCurrency.rawValue
        let reviewed = available.reviewedVersion ?? reviewedKey.flatMap { UserDefaults.standard.object(forKey: $0) as? Int }
        return NavigationStack {
            List {
                Section {
                    LabeledContent("Available before payday") { Figure(available.cents, code: code, scale: .body) }
                    LabeledContent("Lowest point", value: available.lowestOn == forecast.anchorDate ? "Today" : displayDay(available.lowestOn))
                    LabeledContent("Confirmed cash today") { Figure(balance, code: code, scale: .body) }
                } footer: {
                    Text("The lowest your cash reaches before payday, from \(available.basisLabel.lowercased()).")
                }
                Section("Since your last review") {
                    if let change = available.change, change != 0 {
                        LabeledContent("Change") { Figure(change, code: code, scale: .body, signed: true) }
                    }
                    LabeledContent("Reviewed forecast", value: reviewed.map { "Version \($0)" } ?? "Not reviewed yet")
                }
                Section("Reproducibility") {
                    LabeledContent("Ledger version", value: String(forecast.walletVersion))
                    LabeledContent("Calculation", value: forecast.calculationVersion)
                }
            }
            .navigationTitle("Forecast details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { showDetails = false } }
        }
        .presentationDetents([.medium, .large])
    }

    private var instrumentTitle: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Available before payday").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            UnitTag("Est", tone: instrumentDetail)
        }
    }

    private func horizon(_ available: AvailableBeforePayday, _ forecast: Forecast) -> String {
        guard let payday = available.payday else {
            return "No paycheque in the next \(forecast.points.count) days"
        }
        let days = CivilDay.days(until: payday, from: .now) ?? 0
        return "Payday \(displayDay(payday)) · \(days == 1 ? "tomorrow" : "in \(days) days")"
    }

    @ViewBuilder private func change(_ available: AvailableBeforePayday, _ forecast: Forecast) -> some View {
        if let change = available.change, let version = available.reviewedVersion, change != 0 {
            HStack(spacing: 6) {
                Image(systemName: change > 0 ? "arrow.up.right" : change < 0 ? "arrow.down.right" : "equal")
                    .foregroundStyle(change < 0 ? BaryaTokens.negative : change > 0 ? BaryaTokens.positive : BaryaTokens.instrument)
                    .accessibilityHidden(true)
                Figure(change, code: selectedCurrency.rawValue, scale: .body, signed: true,
                       tone: change < 0 ? BaryaTokens.negative : change > 0 ? BaryaTokens.positive : BaryaTokens.text)
                Text("since your last review").font(.footnote).foregroundStyle(instrumentDetail)
                    .accessibilityLabel("since reviewed forecast, version \(version)")
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var currencyPicker: some View {
        if availableCurrencies.count > 1 {
            Menu {
                Picker("Currency", selection: $selectedCurrency) {
                    ForEach(availableCurrencies) { currency in Text(currency.rawValue).tag(currency) }
                }
            } label: {
                Label(selectedCurrency.rawValue, systemImage: "chevron.down")
                    .font(.footnote.monospaced()).frame(minHeight: 44)
            }
            .accessibilityLabel("Currency, \(selectedCurrency.rawValue)")
        } else {
            UnitTag(selectedCurrency.rawValue, tone: instrumentDetail).accessibilityLabel("Currency, \(selectedCurrency.rawValue)")
        }
    }

    // MARK: Following panes

    private func events(_ forecast: Forecast) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if forecast.events.isEmpty {
                Text("No dated entries, paycheques or bills in the next \(forecast.points.count) days.")
                    .font(.subheadline).foregroundStyle(BaryaTokens.muted)
            }
            ForEach(Array(forecast.events.prefix(3).enumerated()), id: \.offset) { index, event in
                if index > 0 { Divider().overlay(BaryaTokens.border) }
                EventLine(event: event, currency: forecast.currency)
            }
        }
    }

    private func actions(_ wallet: Wallet) -> some View {
        Button { edit(wallet.accounts.isEmpty ? .account : .expense) } label: {
            Label(wallet.accounts.isEmpty ? "New account" : "Log expense", systemImage: "plus")
        }
        .buttonStyle(PrimaryAction())
    }
}

/// The trajectory's line styles, named in words.
struct TrajectoryLegend: View {
    var body: some View {
        HStack(spacing: 10) {
            item("Recorded", dash: [])
            item("Projected", dash: [4, 3])
        }
        .font(.caption2)
        .foregroundStyle(BaryaTokens.muted)
        .accessibilityHidden(true)
    }

    private func item(_ title: String, dash: [CGFloat]) -> some View {
        HStack(spacing: 4) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 4))
                path.addLine(to: CGPoint(x: 14, y: 4))
            }
            .stroke(BaryaTokens.positive, style: StrokeStyle(lineWidth: 1.5, dash: dash))
            .frame(width: 14, height: 8)
            Text(title)
        }
    }
}

/// One forecast event: date, description with its basis, and the signed amount.
struct EventLine: View {
    let event: Forecast.Event
    let currency: Currency
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        layout {
            Text(shortDay(event.date)).font(.caption.monospaced()).foregroundStyle(BaryaTokens.instrument)
                .frame(minWidth: typeSize.isAccessibilitySize ? nil : 48, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.description).font(.subheadline).foregroundStyle(BaryaTokens.text).lineLimit(3)
                Text(event.basis.title).font(.caption2).foregroundStyle(BaryaTokens.instrument)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Figure(CostInTime.cents(event.amount) ?? 0, code: currency.rawValue, scale: .body, signed: true,
                   tone: event.amount.hasPrefix("-") ? BaryaTokens.text : BaryaTokens.positive)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A civil date as a compact column value, such as Dec 08.
func shortDay(_ civil: String) -> String {
    guard let date = parsedDay(civil) else { return civil }
    return date.formatted(.dateTime.month(.abbreviated).day(.twoDigits))
}

struct WalletUnavailable: View {
    let store: WalletStore

    var body: some View {
        if store.connection == .connecting {
            ProgressView("Loading confirmed wallet").frame(maxWidth: .infinity).padding(30)
        } else {
            ContentUnavailableView {
                Label("Wallet unavailable", systemImage: "tray")
            } description: {
                Text("Connect to load your wallet before saving an offline entry.").foregroundStyle(BaryaTokens.muted)
            } actions: {
                Button("Check connection") { Task { await store.sync() } }
                    .disabled(store.connection == .expired)
            }
        }
    }
}
