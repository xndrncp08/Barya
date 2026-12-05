import LocalAuthentication
import SwiftUI

struct WalletTabs: View {
    let store: WalletStore
    @Binding var deviceLockEnabled: Bool
    @State private var selection = Tab.home
    @State private var edit: Mutation.Kind?
    @State private var showQueue = false
    @State private var feedback = 0
    @State private var workRoute: WorkRoute?
    @Environment(\.scenePhase) private var phase

    private enum Tab { case home, wallet, work, chronos, scenario }

    var body: some View {
        TabView(selection: $selection) {
            NavigationStack {
                Dashboard(store: store, showWallet: { selection = .wallet }, showQueue: { showQueue = true }, edit: open,
                          settings: SettingsView(store: store, deviceLockEnabled: $deviceLockEnabled, showQueue: { showQueue = true }))
            }
            .tabItem { Label("Home", systemImage: "house") }.tag(Tab.home)
            NavigationStack {
                LedgerView(store: store, showQueue: { showQueue = true }, edit: open)
            }
            .tabItem { Label("Wallet", systemImage: "wallet.pass") }.tag(Tab.wallet)
            NavigationStack { WorkView(store: store, route: $workRoute) }
                .tabItem { Label("Work", systemImage: "briefcase") }.tag(Tab.work)
            NavigationStack { ChronosView(store: store) }
                .tabItem { Label("Chronos", systemImage: "calendar") }.tag(Tab.chronos)
            NavigationStack { ScenarioView(store: store) }
                .tabItem { Label("Multiverse", systemImage: "point.3.connected.trianglepath.dotted") }.tag(Tab.scenario)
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
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showQueue) { QueueView(store: store).presentationDragIndicator(.visible) }
        .sensoryFeedback(.success, trigger: feedback)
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
            Label(label.text, systemImage: label.icon).font(.subheadline.weight(.semibold))
                .foregroundStyle(label.color)
                .padding(.vertical, 10).frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Open synchronization details")
    }
}

struct SettingsView: View {
    let store: WalletStore
    @Binding var deviceLockEnabled: Bool
    let showQueue: () -> Void
    @State private var showSignOut = false
    @State private var showReauth = false

    var body: some View {
        List {
            Section("Account") {
                LabeledContent("Signed in as", value: store.demo ? "Local demo" : store.session?.user.email ?? "Barya user")
                if store.connection == .expired && !store.demo {
                    Button("Sign in again") { showReauth = true }
                }
                Button("Sign out on this device", role: .destructive) { showSignOut = true }
                    .disabled(store.syncing || store.authenticating)
            }
            Section("Privacy") {
                Toggle("Lock wallet after leaving Barya", isOn: Binding(get: { deviceLockEnabled }, set: updateLock))
                Text("Barya uses Face ID, Touch ID or your device passcode to unlock. Cached records are encrypted on this device.")
                    .foregroundStyle(BaryaTokens.muted)
                    .font(.subheadline)
            }
            Section("Synchronization") {
                SyncStatus(store: store, action: showQueue)
                LabeledContent("Confirmed revision", value: store.wallet.map { String($0.version) } ?? "Unavailable")
                Text("Barya checks for changes while the app is open. Pending entries stay on this device until the server confirms them.")
                    .foregroundStyle(BaryaTokens.muted)
                    .font(.subheadline)
            }
        }
        .scrollContentBackground(.hidden)
        .background(BaryaTokens.canvas)
        .navigationTitle("Settings")
        .confirmationDialog("Sign out of Barya?", isPresented: $showSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { store.signOut() }
        } message: {
            Text("Pending entries stay encrypted on this device and can resume when you sign into the same account.")
        }
        .sheet(isPresented: $showReauth) {
            SignInView(store: store)
                .onChange(of: store.connection) { _, status in
                    if status != .expired { showReauth = false }
                }
                .presentationDragIndicator(.visible)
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
