import LocalAuthentication
import SwiftUI

struct WalletTabs: View {
    let store: WalletStore
    @Binding var deviceLockEnabled: Bool
    @State private var selection = WalletTabs.initialTab
    @State private var edit: Mutation.Kind?
    @State private var showQueue = false
    @State private var feedback = 0
    @State private var futureMode = FutureWorkspace.Mode.forecast
    @State private var workRoute: WorkRoute?
    @State private var showInbox = false
    @State private var showAutopilot = false
    @Environment(\.scenePhase) private var phase

    enum Tab: String { case home, money, work, future }

    private static var initialTab: Tab {
        #if DEBUG
        // Screenshot runs open a workspace directly.
        if let tab = ProcessInfo.processInfo.environment["BARYA_INITIAL_TAB"].flatMap(Tab.init(rawValue:)) { return tab }
        #endif
        return .home
    }

    var body: some View {
        TabView(selection: $selection) {
            NavigationStack {
                Dashboard(store: store, showWallet: { selection = .money }, showQueue: { showQueue = true }, edit: open,
                          settings: SettingsView(store: store, deviceLockEnabled: $deviceLockEnabled, showQueue: { showQueue = true }),
                          showInbox: $showInbox, go: go)
            }
            .environment(\.orbitalLight, .home)
            .tabItem { Label("Home", systemImage: "house") }.tag(Tab.home)
            NavigationStack {
                LedgerView(store: store, showQueue: { showQueue = true }, edit: open, showAutopilot: $showAutopilot)
            }
            .environment(\.orbitalLight, .money)
            .tabItem { Label("Money", systemImage: "list.bullet.rectangle") }.tag(Tab.money)
            NavigationStack { WorkView(store: store, route: $workRoute) }
                .environment(\.orbitalLight, .work)
                .tabItem { Label("Work", systemImage: "briefcase") }.tag(Tab.work)
            NavigationStack {
                FutureWorkspace(store: store, mode: $futureMode, go: go) {
                    selection = .home
                    showInbox = true
                }
            }
                .environment(\.orbitalLight, .future)
                .tabItem { Label("Future", systemImage: "chart.line.uptrend.xyaxis") }.tag(Tab.future)
        }
        // Enabled Autopilot rules run shortly after each synced revision while Barya is active, as on the web.
        .task(id: AutopilotTick(version: store.wallet?.version, active: phase == .active)) {
            guard phase == .active else { return }
            try? await Task.sleep(for: .milliseconds(2500))
            if !Task.isCancelled { await store.runAutopilotInForeground() }
        }
        .onOpenURL { url in
            guard url.scheme == "barya" else { return }
            if url.host == "today", url.path == "/inbox" {
                showInbox = true
                selection = .home
            } else if url.host == "money", url.path == "/autopilot" {
                showAutopilot = true
                selection = .money
            } else if url.host == "future", let mode = ["/replay": FutureWorkspace.Mode.replay, "/pulse": .pulse, "/black-box": .blackBox, "/flight-plan": .flightPlan, "/gravity": .gravity, "/goals": FutureWorkspace.Mode.goals, "/multiverse": FutureWorkspace.Mode.multiverse, "/decisions": .decisions][url.path] {
                futureMode = mode
                selection = .future
            }
        }
        .sheet(item: $edit) { kind in
            MutationForm(kind: kind, wallet: store.wallet, currency: .CAD) { mutation in
                let queued = store.enqueue(mutation)
                if queued {
                    feedback += 1
                    Task { await store.sync() }
                }
                return queued
            }
            .orbitalSheet()
        }
        .sheet(isPresented: $showQueue) { QueueView(store: store).orbitalSheet() }
        .sensoryFeedback(.success, trigger: feedback)
        .sensoryFeedback(.selection, trigger: selection)
        .onChange(of: phase, initial: true) { openSharedStatement() }
        .onChange(of: store.wallet?.version) { openSharedStatement() }
    }

    /// A PDF shared to Barya waits in the App Group inbox until the app opens its review.
    private func openSharedStatement() {
        #if DEBUG
        SharedInbox.seedForTesting()
        #endif
        guard phase == .active, let file = SharedInbox.next(), store.wallet?.plans.employments.isEmpty == false else { return }
        if case .statement(file) = workRoute { return }
        selection = .work
        workRoute = .statement(file)
    }

    private struct AutopilotTick: Equatable { let version: Int?; let active: Bool }

    /// Follows an Inbox action into the workspace that can act on it.
    private func go(_ destination: InboxDestination) {
        switch destination {
        case .forecast: futureMode = .forecast; selection = .future
        case .decisions: futureMode = .decisions; selection = .future
        case .work: workRoute = nil; selection = .work
        case .paycheques: workRoute = .review; selection = .work
        case .statement: workRoute = .statement(nil); selection = .work
        case .money: selection = .money
        }
    }

    private func open(_ kind: Mutation.Kind) { edit = kind }
}

struct SyncStatus: View {
    let store: WalletStore
    let action: () -> Void

    private var label: (text: String, icon: String, color: Color) {
        if case .blocked = store.connection { return ("Wallet needs review", "exclamationmark.circle", BaryaTokens.pending) }
        let queue = store.local.queue
        if queue.first?.problem != nil { return ("Review required", "exclamationmark.circle", BaryaTokens.pending) }
        if store.connection == .expired { return ("Sign in to sync", "lock", BaryaTokens.pending) }
        if !queue.isEmpty {
            return ("\(queue.count) pending", "clock.arrow.circlepath", BaryaTokens.pending)
        }
        switch store.connection {
        case .connecting: return ("Connecting", "arrow.clockwise", BaryaTokens.muted)
        case .current: return ("Synced", "checkmark.circle", BaryaTokens.positive)
        case .offline: return ("Offline", "wifi.slash", BaryaTokens.pending)
        case .expired: return ("Sign in to sync", "lock", BaryaTokens.pending)
        case .blocked: return ("Wallet needs review", "exclamationmark.circle", BaryaTokens.pending)
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: label.icon).accessibilityHidden(true)
                Text(label.text)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(label.color)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label.text)
        .accessibilityHint("Open synchronization details")
    }
}

struct SettingsView: View {
    let store: WalletStore
    @Binding var deviceLockEnabled: Bool
    let showQueue: () -> Void
    @State private var showSignOut = false
    @State private var showReauth = false
    @AppStorage(LiveStore.hideAmountsKey, store: LiveStore.defaults) private var hideAmounts = false

    var body: some View {
        List {
            Section {
                EnamelPane(style: .forest, spacing: 8) {
                    HStack(spacing: 14) {
                        Image("Orbit").resizable().scaledToFit().frame(width: 40, height: 40).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Account").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                            Text(store.demo ? "Local demo" : store.session?.user.email ?? "Barya user")
                                .foregroundStyle(BaryaTokens.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            Section("Access") {
                if store.connection == .expired && !store.demo {
                    Button("Sign in again") { showReauth = true }
                }
                if !store.demo {
                    NavigationLink { SecurityView(store: store) } label: {
                        SettingsLabel("Security", symbol: "lock.shield.fill", tint: BaryaTokens.forest)
                    }
                }
                Button(role: .destructive) { showSignOut = true } label: {
                    SettingsLabel("Sign out on this device", symbol: "rectangle.portrait.and.arrow.right", tint: BaryaTokens.negative)
                }
                .disabled(store.syncing || store.authenticating)
            }
            Section("Privacy") {
                Toggle(isOn: Binding(get: { deviceLockEnabled }, set: { updateLock($0) })) {
                    SettingsLabel("Lock wallet after leaving Barya", symbol: "faceid", tint: BaryaTokens.positive)
                }
                Text("Barya uses Face ID, Touch ID or your device passcode to unlock. Cached records are encrypted on this device.")
                    .foregroundStyle(BaryaTokens.muted)
                    .font(.subheadline)
            }
            Section {
                Toggle(isOn: $hideAmounts) {
                    SettingsLabel("Hide amounts on the Lock Screen", symbol: "eye.slash.fill", tint: BaryaTokens.hypothetical)
                }
                    .accessibilityIdentifier("hide-amounts")
                LockScreenPreview(hideAmounts: hideAmounts)
                    .listRowInsets(EdgeInsets())
            } header: {
                Text("Lock Screen and widgets")
            } footer: {
                Text(hideAmounts
                     ? "Work sessions show time and progress only. Widgets show dates without amounts, and Barya stops saving amounts for them."
                     : "Work sessions show time, progress and estimated gross. Widgets show estimated amounts from the last sync.")
                    .foregroundStyle(BaryaTokens.muted)
            }
            Section("Synchronization") {
                SyncStatus(store: store, action: showQueue)
                LabeledContent("Confirmed revision", value: store.wallet.map { String($0.version) } ?? "Unavailable")
                Text("Barya checks for changes while the app is open. Pending entries stay on this device until the server confirms them.")
                    .foregroundStyle(BaryaTokens.muted)
                    .font(.subheadline)
            }
        }
        .orbitalList()
        .navigationTitle("Settings")
        .onChange(of: hideAmounts) { _, _ in
            LiveSessionController.shared.privacyChanged()
            Task { await store.refreshWidgets() }
        }
        .confirmationDialog("Sign out of Barya?", isPresented: $showSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await store.signOut() } }
        } message: {
            Text("Pending entries stay encrypted on this device and can resume when you sign into the same account.")
        }
        .sheet(isPresented: $showReauth) {
            SignInView(store: store)
                .onChange(of: store.connection) { _, status in
                    if status != .expired { showReauth = false }
                }
                .orbitalSheet()
        }
    }

    private func updateLock(_ enabled: Bool) {
        if enabled {
            var error: NSError?
            guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                store.message = "Set a device passcode to enable wallet locking."
                return
            }
        }
        deviceLockEnabled = enabled
    }
}

/// What the Lock Screen shows for a work session under the current privacy setting.
struct LockScreenPreview: View {
    let hideAmounts: Bool

    var body: some View {
        let now = Date.now
        let session = LiveSessionController.shared.session ?? WorkSession(
            employmentId: UUID(), employer: "Example shift", rateCents: 2150,
            started: now.addingTimeInterval(-3 * 3600 - 25 * 60), plannedEnd: now.addingTimeInterval(4 * 3600 + 35 * 60),
            pauses: [.init(start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-1800))])
        VStack(alignment: .leading, spacing: 0) {
            InstrumentLabel("Lock Screen preview").padding([.horizontal, .top], 16)
            SessionLockScreenView(employer: session.employer, currency: session.currency,
                                  state: .init(session, at: now, hideAmounts: hideAmounts))
                .background(BaryaTokens.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
                .padding(12)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("lock-screen-preview")
    }
}
