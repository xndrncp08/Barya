import SwiftUI

/// The API's password policy (NIST SP 800-63B rev. 4): length rather than character classes, and no predictable runs
/// or personal context. The API also rejects the most common long passwords.
enum PasswordPolicy {
    static func checks(_ password: String, email: String) -> [(label: String, met: Bool)] {
        let name = email.lowercased().split(separator: "@").first.map(String.init) ?? ""
        let lower = password.lowercased()
        return [
            ("At least 15 characters", password.count >= 15),
            ("No repeated or sequential runs", !password.isEmpty && !predictable(lower)),
            ("Leaves out your email name and Barya", !password.isEmpty && !(name.count >= 4 && lower.contains(name)) && !lower.contains("barya")),
        ]
    }

    /// Fewer than five distinct characters, or a run of six repeated or consecutive characters, as the API checks.
    static func predictable(_ password: String) -> Bool {
        let scalars = password.unicodeScalars.map(\.value)
        if Set(scalars).count < 5 { return true }
        var same = 1, up = 1, down = 1
        for (previous, current) in zip(scalars, scalars.dropFirst()) {
            same = current == previous ? same + 1 : 1
            up = current == previous &+ 1 ? up + 1 : 1
            down = previous == current &+ 1 ? down + 1 : 1
            if same >= 6 || up >= 6 || down >= 6 { return true }
        }
        return false
    }

    static func problem(_ password: String, email: String) -> String? {
        if password.isEmpty { return "Enter a password." }
        if password.utf8.count > 72 { return "Use at most 72 bytes." }
        return checks(password, email: email).first { !$0.met }.map { "Your password needs: \($0.label.lowercased())." }
    }

    static func emailProblem(_ email: String) -> String? {
        if email.isEmpty { return "Enter your email address." }
        guard email.utf8.count <= 254, email.wholeMatch(of: /[^\s@<>()",;:\\\[\]]+@[^\s@<>()",;:\\\[\]]+\.[^\s@<>()",;:\\\[\].]+/) != nil else {
            return "Enter an email address like name@example.com."
        }
        return nil
    }
}

struct SignInView: View {
    let store: WalletStore
    @State private var mode = Mode.signIn
    @State private var email = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var errors: [Field: String] = [:]
    @State private var problem: String?
    @State private var unconfirmed: String?
    @State private var sent: Sent?
    @State private var busy = false
    @State private var wait = 0
    @State private var code = ""
    @FocusState private var focus: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    enum Mode { case signIn, create, forgot, sent, code }
    enum Field: Hashable { case email, password, confirm, code }
    struct Sent: Equatable { let email: String; let recovery: Bool }

    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var title: String {
        switch mode {
        case .signIn: "Money meets time."
        case .create: "Create your account"
        case .forgot: "Reset your password"
        case .sent: "Check your email"
        case .code: "Enter your code"
        }
    }
    private var detail: String {
        guard store.hasSetup else { return "This build needs a Barya server address before you can sign in." }
        switch mode {
        case .signIn: return "Sign in to see the same accounts and ledger on every device."
        case .create: return "Start with your email. You confirm it before your wallet opens."
        case .forgot: return "Enter your account's email and we'll send a link to choose a new password."
        case .sent: return ""
        case .code: return "Open your authenticator app and enter the six-digit code for Barya."
        }
    }

    var body: some View {
        AccountGate(title: title, detail: detail) {
            if store.hasSetup {
                VStack(alignment: .leading, spacing: 16) {
                    switch mode {
                    case .signIn: signIn
                    case .create: create
                    case .forgot: forgot
                    case .sent: checkEmail
                    case .code: codeStep
                    }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(BaryaTokens.negative)
                            .accessibilityIdentifier("auth-problem")
                    } else if mode != .sent {
                        ServerStatus(store: store, sending: busy)
                    }
                }
                .animation(reduceMotion ? nil : .snappy, value: mode)
                .animation(reduceMotion ? nil : .snappy, value: store.server)
                .sensoryFeedback(.error, trigger: problem) { _, new in new != nil }
                .sensoryFeedback(.success, trigger: sent)
            }
        }
        .task(id: phase) { if phase == .active, store.hasSetup { try? await store.reachServer() } }
        .task(id: wait) {
            guard wait > 0 else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { wait -= 1 }
        }
    }

    // MARK: Steps

    @ViewBuilder private var signIn: some View {
        emailField(content: .username)
        passwordField("Password", text: $password, field: .password, content: .password, submit: .go,
                      accessory: AnyView(Button("Forgot password?") { switchTo(.forgot) }.font(.subheadline)))
        Button { Task { await submitSignIn() } } label: { Text(busy ? "Signing in…" : "Sign in") }
            .buttonStyle(PrimaryAction()).disabled(busy)
        if let unconfirmed {
            VStack(alignment: .leading, spacing: 8) {
                Label("Confirm your email address to finish signing in. Open the link we sent to \(unconfirmed).", systemImage: "envelope.badge")
                    .font(.subheadline)
                Button("Send it again") { Task { await send(resend: true, to: unconfirmed) } }.disabled(busy)
            }
            .padding(12)
            .overlay(Rectangle().fill(BaryaTokens.instrument).frame(width: 2), alignment: .leading)
        }
        switchLink("New to Barya?", "Create an account") { switchTo(.create) }
    }

    @ViewBuilder private var create: some View {
        emailField(content: .username)
        passwordField("Password", text: $password, field: .password, content: .newPassword, submit: .next)
        checklist
        passwordField("Confirm password", text: $confirm, field: .confirm, content: .newPassword, submit: .go)
        Button { Task { await submitCreate() } } label: { Text(busy ? "Creating account…" : "Create account") }
            .buttonStyle(PrimaryAction()).disabled(busy)
        switchLink("Already have an account?", "Sign in") { switchTo(.signIn) }
    }

    @ViewBuilder private var forgot: some View {
        emailField(content: .username, submit: .send)
        Button { Task { await submitForgot() } } label: { Text(busy ? "Sending link…" : "Send reset link") }
            .buttonStyle(PrimaryAction()).disabled(busy)
        Button("Back to sign in", systemImage: "chevron.left") { switchTo(.signIn) }.font(.subheadline)
    }

    @ViewBuilder private var checkEmail: some View {
        if let sent {
            Image(systemName: "envelope.open").font(.title2).foregroundStyle(BaryaTokens.positive).accessibilityHidden(true)
            Text(sent.recovery
                 ? "If \(sent.email) belongs to a Barya account, a reset link is on its way. Open it on any device to choose a new password, then sign in here."
                 : "We sent a confirmation link to \(sent.email). Open it on any device to finish creating your account, then sign in here.")
            Text(sent.recovery ? "Check spam if it hasn’t arrived in a few minutes." : "Already have an account with this address? Sign in, or reset your password.")
                .font(.footnote).foregroundStyle(BaryaTokens.muted)
            Button { Task { await send(resend: !sent.recovery, to: sent.email) } } label: {
                Text(wait > 0 ? "Send again in \(wait)s" : busy ? "Sending…" : "Send again").monospacedDigit()
            }
            .buttonStyle(SecondaryAction()).disabled(busy || wait > 0)
            HStack {
                Button("Use a different email") { switchTo(sent.recovery ? .forgot : .create) }
                Spacer()
                Button("Back to sign in") { switchTo(.signIn) }
            }
            .font(.subheadline)
        }
    }

    @ViewBuilder private var codeStep: some View {
        AuthField(title: "Verification code", error: errors[.code]) {
            TextField("123456", text: $code)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .font(.title2.monospacedDigit())
                .focused($focus, equals: .code)
                .onChange(of: code) { _, value in
                    code = String(value.filter(\.isNumber).prefix(6))
                    // Clearing the field after a wrong code keeps its message; typing again dismisses it.
                    if !code.isEmpty { errors[.code] = nil }
                    if code.count == 6 { Task { await submitCode() } }
                }
                .accessibilityLabel("Verification code")
        }
        Button { Task { await submitCode() } } label: { Text(busy ? "Checking…" : "Continue") }
            .buttonStyle(PrimaryAction()).disabled(busy)
        Text("Lost your authenticator? Use another device where you set up Barya, or contact support to verify your identity. A password reset does not remove this step.")
            .font(.footnote).foregroundStyle(BaryaTokens.muted)
        Button("Use a different account", systemImage: "chevron.left") {
            Task { await store.cancelPendingSignIn() }
            switchTo(.signIn)
        }
        .font(.subheadline)
    }

    private func submitCode() async {
        guard !busy else { return }
        guard code.count == 6 else { errors[.code] = "Enter the six digits shown in your authenticator app."; focus = .code; return }
        busy = true
        defer { busy = false }
        if case .message(let text)? = await store.completeSignIn(code: code) {
            code = ""
            if store.pendingSignIn == nil { problem = text; switchTo(.signIn) } else { errors[.code] = text; focus = .code }
        }
    }

    // MARK: Controls

    private func emailField(content: UITextContentType, submit: SubmitLabel = .next) -> some View {
        AuthField(title: "Email", error: errors[.email]) {
            TextField("name@example.com", text: $email)
                .textContentType(content)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(submit)
                .focused($focus, equals: .email)
                .onSubmit {
                    if mode == .forgot { Task { await submitForgot() } } else { focus = .password }
                }
                .onChange(of: email) { errors[.email] = nil }
                .accessibilityLabel("Email")
        }
    }

    private func passwordField(_ title: String, text: Binding<String>, field: Field, content: UITextContentType, submit: SubmitLabel,
                               accessory: AnyView = AnyView(EmptyView())) -> some View {
        AuthField(title: title, error: errors[field], accessory: accessory) {
            PasswordInput(title: title, text: text, content: content)
                .submitLabel(submit)
                .focused($focus, equals: field)
                .onSubmit {
                    switch (mode, field) {
                    case (.create, .password): focus = .confirm
                    case (.create, _): Task { await submitCreate() }
                    default: Task { await submitSignIn() }
                    }
                }
                .onChange(of: text.wrappedValue) { errors[field] = nil }
        }
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(PasswordPolicy.checks(password, email: address), id: \.label) { check in
                Label(check.label, systemImage: check.met ? "checkmark.circle.fill" : "circle")
                    .font(.caption)
                    .foregroundStyle(check.met ? BaryaTokens.positive : BaryaTokens.muted)
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityLabel("\(check.label), \(check.met ? "done" : "not yet")")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Password requirements")
    }

    private func switchLink(_ prompt: String, _ action: String, perform: @escaping () -> Void) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { Text(prompt).foregroundStyle(BaryaTokens.muted); Button(action, action: perform) }
            VStack(alignment: .leading, spacing: 2) { Text(prompt).foregroundStyle(BaryaTokens.muted); Button(action, action: perform) }
        }
        .font(.subheadline)
    }

    private func switchTo(_ next: Mode) {
        mode = next
        password = ""
        confirm = ""
        errors = [:]
        problem = nil
        unconfirmed = nil
        focus = next == .sent ? nil : .email
    }

    // MARK: Actions

    private func submitSignIn() async {
        guard !busy else { return }
        errors = ([.email: PasswordPolicy.emailProblem(address), .password: password.isEmpty ? "Enter your password." : nil] as [Field: String?]).compactMapValues { $0 }
        if let first = [Field.email, .password].first(where: { errors[$0] != nil }) { focus = first; return }
        busy = true
        problem = nil
        unconfirmed = nil
        let secret = password
        password = ""
        defer { busy = false }
        switch await store.signIn(email: address, password: secret) {
        case .unconfirmed(let email)?: unconfirmed = email
        case .codeRequired?: code = ""; mode = .code; focus = .code
        case .unanswered(let text)?: problem = text; password = secret
        case .message(let text)?: problem = text; focus = .password
        case nil: break
        }
    }

    private func submitCreate() async {
        guard !busy else { return }
        errors = ([
            .email: PasswordPolicy.emailProblem(address),
            .password: PasswordPolicy.problem(password, email: address),
            .confirm: confirm.isEmpty ? "Enter the password again." : confirm != password ? "The passwords do not match." : nil,
        ] as [Field: String?]).compactMapValues { $0 }
        if let first = [Field.email, .password, .confirm].first(where: { errors[$0] != nil }) { focus = first; return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            try await store.account("v1/account", email: address, password: password)
            finish(Sent(email: address, recovery: false))
        } catch let error as APIError where error.code == "weak_password" {
            errors[.password] = error.message
            focus = .password
        } catch let error as APIError where error.code == "invalid_email" {
            errors[.email] = error.message
            focus = .email
        } catch {
            problem = store.explain(error, fallback: "Barya could not create your account.")
        }
    }

    private func submitForgot() async {
        guard !busy else { return }
        errors = ([.email: PasswordPolicy.emailProblem(address)] as [Field: String?]).compactMapValues { $0 }
        if errors[.email] != nil { focus = .email; return }
        await send(resend: false, to: address)
    }

    /// Sends a confirmation (resend) or recovery link; the reply is the same whether or not the address has an account.
    private func send(resend: Bool, to recipient: String) async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            try await store.account(resend ? "v1/account/resend" : "v1/account/recover", email: recipient)
            finish(Sent(email: recipient, recovery: !resend))
        } catch {
            problem = store.explain(error, fallback: "Barya could not send the link.")
        }
    }

    private func finish(_ value: Sent) {
        sent = value
        password = ""
        confirm = ""
        mode = .sent
        wait = 60
    }

    static func explain(_ error: Error, fallback: String) -> String {
        guard let error = error as? APIError else { return fallback }
        if error.status == 429 { return "Too many attempts. Wait a few minutes, then try again." }
        if let status = error.status, status >= 500 { return "Barya could not reach the sign-in service. Try again in a moment." }
        return error.message.isEmpty ? fallback : error.message
    }
}

/// The server's state while it matters to the form: waking after a quiet spell, or out of reach.
private struct ServerStatus: View {
    let store: WalletStore
    let sending: Bool

    var body: some View {
        switch store.server {
        case .waking:
            HStack(alignment: .top, spacing: 12) {
                ProgressView().tint(BaryaTokens.instrument)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Waking the server").font(.subheadline.weight(.medium))
                    Text(sending ? "This can take a minute. Your details are sent once, as soon as it answers."
                        : "This can take a minute after a quiet spell. You can fill in your details now.")
                        .font(.footnote).foregroundStyle(BaryaTokens.muted)
                }
            }
            .modifier(StatusBlock())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("server-waking")
            .onAppear { AccessibilityNotification.Announcement("Waking the server. This can take a minute.").post() }
        case .problem(let problem):
            VStack(alignment: .leading, spacing: 8) {
                Label(problem.message(local: store.api?.localServer), systemImage: problem == .offline ? "wifi.slash" : "exclamationmark.triangle")
                    .font(.subheadline)
                Button("Try again") { Task { try? await store.reachServer() } }.font(.subheadline)
            }
            .modifier(StatusBlock())
            .accessibilityIdentifier("server-problem")
        case .unknown, .checking, .awake: EmptyView()
        }
    }
}

/// A quiet notice inside the form, marked by the instrument rule.
private struct StatusBlock: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(Rectangle().fill(BaryaTokens.instrument).frame(width: 2), alignment: .leading)
    }
}

/// A labelled field with room for an accessory and an inline error read after the label.
struct AuthField<Content: View, Accessory: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let error: String?
    let accessory: Accessory
    let content: Content

    init(title: String, error: String?, accessory: Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.error = error
        self.accessory = accessory
        self.content = content()
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        VStack(alignment: .leading, spacing: 6) {
            layout {
                Text(title).font(.subheadline.weight(.medium))
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                accessory
            }
            content
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .background(BaryaTokens.canvas, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(error == nil ? BaryaTokens.border : BaryaTokens.negative))
            if let error {
                Text(error).font(.footnote).foregroundStyle(BaryaTokens.negative)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityHint(error ?? "")
    }
}

extension AuthField where Accessory == EmptyView {
    init(title: String, error: String?, @ViewBuilder content: () -> Content) {
        self.init(title: title, error: error, accessory: EmptyView(), content: content)
    }
}

/// A password entry with a show and hide control that keeps the content type for AutoFill and strong passwords.
struct PasswordInput: View {
    let title: String
    @Binding var text: String
    let content: UITextContentType
    @State private var visible = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if visible { TextField(title, text: $text) } else { SecureField(title, text: $text) }
            }
            .textContentType(content)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel(title)
            Button { visible.toggle() } label: {
                Image(systemName: visible ? "eye.slash" : "eye").frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(BaryaTokens.muted)
            .accessibilityLabel(visible ? "Hide \(title.lowercased())" : "Show \(title.lowercased())")
        }
    }
}

/// An email link delivered as a universal link: https://<link domain>/auth/confirm?token_hash=…&type=signup|recovery.
/// Only the configured web host is accepted, never the custom URL scheme, which any app or page can open.
struct AuthLink: Identifiable, Equatable {
    enum Kind: String { case signup, recovery }
    let tokenHash: String
    let kind: Kind
    var id: String { tokenHash }

    static var domain: String? {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["BARYA_LINK_DOMAIN"] { return override }
        #endif
        return Bundle.main.object(forInfoDictionaryKey: "BaryaLinkDomain") as? String
    }

    static func parse(_ url: URL, domain: String?) -> AuthLink? {
        guard let domain, !domain.isEmpty, url.scheme == "https", url.port == nil, url.user == nil, url.password == nil, url.fragment == nil,
              url.host?.lowercased() == domain.lowercased(), url.path == "/auth/confirm",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.count == 2,
              let token = items.first(where: { $0.name == "token_hash" })?.value, (1...256).contains(token.count),
              token.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_").contains($0) }),
              let kind = items.first(where: { $0.name == "type" })?.value.flatMap(Kind.init(rawValue:)) else { return nil }
        return AuthLink(tokenHash: token, kind: kind)
    }
}

/// Completes an email link in the app. The one-time token is spent only when the person taps the button, and a
/// reset session stays in memory: it can choose a new password, never open the wallet or reach the keychain.
struct EmailLinkView: View {
    let link: AuthLink
    let store: WalletStore
    @State private var step = Step.ready
    @State private var verified: Session?
    @State private var problem: String?
    @State private var busy = false
    @State private var code = ""
    @State private var password = ""
    @State private var again = ""
    @Environment(\.dismiss) private var dismiss

    enum Step { case ready, confirmed, code, password, changed, expired }

    private var email: String { verified?.user.email ?? "" }

    private var copy: (String, String) {
        switch step {
        case .ready: link.kind == .signup ? ("Confirm your email", "Confirm this address to finish creating your Barya account.")
            : ("Reset your password", "Continue to choose a new password for your Barya account.")
        case .confirmed: ("Email confirmed", "This link was for \(email). Open the wallet if that’s your account.")
        case .code: ("Enter your code", "Your account uses two-step verification. Enter the six-digit code from your authenticator app.")
        case .password: ("Choose a new password", "For \(email). This signs out your other devices; then you sign in with the new password.")
        case .changed: ("Password updated", "Sign in with your new password. Your other devices were signed out.")
        case .expired: ("This link has expired", "Links work once and for one hour. Request a new one from the sign-in screen.")
        }
    }

    var body: some View {
        NavigationStack {
            AccountGate(title: copy.0, detail: copy.1) {
                VStack(alignment: .leading, spacing: 16) {
                    controls
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(BaryaTokens.negative)
                    }
                }
                .sensoryFeedback(.error, trigger: problem) { _, new in new != nil }
                .sensoryFeedback(.success, trigger: step) { (_: Step, new: Step) in new == Step.changed || new == Step.confirmed }
            }
            .toolbar {
                if step != .changed { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { Task { await leave() } } } }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder private var controls: some View {
        switch step {
        case .ready:
            Button { Task { await open() } } label: {
                Text(busy ? "Checking…" : link.kind == .signup ? "Confirm email address" : "Continue")
            }
            .buttonStyle(PrimaryAction()).disabled(busy)
        case .confirmed:
            Button { Task { await openWallet() } } label: { Text(busy ? "Opening…" : "Open my wallet") }
                .buttonStyle(PrimaryAction()).disabled(busy)
            Button("Not my account") { Task { await leave() } }.font(.subheadline)
        case .code:
            AuthField(title: "Verification code", error: nil) {
                TextField("123456", text: $code)
                    .textContentType(.oneTimeCode).keyboardType(.numberPad).font(.title2.monospacedDigit())
                    .onChange(of: code) { _, value in code = String(value.filter(\.isNumber).prefix(6)) }
                    .accessibilityLabel("Verification code")
            }
            Button { Task { await submitCode() } } label: { Text(busy ? "Checking…" : "Continue") }
                .buttonStyle(PrimaryAction()).disabled(busy || code.count != 6)
            Text("Lost your authenticator? A reset link never removes two-step verification. Use another device where you set up Barya, or contact support from this address.")
                .font(.footnote).foregroundStyle(BaryaTokens.muted)
        case .password:
            passwordForm
        case .changed, .expired:
            Button { dismiss() } label: { Text(step == .changed ? "Back to sign in" : "Close") }.buttonStyle(PrimaryAction())
        }
    }

    @ViewBuilder private var passwordForm: some View {
        AuthField(title: "New password", error: nil) { PasswordInput(title: "New password", text: $password, content: .newPassword) }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(PasswordPolicy.checks(password, email: email), id: \.label) { check in
                Label(check.label, systemImage: check.met ? "checkmark.circle.fill" : "circle")
                    .font(.caption).foregroundStyle(check.met ? BaryaTokens.positive : BaryaTokens.muted)
                    .accessibilityLabel("\(check.label), \(check.met ? "done" : "not yet")")
            }
        }
        AuthField(title: "Confirm new password", error: nil) { PasswordInput(title: "Confirm new password", text: $again, content: .newPassword) }
        Button { Task { await change() } } label: { Text(busy ? "Changing…" : "Change password") }
            .buttonStyle(PrimaryAction()).disabled(busy)
    }

    private func run(_ fallback: String, _ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do { try await work() }
        catch let error as APIError where error.status == 410 || error.code == "link_expired" { verified = nil; step = .expired }
        catch { problem = store.explain(error, fallback: fallback) }
    }

    private func open() async {
        await run("Barya could not check this link.") {
            let result = try await store.submit { try await $0.verifyLink(tokenHash: link.tokenHash, type: link.kind.rawValue) }
            verified = result.session
            step = !result.recovery ? .confirmed : result.user.mfa == "required" ? .code : .password
        }
    }

    private func openWallet() async {
        guard let verified else { return }
        busy = true
        defer { busy = false }
        if case .message(let text)? = await store.openConfirmed(verified) { problem = text; self.verified = nil } else { dismiss() }
    }

    private func submitCode() async {
        await run("Barya could not check the code.") {
            guard let api = store.api, let verified else { return }
            do { self.verified = try await api.verifyCode(code, factorId: nil, token: verified.accessToken) }
            catch { code = ""; throw error }
            step = .password
        }
    }

    private func change() async {
        if let issue = PasswordPolicy.problem(password, email: email) { problem = issue; return }
        guard password == again else { problem = "The passwords do not match."; return }
        await run("Barya could not change your password.") {
            guard let api = store.api, let verified else { return }
            try await api.changePassword(password, token: verified.accessToken)
            self.verified = nil
            // Every session ended on the server, this device's included when it was signed in to the same account.
            if store.session?.user.id == verified.user.id { await store.signOut(revoke: false) }
            step = .changed
        }
    }

    /// Leaving ends a session the link opened but did not use.
    private func leave() async {
        if let verified, let api = store.api { try? await api.revoke(verified) }
        verified = nil
        dismiss()
    }
}
