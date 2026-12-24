import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

/// Password, two-step verification, session controls, data export and account deletion. Each sensitive change first
/// confirms the password, and the authenticator code when two-step verification is on.
struct SecurityView: View {
    let store: WalletStore
    @State private var info: SecurityInfo?
    @State private var problem: String?
    @State private var note: String?
    @State private var sheet: Sheet?
    @State private var confirmEverywhere = false
    @State private var confirmDeletion = false
    @State private var exporting = false
    @State private var export: ExportFile?
    @State private var succeeded = 0

    enum Sheet: Identifiable {
        case password, setup, remove(SecurityInfo.Factor), delete
        var id: String {
            switch self {
            case .password: "password"
            case .setup: "setup"
            case .remove(let factor): "remove-" + factor.id
            case .delete: "delete"
            }
        }
    }

    private var enabled: Bool { !(info?.factors.isEmpty ?? true) }
    private let biometry = Biometry.current()

    var body: some View {
        List {
            if let note {
                Section { Label(note, systemImage: "checkmark.shield").foregroundStyle(BaryaTokens.positive) }
            }
            Section {
                LabeledContent("Email", value: info?.email ?? store.session?.user.email ?? "")
                Button("Change password", systemImage: "key") { sheet = .password }
            } header: { Text("Password") } footer: {
                Text("Changing your password signs you out on every device.")
            }
            Section {
                Toggle(isOn: Binding(get: { store.biometricLock }, set: { on in
                    if on { Task { problem = await store.enableBiometrics() } } else { store.disableBiometrics() }
                })) {
                    Label(biometry.name, systemImage: biometry.symbol)
                }
                .disabled(!biometry.available && !store.biometricLock)
                .accessibilityIdentifier("biometric-lock")
                if store.biometricLock {
                    Picker("Require \(biometry.name)", selection: Binding(get: { store.autoLock }, set: { store.autoLock = $0 })) {
                        ForEach(AutoLock.allCases) { Text($0.label).tag($0) }
                    }
                }
            } header: { Text(biometry.name) } footer: {
                Text(biometry.available || store.biometricLock
                     ? "Barya hides your wallet when it leaves the screen and asks for \(biometry.name) when you return. If \(biometry.name) changes on this iPhone, Barya asks for your password again."
                     : "Set up \(biometry.name) in the Settings app to lock Barya with it.")
            }
            Section {
                LabeledContent("Status") {
                    Label(enabled ? "On" : "Off", systemImage: enabled ? "checkmark.shield.fill" : "shield.slash")
                        .foregroundStyle(enabled ? BaryaTokens.positive : BaryaTokens.muted)
                }
                ForEach(info?.factors ?? []) { factor in
                    HStack {
                        Label { Text("Authenticator app") } icon: { Image(systemName: "lock.iphone") }
                        Spacer()
                        Button("Remove", role: .destructive) { sheet = .remove(factor) }.buttonStyle(.borderless)
                    }
                }
                Button(enabled ? "Add a backup authenticator" : "Set up authenticator app", systemImage: "plus.circle") { sheet = .setup }
                    .disabled(info == nil)
            } header: { Text("Two-step verification") } footer: {
                Text(enabled ? "Signing in and resetting your password ask for a code from your authenticator app."
                     : "Add a code from an authenticator app, such as Passwords, to every sign-in.")
            }
            Section("If you lose your authenticator") {
                Text("Barya has no backup codes. Add a second authenticator now, on another device or in a password manager you can recover, so one loss never locks you out. If every authenticator is gone, contact support from your account email; we verify your identity before removing two-step verification. A password reset alone never removes it.")
                    .font(.footnote).foregroundStyle(BaryaTokens.muted)
            }
            Section {
                Button("Sign out other devices", systemImage: "iphone.slash") {
                    Task {
                        do { try await store.revokeSessions(everywhere: false); note = "Other devices are signed out."; succeeded += 1 }
                        catch { problem = SignInView.explain(error, fallback: "Barya could not sign out other devices.") }
                    }
                }
                Button("Sign out everywhere", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirmEverywhere = true }
            } header: { Text("Sessions") } footer: {
                Text("Use this if a device is lost or shared. Signing out everywhere includes this iPhone.")
            }
            Section {
                Button(exporting ? "Preparing…" : "Export your data", systemImage: "square.and.arrow.up") { Task { await prepareExport() } }
                    .disabled(exporting)
                Button("Delete account", systemImage: "trash", role: .destructive) { confirmDeletion = true }
            } header: { Text("Your data") } footer: {
                Text("The export is a JSON file of every record Barya keeps for this account, with its history. Deleting your account signs out every device and permanently erases your wallet, its history and your sign-in.")
            }
            if let problem {
                Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(BaryaTokens.negative) }
            }
        }
        .navigationTitle("Security")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .sensoryFeedback(.success, trigger: succeeded)
        .confirmationDialog("Sign out everywhere?", isPresented: $confirmEverywhere, titleVisibility: .visible) {
            Button("Sign out everywhere", role: .destructive) { Task { try? await store.revokeSessions(everywhere: true) } }
        } message: {
            Text("Every browser and device, including this iPhone, signs out. Changes saved on this iPhone sync after you sign in again.")
        }
        .confirmationDialog("Delete your account?", isPresented: $confirmDeletion, titleVisibility: .visible) {
            Button("Continue", role: .destructive) { sheet = .delete }
        } message: {
            Text("Your wallet, its history and your sign-in are erased from Barya, and changes waiting to sync on this iPhone are discarded. This cannot be undone.")
        }
        .fileExporter(isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }), document: export,
                      contentType: .json, defaultFilename: "Barya export \(Date.now.formatted(.iso8601.year().month().day()))") { result in
            if case .success = result { note = "Your data is saved."; succeeded += 1 }
        }
        .sheet(item: $sheet) { item in
            NavigationStack {
                switch item {
                case .password:
                    PasswordChange(store: store, mfa: enabled)
                case .setup:
                    AuthenticatorSetup(store: store, mfa: enabled) { finished("Two-step verification is on. Keep a second authenticator as a backup.") }
                case .remove(let factor):
                    ConfirmIdentity(store: store, mfa: true, action: "Remove authenticator", destructive: true) {
                        try await store.removeFactor(factor.id)
                        finished((info?.factors.count ?? 0) > 1 ? "Authenticator removed." : "Two-step verification is off.")
                    }
                    .navigationTitle("Remove authenticator")
                case .delete:
                    ConfirmIdentity(store: store, mfa: enabled, action: "Delete account permanently", destructive: true) {
                        try await store.deleteAccount()
                    }
                    .navigationTitle("Delete account")
                }
            }
        }
    }

    private func load() async {
        do { info = try await store.securityInfo(); problem = nil }
        catch { problem = SignInView.explain(error, fallback: "Barya could not load your security settings.") }
    }

    private func prepareExport() async {
        exporting = true
        defer { exporting = false }
        do { export = ExportFile(data: try await store.exportAccount()); problem = nil }
        catch { problem = SignInView.explain(error, fallback: "Barya could not prepare your data.") }
    }

    private func finished(_ message: String) {
        sheet = nil
        note = message
        succeeded += 1
        Task { await load() }
    }
}

/// The account export, saved where the person chooses. Barya keeps no copy of the file.
nonisolated struct ExportFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// Confirms the current password, and the code when two-step verification is on, then performs the change.
struct ConfirmIdentity: View {
    let store: WalletStore
    let mfa: Bool
    let action: String
    var destructive = false
    let perform: () async throws -> Void
    @State private var password = ""
    @State private var code = ""
    @State private var problem: String?
    @State private var busy = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                AuthField(title: "Current password", error: nil) {
                    PasswordInput(title: "Current password", text: $password, content: .password).focused($focused)
                }
                if mfa {
                    AuthField(title: "Authenticator code", error: nil) {
                        TextField("123456", text: $code)
                            .textContentType(.oneTimeCode).keyboardType(.numberPad).font(.title3.monospacedDigit())
                            .onChange(of: code) { _, value in code = String(value.filter(\.isNumber).prefix(6)) }
                            .accessibilityLabel("Authenticator code")
                    }
                }
            } footer: { Text("Confirm it’s you to continue.") }
            .listRowBackground(Color.clear)
            if let problem { Text(problem).foregroundStyle(BaryaTokens.negative) }
            Button(busy ? "Confirming…" : action, role: destructive ? .destructive : nil) { Task { await confirm() } }
                .disabled(busy)
        }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .onAppear { focused = true }
        .sensoryFeedback(.error, trigger: problem) { _, new in new != nil }
    }

    private func confirm() async {
        guard !password.isEmpty else { problem = "Enter your current password."; return }
        guard !mfa || code.count == 6 else { problem = "Enter the six-digit code from your authenticator app."; return }
        busy = true
        defer { busy = false }
        do {
            try await store.reauthenticate(password: password, code: mfa ? code : nil)
            try await perform()
        } catch {
            code = ""
            problem = SignInView.explain(error, fallback: "Barya could not confirm it’s you.")
        }
    }
}

private struct AuthenticatorSetup: View {
    let store: WalletStore
    let mfa: Bool
    let done: () -> Void
    @State private var enrollment: Enrollment?
    @State private var code = ""
    @State private var problem: String?
    @State private var busy = false
    @State private var copied = false

    var body: some View {
        if let enrollment {
            Form {
                Section {
                    Link(destination: URL(string: enrollment.uri)!) {
                        Label("Add to Passwords", systemImage: "key.viewfinder")
                    }
                    if let qr = Self.qrImage(enrollment.uri) {
                        qr.resizable().interpolation(.none).scaledToFit().frame(maxWidth: 200)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("QR code to add Barya to an authenticator app on another device")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Setup key").font(.subheadline.weight(.medium))
                        Text(enrollment.secret.chunked(4)).font(.callout.monospaced()).textSelection(.enabled)
                        Button(copied ? "Copied" : "Copy setup key", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = enrollment.secret
                            copied = true
                        }
                        .buttonStyle(.borderless)
                    }
                } footer: {
                    Text("Add Barya to the Passwords app on this iPhone, scan the code with another device, or enter the setup key in any authenticator app.")
                }
                Section {
                    AuthField(title: "Code from your authenticator", error: problem) {
                        TextField("123456", text: $code)
                            .textContentType(.oneTimeCode).keyboardType(.numberPad).font(.title3.monospacedDigit())
                            .onChange(of: code) { _, value in code = String(value.filter(\.isNumber).prefix(6)); if !code.isEmpty { problem = nil } }
                            .accessibilityLabel("Code from your authenticator")
                    }
                }
                .listRowBackground(Color.clear)
                Button(busy ? "Checking…" : "Turn on two-step verification") { Task { await verify(enrollment) } }
                    .disabled(busy || code.count != 6)
            }
            .navigationTitle("Set up authenticator")
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ConfirmIdentity(store: store, mfa: mfa, action: "Continue") {
                enrollment = try await store.enroll()
            }
            .navigationTitle("Set up authenticator")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func verify(_ enrollment: Enrollment) async {
        busy = true
        defer { busy = false }
        do {
            try await store.confirmEnrollment(code: code, factorId: enrollment.factorId)
            done()
        } catch {
            code = ""
            problem = SignInView.explain(error, fallback: "Barya could not check the code.")
        }
    }

    /// A crisp QR code for the provisioning URI, drawn on the device rather than fetched.
    static func qrImage(_ text: String) -> Image? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return Image(decorative: image, scale: 1)
    }
}

private struct PasswordChange: View {
    let store: WalletStore
    let mfa: Bool
    @State private var confirmed = false
    @State private var password = ""
    @State private var again = ""
    @State private var problem: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    private var email: String { store.session?.user.email ?? "" }

    var body: some View {
        if confirmed {
            Form {
                Section {
                    AuthField(title: "New password", error: nil) { PasswordInput(title: "New password", text: $password, content: .newPassword) }
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(PasswordPolicy.checks(password, email: email), id: \.label) { check in
                            Label(check.label, systemImage: check.met ? "checkmark.circle.fill" : "circle")
                                .font(.caption).foregroundStyle(check.met ? BaryaTokens.positive : BaryaTokens.muted)
                        }
                    }
                    AuthField(title: "Confirm new password", error: nil) { PasswordInput(title: "Confirm new password", text: $again, content: .newPassword) }
                } footer: { Text("Every device signs out, including this iPhone. Sign in again with the new password.") }
                .listRowBackground(Color.clear)
                if let problem { Text(problem).foregroundStyle(BaryaTokens.negative) }
                Button(busy ? "Changing…" : "Change password") { Task { await change() } }.disabled(busy)
            }
            .navigationTitle("Change password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        } else {
            ConfirmIdentity(store: store, mfa: mfa, action: "Continue") { confirmed = true }
                .navigationTitle("Change password")
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func change() async {
        if let issue = PasswordPolicy.problem(password, email: email) { problem = issue; return }
        guard password == again else { problem = "The passwords do not match."; return }
        busy = true
        defer { busy = false }
        do { try await store.changePassword(password) }
        catch { problem = SignInView.explain(error, fallback: "Barya could not change your password.") }
    }
}

private extension String {
    /// Groups a setup key into blocks of four for reading aloud or typing.
    func chunked(_ size: Int) -> String {
        stride(from: 0, to: count, by: size).map { offset in
            let start = index(startIndex, offsetBy: offset)
            return String(self[start..<(index(start, offsetBy: size, limitedBy: endIndex) ?? endIndex)])
        }.joined(separator: " ")
    }
}
