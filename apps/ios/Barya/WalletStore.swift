import Foundation
import LocalAuthentication
import Observation

@Observable
final class WalletStore {
    /// The app's store, shared with App Intents that run in the app's process.
    static let shared = WalletStore()

    enum Connection: Equatable {
        case connecting, current, offline, expired
        /// The device is online but the server has not answered yet, as after free hosting sleeps.
        case waking
        case blocked(WalletSyncProblem)
    }

    /// The server as the sign-in screens see it. `waking` starts once a health check has gone unanswered for two seconds.
    enum Server: Equatable {
        case unknown, checking, waking, awake
        case problem(ServerProblem)
    }

    private(set) var local = LocalWallet()
    private(set) var inboxProblem: String?
    private(set) var autopilotProblem: String?
    /// A rule being enabled on this device; foreground runs wait so its first run is the one the person asked for.
    var autopilotHold: UUID?
    private(set) var session: Session?
    private(set) var connection = Connection.connecting
    private(set) var syncing = false
    private(set) var authenticating = false
    private(set) var server = Server.unknown
    /// Face ID guards the saved session. The flag is not secret: the session itself is in a keychain item only the
    /// current enrollment can read.
    private(set) var biometricLock = UserDefaults.standard.bool(forKey: "biometricLock") {
        didSet { UserDefaults.standard.set(biometricLock, forKey: "biometricLock") }
    }
    var autoLock = AutoLock(rawValue: UserDefaults.standard.integer(forKey: "autoLockSeconds")) ?? .immediately {
        didSet { UserDefaults.standard.set(autoLock.rawValue, forKey: "autoLockSeconds") }
    }
    private(set) var locked = UserDefaults.standard.bool(forKey: "biometricLock")
    private(set) var unlocking = false
    private(set) var unlockProblem: String?
    /// Whether Face ID was already offered since Barya last locked; a cancelled prompt waits for a tap.
    private(set) var prompted = false
    private(set) var unlocks = 0
    private(set) var unlockFailures = 0
    var offerBiometrics = false
    private var leftAt: Date?
    /// The Face ID check in progress, so choosing the password can close its prompt.
    private var biometricCheck: LAContext?
    private(set) var demo = false
    var message: String?

    let api: API?
    private let keychain = DeviceKeychain()
    private var repository: SecureWallet?
    private var started = false
    private var check: Task<Void, Error>?
    private var answered = ContinuousClock.now

    init(api: API? = API.configured()) {
        self.api = api
    }

    private var credentialAccount: String? {
        api.map { "session-" + SecureWallet.digest($0.base.absoluteString) }
    }
    private var protectedAccount: String? { credentialAccount.map { $0 + "-biometric" } }

    var walletAccessible: Bool { !locked && (!biometricLock || leftAt == nil) }
    var hasSetup: Bool { api != nil }
    var wallet: Wallet? { local.wallet }
    var canReviewFirst: Bool {
        guard connection == .current, !syncing, let wallet, let first = local.queue.first,
              let problem = first.problem, problem.canReview else { return false }
        return !problem.requiresFreshVersion || wallet.version != first.mutation.expectedVersion
    }

    func start() async {
        guard !started else { return }
        started = true
        guard let api, let credentialAccount else { return }
        // The saved session waits for Face ID; `unlock()` opens it.
        if biometricLock {
            started = false
            locked = true
            return
        }
        #if DEBUG
        let configuredToken = Bundle.main.object(forInfoDictionaryKey: "BaryaDemoToken") as? String
        if let demoToken = ProcessInfo.processInfo.environment["BARYA_DEMO_TOKEN"] ?? configuredToken, !demoToken.isEmpty {
            authenticating = true
            defer { authenticating = false }
            do {
                let account = credentialAccount + "-demo"
                if let saved = try keychain.read(account),
                   let restored = try? JSONDecoder().decode(Session.self, from: saved), restored.accessToken == demoToken {
                    try activate(restored, demo: true)
                } else {
                    let user = try await api.user(token: demoToken)
                    let verified = Session(accessToken: demoToken, refreshToken: nil, expiresIn: nil, user: user)
                    try keychain.write(JSONEncoder().encode(verified), account: account)
                    try activate(verified, demo: true)
                }
                return
            } catch let error as APIError where error.status == 401 {
                // A server with real accounts refuses the demo token; continue to ordinary sign-in without an alert.
            } catch {
                started = false
                if !Task.isCancelled { message = explain(error, fallback: "Barya could not open the sample wallet.") }
                return
            }
        }
        #endif
        do {
            if let data = try keychain.read(credentialAccount) {
                try activate(JSONDecoder().decode(Session.self, from: data), demo: false)
            }
        } catch { message = error.localizedDescription }
    }

    /// Waits for the server to be awake. Callers share one check, and an answer holds for ten minutes, safely inside
    /// the fifteen idle minutes after which free hosting sleeps.
    func reachServer() async throws {
        guard let api else { throw APIError(code: "unavailable", message: "This build needs a Barya server address.") }
        if server == .awake, answered.duration(to: .now) < .seconds(600) { return }
        if let check { return try await check.value }
        let task = Task {
            let slow = Task {
                try await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { server = .waking }
            }
            defer { slow.cancel(); check = nil }
            do {
                try await api.ready()
                answered = .now
                server = .awake
            } catch {
                server = .problem(ServerProblem(error) ?? .unreachable)
                throw error
            }
        }
        server = .checking
        check = task
        try await task.value
    }

    /// Sends credentials, codes and one-time links once, and only after the server has answered a health check. A
    /// request that gets no answer may still have arrived, so it is reported and never repeated.
    func submit<Result>(_ send: (API) async throws -> Result) async throws -> Result {
        try await reachServer()
        guard let api else { throw CancellationError() }
        do { return try await send(api) } catch {
            if ServerProblem(error) != nil { server = .unknown }
            throw error
        }
    }

    enum SignInProblem: Equatable {
        case unconfirmed(String)
        /// No answer came back, so the form keeps the password for another try.
        case unanswered(String)
        case codeRequired
        case message(String)
    }

    /// A password sign-in waiting for its authenticator code; it never opens the wallet or reaches the keychain.
    private(set) var pendingSignIn: Session?

    /// Signs in and reports problems for the form to show inline rather than as an alert.
    func signIn(email: String, password: String) async -> SignInProblem? {
        guard api != nil, !authenticating, !syncing else { return .message("Barya is finishing a sync. Try again in a moment.") }
        authenticating = true
        defer { authenticating = false }
        do {
            let result = try await submit { try await $0.signIn(email: email, password: password) }
            if let session, session.user.id != result.user.id {
                return .message("Sign in with the account that owns this wallet, or sign out first.")
            }
            if result.user.mfa == "required" {
                pendingSignIn = result
                return .codeRequired
            }
            try activate(result, demo: false)
            offerBiometricsIfUseful()
            return nil
        } catch let error as APIError where error.code == "email_not_confirmed" {
            return .unconfirmed(email)
        } catch let error as APIError where error.status == 401 {
            return .message("The email or password is not correct.")
        } catch {
            let text = explain(error, fallback: "Barya could not sign you in.")
            return Task.isCancelled ? nil : ServerProblem(error) == nil ? .message(text) : .unanswered(text)
        }
    }

    /// Opens the wallet with the session from a confirmation link, unless this device belongs to another account.
    func openConfirmed(_ result: Session) async -> SignInProblem? {
        guard let api else { return .message("This build needs a Barya server address.") }
        if let session {
            try? await api.revoke(result)
            return session.user.id == result.user.id ? nil : .message("This link belongs to another account. Sign out on this device first.")
        }
        // A fresh account has no authenticator; anything else signs in the usual way, with its code.
        if result.user.mfa == "required" {
            try? await api.revoke(result)
            return .message("Sign in with your password and authenticator code to continue.")
        }
        do { try activate(result, demo: false) } catch { return .message(error.localizedDescription) }
        offerBiometricsIfUseful()
        return nil
    }

    /// Finishes a sign-in with the authenticator code.
    func completeSignIn(code: String) async -> SignInProblem? {
        guard let pending = pendingSignIn, !authenticating else { return .message("Sign in again to continue.") }
        authenticating = true
        defer { authenticating = false }
        do {
            let result = try await submit { try await $0.verifyCode(code, factorId: nil, token: pending.accessToken) }
            guard result.user.id == pending.user.id else { return .message("Sign in again to continue.") }
            pendingSignIn = nil
            try activate(result, demo: false)
            offerBiometricsIfUseful()
            return nil
        } catch let error as APIError where error.status == 401 {
            pendingSignIn = nil
            return .message("This sign-in expired. Enter your password again.")
        } catch {
            return .message(explain(error, fallback: "Barya could not check the code."))
        }
    }

    func cancelPendingSignIn() async {
        guard let api, let pending = pendingSignIn else { return }
        pendingSignIn = nil
        try? await api.revoke(pending)
    }

    // MARK: Account security

    func securityInfo() async throws -> SecurityInfo {
        try await authorizedPreview { api, token in try await api.security(token: token) }
    }

    /// Confirms the password (and code) and continues with the fresh session the server returns.
    func reauthenticate(password: String, code: String?) async throws {
        let fresh = try await authorizedPreview { api, token in try await api.reauthenticate(password: password, code: code, token: token) }
        try adopt(fresh)
    }

    func enroll() async throws -> Enrollment {
        try await authorizedPreview { api, token in try await api.enroll(token: token) }
    }

    func confirmEnrollment(code: String, factorId: String) async throws {
        let stepped = try await authorizedPreview { api, token in try await api.verifyCode(code, factorId: factorId, token: token) }
        try adopt(stepped)
    }

    func removeFactor(_ id: String) async throws {
        try await authorizedPreview { api, token in try await api.removeFactor(id, token: token) }
    }

    func revokeSessions(everywhere: Bool) async throws {
        try await authorizedPreview { api, token in try await api.revokeSessions(scope: everywhere ? "global" : "others", token: token) }
        if everywhere { await signOut(revoke: false) }
    }

    /// Changing the password ends every session, this device's included.
    func changePassword(_ password: String) async throws {
        try await authorizedPreview { api, token in try await api.changePassword(password, token: token) }
        await signOut(revoke: false)
    }

    private func adopt(_ fresh: Session) throws {
        guard walletAccessible, let session, fresh.user.id == session.user.id else { throw APIError(code: "account_changed", message: "Sign in again to continue.") }
        try saveCredential(fresh)
        self.session = fresh
    }

    func account(_ path: String, email: String, password: String? = nil) async throws {
        try await submit { try await $0.account(path, email: email, password: password) }
    }

    // MARK: Face ID

    /// Checks Face ID, then opens the session it protects. Barya never falls back to the device passcode: a failed or
    /// changed Face ID leads to the password, and to the authenticator code when two-step verification is on.
    func unlock() async {
        guard locked, !unlocking, let protectedAccount else { return }
        unlocking = true
        prompted = true
        defer { unlocking = false }
        let context = LAContext()
        context.localizedFallbackTitle = ""
        biometricCheck = context
        defer { biometricCheck = nil }
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Unlock your Barya wallet.")
            else { return }
            guard locked, biometricCheck === context else { return }
            guard let data = try keychain.readProtected(protectedAccount, context: context) else {
                let name = Biometry.current().name
                signInInstead()
                message = "\(name) changed on this iPhone. Sign in with your password to turn it on again."
                return
            }
            if session == nil {
                try activate(JSONDecoder().decode(Session.self, from: data), demo: false)
                started = true
            }
            unlockProblem = nil
            locked = false
            unlocks += 1
        } catch let error as LAError where error.code == .biometryNotEnrolled || error.code == .passcodeNotSet {
            guard locked else { return }
            signInInstead()
            message = Biometry.problem(error)
        } catch where Biometry.cancelled(error) {
            return
        } catch let error as LAError {
            unlockFailures += 1
            unlockProblem = Biometry.problem(error)
        } catch {
            unlockFailures += 1
            unlockProblem = error.localizedDescription
        }
    }

    /// Leaves the lock screen for the password form. The wallet leaves memory; pending entries stay encrypted on
    /// this device and resume after signing in to the same account.
    func signInInstead() {
        biometricCheck?.invalidate()
        biometricCheck = nil
        if let protectedAccount {
            do { try keychain.remove(protectedAccount) }
            catch { unlockProblem = error.localizedDescription; return }
        }
        biometricLock = false
        Self.clearWidgets()
        pendingSignIn = nil
        session = nil
        local = LocalWallet()
        repository = nil
        connection = .connecting
        unlockProblem = nil
        locked = false
        started = true
    }

    /// Turns Face ID on after it succeeds once, then moves the saved session behind it.
    func enableBiometrics() async -> String? {
        guard let session, !demo, walletAccessible, let credentialAccount, let protectedAccount else { return "Sign in to turn this on." }
        let context = LAContext()
        context.localizedFallbackTitle = ""
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                   localizedReason: "Unlock Barya with \(Biometry.current().name).") else { return nil }
            guard let current = self.session, current.user.id == session.user.id, !locked else { return "Sign in again to continue." }
            try keychain.writeProtected(JSONEncoder().encode(current), account: protectedAccount)
            try keychain.remove(credentialAccount)
        } catch where Biometry.cancelled(error) {
            return nil
        } catch let error as LAError {
            return Biometry.problem(error)
        } catch {
            return error.localizedDescription
        }
        biometricLock = true
        offerBiometrics = false
        return nil
    }

    func disableBiometrics() {
        guard let session, walletAccessible, let credentialAccount, let protectedAccount else { return }
        do {
            try keychain.write(JSONEncoder().encode(session), account: credentialAccount)
            try keychain.remove(protectedAccount)
            biometricLock = false
        } catch { message = error.localizedDescription }
    }

    func declineBiometrics() {
        offerBiometrics = false
        UserDefaults.standard.set(true, forKey: "biometricOfferDeclined")
    }

    private func offerBiometricsIfUseful() {
        offerBiometrics = !biometricLock && !UserDefaults.standard.bool(forKey: "biometricOfferDeclined") && Biometry.current().available
    }

    func didEnterBackground(at now: Date = .now) {
        if leftAt == nil { leftAt = now }
    }

    /// Locks when Barya has been away for at least the auto-lock interval.
    func didBecomeActive(at now: Date = .now) {
        defer { leftAt = nil }
        guard let leftAt, biometricLock, session != nil, !locked, autoLock.due(leftAt: leftAt, now: now) else { return }
        locked = true
        prompted = false
        unlockProblem = nil
    }

    func explain(_ error: Error, fallback: String) -> String {
        ServerProblem(error)?.message(local: api?.localServer) ?? SignInView.explain(error, fallback: fallback)
    }

    /// Signs out on this device. Without `revoke` the server already ended the session (a password change or signing out everywhere).
    func signOut(revoke: Bool = true) async {
        guard !authenticating else { return }
        let closingSession = session
        authenticating = true
        defer { authenticating = false }
        do {
            if let credentialAccount { try keychain.remove(demo ? credentialAccount + "-demo" : credentialAccount) }
            if let protectedAccount { try keychain.remove(protectedAccount) }
            biometricLock = false
            locked = false
            session = nil
            local = LocalWallet()
            repository = nil
            connection = .connecting
            demo = false
            // Cached widget figures and a running session belong to the account that signed out.
            LiveSessionController.shared.discard()
            Self.clearWidgets()
            if revoke, let api, let closingSession {
                do { try await api.revoke(closingSession) }
                catch { message = "This workspace is closed. Barya could not confirm server sign-out." }
            }
        } catch { message = error.localizedDescription }
    }

    func enqueue(_ mutation: Mutation) -> Bool { enqueue([mutation]) }

    /// Queues related changes in one encrypted write, so the device keeps all of them or none.
    func enqueue(_ mutations: [Mutation]) -> Bool {
        var next = local
        for mutation in mutations { guard next.enqueue(mutation) else { return false } }
        do {
            try persist(next)
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func reviewFirst() {
        guard canReviewFirst, let wallet else { return }
        var next = local
        next.reviewFirst(using: wallet.version)
        do { try persist(next) }
        catch { message = error.localizedDescription }
    }

    func discardRejected() {
        guard local.queue.first?.problem != nil, !syncing else { return }
        var next = local
        next.discardRejected()
        do { try persist(next) }
        catch { message = error.localizedDescription }
    }

    func sync() async {
        guard let api, let session, walletAccessible, !syncing, !authenticating, connection != .expired else { return }
        syncing = true
        var token = session.accessToken
        defer { syncing = false }
        do {
            do {
                try await synchronize(api: api, token: session.accessToken)
            } catch let error as APIError where error.status == 401 {
                try requireCurrent(session.accessToken)
                guard let refreshToken = session.refreshToken else {
                    connection = .expired
                    return
                }
                let renewed: Session
                do {
                    renewed = try await api.refresh(token: refreshToken)
                } catch let error as APIError where [400, 401, 403].contains(error.status ?? 0) {
                    try requireCurrent(token)
                    connection = .expired
                    return
                }
                try requireCurrent(session.accessToken)
                guard renewed.user.id == session.user.id else {
                    connection = .expired
                    return
                }
                try saveCredential(renewed)
                self.session = renewed
                token = renewed.accessToken
                try await synchronize(api: api, token: token)
            }
            try requireCurrent(token)
            connection = .current
        } catch where !walletAccessible || self.session?.accessToken != token || Task.isCancelled {
            return
        } catch let error as APIError where error.status == 401 || error.status == 403 {
            connection = .expired
        } catch let error as APIError where error.status == 409 && error.code == "cursor_ahead" {
            connection = .blocked(.olderServer)
        } catch is CancellationError {
            return
        } catch let problem as WalletSyncProblem {
            connection = .blocked(problem)
        } catch let error as StorageError {
            connection = .offline
            message = error.localizedDescription
        } catch {
            connection = Self.connection(after: error)
        }
    }

    /// A device without a network is offline. A server that times out, refuses or answers 502–504 is still waking.
    static func connection(after error: Error) -> Connection {
        if let status = (error as? APIError)?.status, (502...504).contains(status) { return .waking }
        return switch ServerProblem(error) {
        case .slow?, .unreachable?: .waking
        default: .offline
        }
    }

    func previewScenario(_ request: ScenarioRequest) async throws -> ScenarioPreview {
        try await authorizedPreview { api, token in try await api.previewScenario(request, token: token) }
    }

    func replay(_ request: ReplayRequest) async throws -> ReplayPage {
        guard let owner = session?.user.id else { throw CancellationError() }
        let result = try await authorizedPreview { api, token in try await api.replay(request, token: token) }
        try Task.checkCancellation()
        guard session?.user.id == owner else { throw CancellationError() }
        guard result.walletVersion == wallet?.version else {
            throw APIError(code: "version_conflict", message: "Sync this wallet to update Replay.")
        }
        if !result.frames.isEmpty {
            var next = local
            next.playback = result
            try persist(next)
        }
        return result
    }

    func refreshPulse() async throws {
        guard let owner = session?.user.id else { return }
        let request = ReviewRequest(anchorDate: ledgerDay(.now))
        let result = try await authorizedPreview { api, token in try await api.pulse(request, token: token) }
        try Task.checkCancellation()
        guard session?.user.id == owner else { throw CancellationError() }
        guard result.walletVersion == wallet?.version else {
            throw APIError(code: "version_conflict", message: "Sync this wallet to update Pulse.")
        }
        var next = local
        next.pulse = result
        try persist(next)
    }

    func blackBox(_ request: RecorderRequest) async throws -> WalletRecording {
        guard let owner = session?.user.id else { throw CancellationError() }
        let result = try await authorizedPreview { api, token in try await api.blackBox(request, token: token) }
        try Task.checkCancellation()
        guard session?.user.id == owner else { throw CancellationError() }
        if request.toVersion == wallet?.version {
            var next = local
            next.recording = result
            try persist(next)
        }
        return result
    }

    func refreshFlightPlan() async throws {
        guard let owner = session?.user.id else { return }
        let request = ReviewRequest(anchorDate: ledgerDay(.now))
        let plan = try await authorizedPreview { api, token in try await api.flightPlan(request, token: token) }
        try Task.checkCancellation()
        guard session?.user.id == owner, plan.walletVersion == wallet?.version else { return }
        var next = local
        next.flightPlan = plan
        try persist(next)
    }

    func refreshGoals() async throws {
        guard let owner = session?.user.id else { return }
        let day = ledgerDay(.now)
        let result = try await compare(MultiverseRequest(currency: .CAD, anchorDate: day, days: 365))
        try Task.checkCancellation()
        guard session?.user.id == owner, result.walletVersion == wallet?.version else { return }
        var next = local
        next.goalForecast = SavedGoalForecast(version: result.walletVersion, day: day, goals: result.baseline.goals ?? [])
        try persist(next)
    }

    func compare(_ request: MultiverseRequest) async throws -> MultiverseResult {
        try await authorizedPreview { api, token in try await api.compare(request, token: token) }
    }

    func decide(_ request: DecisionRequest) async throws -> DecisionResult {
        try await authorizedPreview { api, token in try await api.decide(request, token: token) }
    }

    /// Evaluates Autopilot. A dry run writes nothing; a real run records virtual allocations and never touches the ledger.
    func autopilot(dryRun: Bool, only: UUID? = nil) async throws -> AutopilotResult {
        try await authorizedPreview { api, token in
            try await api.autopilot(AutopilotRequest(anchorDate: ledgerDay(.now), dryRun: dryRun, automationId: only), token: token)
        }
    }

    /// Reads rules, history and envelopes once per wallet version and keeps them in the encrypted cache.
    func refreshAutopilot(force: Bool = false) async {
        guard let version = wallet?.version, connection == .current else { return }
        if !force, let cached = local.autopilot, cached.walletVersion >= version { return }
        do {
            let result = try await autopilot(dryRun: true)
            var next = local
            next.autopilot = result
            try persist(next)
            autopilotProblem = nil
        } catch {
            if !Task.isCancelled { autopilotProblem = error.localizedDescription }
        }
    }

    /// Runs enabled rules after a synced revision while Barya is open, as the web does. Each (rule, event) pair runs once on the server.
    func runAutopilotInForeground() async {
        guard wallet != nil, connection == .current, local.queue.isEmpty, autopilotHold == nil else { return }
        _ = try? await autopilot(dryRun: false)
    }

    /// Reads Sentinel's inbox once per wallet version and day, and keeps it in the encrypted cache for offline reading.
    func refreshInbox(force: Bool = false) async {
        let today = ledgerDay(.now)
        guard let version = wallet?.version, connection == .current else { return }
        if !force, let cached = local.inbox, cached.walletVersion >= version, cached.anchorDate == today { return }
        do {
            let inbox = try await authorizedPreview { api, token in try await api.inbox(ReviewRequest(anchorDate: today), token: token) }
            var next = local
            next.inbox = inbox
            try persist(next)
            inboxProblem = nil
        } catch {
            if !Task.isCancelled { inboxProblem = error.localizedDescription }
        }
    }

    func forecast(_ request: ForecastRequest) async throws -> Forecast {
        try await authorizedPreview { api, token in try await api.forecast(request, token: token) }
    }

    func reconcile(_ request: ReconciliationRequest) async throws -> ReconciliationPreview {
        try await authorizedPreview { api, token in try await api.reconcile(request, token: token) }
    }

    func reviewPaycheques(anchorDate: String) async throws -> PaychequeReview {
        try await authorizedPreview { api, token in try await api.reviewPaycheques(ReviewRequest(anchorDate: anchorDate), token: token) }
    }

    /// Sends only text extracted on this device; the document itself never leaves it.
    func parseStatement(text: String) async throws -> ParsedStatement {
        try await authorizedPreview { api, token in try await api.parseStatement(StatementText(text: text), token: token) }
    }

    private func authorizedPreview<Result>(
        _ preview: (API, String) async throws -> Result
    ) async throws -> Result {
        guard let api, let original = session, walletAccessible, connection != .expired else {
            throw APIError(code: "unauthorized", message: "Sign in to run this comparison.")
        }
        let result: Result
        do {
            result = try await preview(api, original.accessToken)
        } catch let error as APIError where error.status == 401 {
            try requireCurrent(original.accessToken)
            await sync()
            guard let current = session, current.user.id == original.user.id,
                  current.accessToken != original.accessToken else { throw error }
            result = try await preview(api, current.accessToken)
        }
        guard walletAccessible, session?.user.id == original.user.id else { throw CancellationError() }
        return result
    }

    // A response can arrive after a lock, a password fallback or a session replacement.
    private func requireCurrent(_ token: String) throws {
        guard walletAccessible, session?.accessToken == token else { throw CancellationError() }
    }

    private func synchronize(api: API, token: String) async throws {
        try await catchUp(api: api, token: token)
        while let draft = local.queue.first, draft.problem == nil {
            try Task.checkCancellation()
            let posted: Wallet
            do {
                posted = try await api.commit(draft.mutation, token: token)
            } catch let error as APIError where [400, 404, 409, 422].contains(error.status ?? 0) {
                try requireCurrent(token)
                guard local.queue.first?.mutation.id == draft.mutation.id else { throw CancellationError() }
                var next = local
                next.queue[0].problem = QueueItem.Problem(
                    message: error.message, canReview: error.code == "version_conflict", requiresFreshVersion: true
                )
                try persist(next)
                try await catchUp(api: api, token: token)
                return
            }
            try Task.checkCancellation()
            try requireCurrent(token)
            guard local.queue.first?.mutation.id == draft.mutation.id else { throw CancellationError() }
            guard posted.version >= (wallet?.version ?? 0), posted.version > draft.mutation.expectedVersion else {
                throw WalletSyncProblem.invalidPage
            }
            var next = local
            next.wallet = posted
            next.queue.removeFirst()
            try persist(next)
        }
    }

    private func catchUp(api: API, token: String) async throws {
        guard wallet?.plans.scenarios != nil, wallet?.plans.goals != nil else {
            let current = try await api.wallet(token: token)
            try requireCurrent(token)
            guard current.version >= (wallet?.version ?? 0) else { throw WalletSyncProblem.olderServer }
            try Task.checkCancellation()
            var next = local
            next.wallet = current
            try persist(next)
            return
        }
        while let confirmed = wallet {
            try Task.checkCancellation()
            let page = try await api.walletFeed(after: confirmed.version, token: token)
            try Task.checkCancellation()
            try requireCurrent(token)
            let nextWallet = try confirmed.applying(page)

            if nextWallet.version != confirmed.version {
                var next = local
                next.wallet = nextWallet
                try persist(next)
            }
            if !page.hasMore { return }
        }
    }

    private func activate(_ result: Session, demo: Bool) throws {
        guard let api else { return }
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let storage = try SecureWallet(directory: support.appending(path: "Ledger", directoryHint: .isDirectory),
                                       scope: api.base.absoluteString + "|" + result.user.id.uuidString, keychain: keychain)
        let restored = try storage.load()
        if !demo { try saveCredential(result) }
        repository = storage
        local = restored
        session = result
        self.demo = demo
        connection = .connecting
    }

    private func saveCredential(_ session: Session) throws {
        guard let credentialAccount, let protectedAccount else { return }
        if biometricLock { return try keychain.writeProtected(JSONEncoder().encode(session), account: protectedAccount) }
        try keychain.write(JSONEncoder().encode(session), account: credentialAccount)
    }

    private func persist(_ next: LocalWallet) throws {
        guard let repository else { throw StorageError.database }
        try repository.save(next)
        local = next
    }
}
