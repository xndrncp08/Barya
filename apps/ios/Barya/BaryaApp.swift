import LocalAuthentication
import SwiftUI

@main
struct BaryaApp: App {
    @State private var store = WalletStore()
    @State private var locked = true
    @AppStorage("deviceLockEnabled") private var deviceLockEnabled = false
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if deviceLockEnabled && locked {
                    AccountGate(title: "Barya is locked", detail: "Unlock with your device to see your wallet.") {
                        Button("Unlock wallet") { Task { await unlock() } }
                            .buttonStyle(PrimaryAction())
                    }
                } else if store.session == nil {
                    SignInView(store: store)
                } else {
                    WalletTabs(store: store, deviceLockEnabled: $deviceLockEnabled)
                }
            }
            .tint(BaryaTokens.primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BaryaTokens.canvas.ignoresSafeArea())
            .overlay {
                if phase != .active {
                    BaryaTokens.canvas.ignoresSafeArea().overlay { OrbitLockup() }
                        .accessibilityHidden(true)
                }
            }
            .alert("Barya", isPresented: Binding(get: { store.message != nil }, set: { show in
                if !show { store.message = nil }
            })) {
                Button("OK", role: .cancel) { store.message = nil }
            } message: {
                Text(store.message ?? "")
            }
            .onChange(of: phase) { _, value in
                if value == .background, deviceLockEnabled { locked = true }
            }
            .onChange(of: deviceLockEnabled) { _, enabled in
                if enabled && phase == .active { locked = false }
            }
            .task(id: phase) {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    if !deviceLockEnabled || !locked {
                        await store.start()
                        await store.sync()
                    }
                    do { try await Task.sleep(for: .seconds(2)) }
                    catch { return }
                }
            }
        }
    }

    private func unlock() async {
        let context = LAContext()
        do {
            locked = try await !context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your Barya wallet.")
        } catch let error as LAError where error.code == .userCancel || error.code == .systemCancel {
            return
        } catch { store.message = "Unlocking failed. Try Face ID or your device passcode again." }
    }
}

struct OrbitLockup: View {
    var body: some View {
        HStack(spacing: 7) {
            Image("Orbit").resizable().scaledToFit().frame(width: 35, height: 35)
            Text("barya").font(.system(.title2, design: .default, weight: .black)).tracking(-1.5)
        }
        .foregroundStyle(BaryaTokens.text)
        .accessibilityHidden(true)
    }
}

struct AccountGate<Content: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                OrbitLockup().padding(.bottom, 26)
                Text(title).font(.system(.largeTitle, design: .serif)).accessibilityAddTraits(.isHeader)
                Text(detail).foregroundStyle(BaryaTokens.muted)
                content.padding(.top, 18)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 40)
            .frame(maxWidth: 480, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(BaryaTokens.text)
    }
}

struct SignInView: View {
    let store: WalletStore
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        AccountGate(title: "Money meets time.", detail: store.hasSetup
                    ? "Sign in to see the same accounts and ledger on every device."
                    : "This build needs a Barya server address before you can sign in.") {
            if store.hasSetup {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("Email address", text: $email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    SecureField("Password", text: $password).textContentType(.password)
                }
                .textFieldStyle(.roundedBorder)
                if store.authenticating {
                    ProgressView("Signing in")
                } else {
                    Button("Sign in") {
                        let secret = password
                        password = ""
                        Task { await store.signIn(email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: secret) }
                    }
                    .buttonStyle(PrimaryAction())
                    .disabled(email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                }
            }
        }
    }
}

struct PrimaryAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 14)
            .foregroundStyle(BaryaTokens.onPrimary)
            .background(BaryaTokens.primary, in: RoundedRectangle(cornerRadius: 10))
            .opacity(enabled ? (configuration.isPressed ? 0.80 : 1) : 0.48)
    }
}
