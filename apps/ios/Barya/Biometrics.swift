import LocalAuthentication
import Security
import SwiftUI
import UIKit

/// How long Barya may stay in the background before it asks for Face ID again.
enum AutoLock: Int, CaseIterable, Identifiable {
    case immediately = 0, oneMinute = 60, fiveMinutes = 300, fifteenMinutes = 900

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .immediately: "Immediately"
        case .oneMinute: "After 1 minute"
        case .fiveMinutes: "After 5 minutes"
        case .fifteenMinutes: "After 15 minutes"
        }
    }

    func due(leftAt: Date, now: Date) -> Bool {
        now < leftAt || now.timeIntervalSince(leftAt) >= Double(rawValue)
    }
}

/// The device's biometric method, named the way iOS names it.
struct Biometry {
    let name: String
    let symbol: String
    let available: Bool

    static func current() -> Biometry {
        let context = LAContext()
        let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return switch context.biometryType {
        case .touchID: Biometry(name: "Touch ID", symbol: "touchid", available: available)
        case .opticID: Biometry(name: "Optic ID", symbol: "opticid", available: available)
        default: Biometry(name: "Face ID", symbol: "faceid", available: available)
        }
    }

    /// Copy for a failed check. Barya never falls back to the device passcode; the password is the way back in.
    static func problem(_ error: Error) -> String {
        let name = current().name
        return switch (error as? LAError)?.code {
        case .biometryLockout?: "\(name) is paused after too many tries. Lock your iPhone and unlock it with the passcode, then try again."
        case .biometryNotEnrolled?, .biometryNotAvailable?, .passcodeNotSet?:
            "\(name) is not set up on this iPhone. Sign in with your password."
        default: "\(name) didn’t recognize you. Try again, or sign in with your password."
        }
    }

    static func cancelled(_ error: Error) -> Bool {
        guard let code = (error as? LAError)?.code else { return false }
        return code == .userCancel || code == .systemCancel || code == .appCancel
    }
}

extension DeviceKeychain {
    /// Replaces the item with one that only this device's current enrollment can read. Adding or removing a face or
    /// finger makes it unreadable, so a changed enrollment always needs the password, and its code, again.
    func writeProtected(_ data: Data, account: String) throws {
        try remove(account)
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil)
        else { throw StorageError.keychain }
        var item = query(account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessControl as String] = access
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw StorageError.keychain }
    }

    /// Reads with a context that already passed the check, so iOS does not ask twice. Nil when the item is gone or
    /// its enrollment changed.
    func readProtected(_ account: String, context: LAContext) throws -> Data? {
        var search = query(account)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        search[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound || status == errSecAuthFailed { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw StorageError.keychain }
        return data
    }
}

@Observable
final class ShieldState {
    var active = true
}

/// A window above every sheet and alert: the Orbit while Barya is in the app switcher, the lock screen while locked.
final class Shield {
    static let shared = Shield()
    private var window: UIWindow?
    private let state = ShieldState()

    func update(store: WalletStore, active: Bool) {
        state.active = active
        if store.locked || !active {
            guard window == nil,
                  let scene = UIApplication.shared.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first else { return }
            let host = UIHostingController(rootView: ShieldView(store: store, state: state))
            host.view.backgroundColor = .black
            let cover = UIWindow(windowScene: scene)
            cover.windowLevel = .alert + 1
            cover.rootViewController = host
            cover.isHidden = false
            window = cover
        } else if let cover = window {
            window = nil
            // Touches and the keyboard return to the app while the cover fades; a tap on the lock screen made it key.
            cover.isUserInteractionEnabled = false
            cover.windowScene?.windows.first { $0 !== cover && $0.windowLevel == .normal }?.makeKey()
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.32, delay: 0, options: .curveEaseOut) { cover.alpha = 0 } completion: { _ in
                cover.isHidden = true
            }
        }
    }
}

struct ShieldView: View {
    let store: WalletStore
    let state: ShieldState
    private let biometry = Biometry.current()
    @State private var glow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack { OrbitalField(); OrbitRings() }.ignoresSafeArea()
            if store.locked {
                lock.transition(.opacity.combined(with: .scale(scale: 1.03)))
            } else {
                OrbitLockup().padding(24)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .environment(\.onEnamel, true)
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: store.locked)
        .sensoryFeedback(.success, trigger: store.unlocks)
        .sensoryFeedback(.error, trigger: store.unlockFailures)
    }

    private var lock: some View {
        VStack(alignment: .leading, spacing: 0) {
            OrbitLockup()
            Spacer()
            VStack(spacing: 18) {
                Image(systemName: biometry.symbol)
                    .font(.system(size: 46, weight: .thin))
                    .foregroundStyle(BaryaTokens.citron)
                    .frame(width: 124, height: 124)
                    .background {
                        Circle()
                            .fill(RadialGradient(colors: [BaryaTokens.citron.opacity(0.3), .clear], center: .center,
                                                 startRadius: 0, endRadius: 62))
                            .scaleEffect(glow ? 1.08 : 0.86)
                            .onChange(of: state.active && !reduceMotion, initial: true) { _, animate in
                                glow = false
                                if animate { withAnimation(.easeInOut(duration: 1.6).repeatCount(3)) { glow = true } }
                            }
                    }
                    .accessibilityHidden(true)
                Text("Barya is locked").font(.largeTitle.weight(.semibold)).tracking(-1.2)
                    .accessibilityAddTraits(.isHeader)
                Text("Your wallet stays encrypted on this iPhone until you unlock it.")
                    .foregroundStyle(.white.opacity(0.72))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            Spacer()
            VStack(spacing: 12) {
                if let problem = store.unlockProblem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("unlock-problem")
                }
                Button { Task { await store.unlock() } } label: {
                    Label("Unlock with \(biometry.name)", systemImage: biometry.symbol)
                }
                .buttonStyle(PrimaryAction())
                .disabled(store.unlocking)
                Button("Sign in with password") { store.signInInstead() }
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(24)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        // Offered once each time Barya locks, as soon as it is in front.
        .task(id: state.active) {
            if state.active, !store.prompted { await store.unlock() }
        }
    }
}

/// Offered once after a sign-in completes, including its authenticator code.
struct BiometricOffer: View {
    let store: WalletStore
    @State private var problem: String?
    private let biometry = Biometry.current()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: biometry.symbol)
                .font(.system(size: 40, weight: .thin))
                .foregroundStyle(BaryaTokens.focus)
                .accessibilityHidden(true)
            Text("Unlock Barya with \(biometry.name)").font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Barya keeps you signed in on this iPhone and asks for \(biometry.name) when you return. If \(biometry.name) changes, Barya asks for your password and authenticator code again.")
                .foregroundStyle(BaryaTokens.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let problem {
                Text(problem).foregroundStyle(BaryaTokens.negative).font(.subheadline)
            }
            Spacer(minLength: 0)
            Button("Turn on \(biometry.name)") { Task { problem = await store.enableBiometrics() } }
                .buttonStyle(PrimaryAction())
            Button("Not now") { store.declineBiometrics() }
                .buttonStyle(SecondaryAction())
        }
        .padding(24)
        .presentationDetents([.medium])
        .interactiveDismissDisabled()
    }
}
