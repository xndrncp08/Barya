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
                    }
                }
                .animation(reduceMotion ? nil : .snappy, value: mode)
                .sensoryFeedback(.error, trigger: problem) { _, new in new != nil }
                .sensoryFeedback(.success, trigger: sent)
            }
        }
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
            problem = Self.explain(error, fallback: "Barya could not create your account.")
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
            problem = Self.explain(error, fallback: "Barya could not send the link.")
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

/// A labelled field with room for an accessory and an inline error read after the label.
struct AuthField<Content: View, Accessory: View>: View {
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline.weight(.medium))
                Spacer()
                accessory
            }
            content
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .background(BaryaTokens.surface, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(error == nil ? BaryaTokens.border : BaryaTokens.negative))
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
