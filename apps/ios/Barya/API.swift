import Foundation
import OSLog

struct User: Codable, Equatable, Identifiable {
    let id: UUID
    let email: String?
    /// "required" while the account's authenticator code has not been entered in this session.
    var mfa: String?
}

/// The result of opening an email link: a session, which for a password reset is usable only to choose a new password.
struct LinkResult: Decodable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int?
    let user: User
    let recovery: Bool

    var session: Session { Session(accessToken: accessToken, refreshToken: refreshToken, expiresIn: expiresIn, user: user) }
}

struct SecurityInfo: Decodable, Equatable {
    let email: String
    var mfa: String?
    var assurance: String?
    let recentUntil: Int
    let factors: [Factor]

    struct Factor: Decodable, Equatable, Identifiable {
        let id: String
        let friendlyName: String
        var createdAt: String?
    }
}

struct Enrollment: Decodable, Equatable, Identifiable {
    var id: String { factorId }
    let factorId: String
    let secret: String
    let uri: String
    let qrCode: String
}

struct Session: Codable, Equatable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int?
    let user: User
}

struct APIError: Decodable, LocalizedError {
    let code: String
    let message: String
    var status: Int? = nil

    private enum CodingKeys: String, CodingKey { case code, message }
    var errorDescription: String? { message }
}

/// Why a request got no answer, so a sleeping server or a missing connection never reads as a rejected password.
enum ServerProblem: Error, Equatable {
    case offline, insecure, slow, unreachable

    init?(_ error: Error) {
        if let problem = error as? ServerProblem { self = problem; return }
        guard let code = (error as? URLError)?.code else { return nil }
        self = switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive: .offline
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .appTransportSecurityRequiresSecureConnection: .insecure
        case .timedOut: .slow
        default: .unreachable
        }
    }

    /// `local` names the development server a build was made for; people on hosted builds never see it.
    func message(local: String?) -> String {
        switch self {
        case .offline: "You’re offline. Connect to the internet, then try again."
        case .insecure: "Barya could not make a secure connection, so nothing was sent. Check your network and this device’s date."
        case .slow, .unreachable:
            if let local { "This build uses the test server at \(local), which isn’t answering. Start it, or install a build for the hosted server." }
            else if self == .slow { "The server took too long to answer. Try again in a moment." }
            else { "Barya could not reach the server. Try again in a moment." }
        }
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct API {
    let base: URL
    private let http: URLSession
    /// Holds a health check open while an idle server starts.
    private let patient: URLSession
    private let pause: Duration
    /// Diagnostics name the endpoint, result and duration. Never log an email, header, body, token or query.
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Barya", category: "network")

    init(base: URL, configuration: URLSessionConfiguration = .ephemeral, pause: Duration = .seconds(1)) {
        self.base = base
        self.pause = pause
        let config = configuration
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        http = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60
        patient = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    static func configured() -> API? {
        var address = Bundle.main.object(forInfoDictionaryKey: "BaryaAPIURL") as? String
        #if DEBUG
        address = ProcessInfo.processInfo.environment["BARYA_API_URL"] ?? address
        #endif
        guard let address, let url = validatedBase(address) else { return nil }
        return API(base: url)
    }

    static func isLocalDevelopmentHost(_ host: String) -> Bool {
        if ["localhost", "127.0.0.1", "::1"].contains(host) || host.hasSuffix(".local") { return true }
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) || (octets[0] == 192 && octets[1] == 168)
    }

    static func validatedBase(_ address: String) -> URL? {
        guard var pieces = URLComponents(string: address), let host = pieces.host,
              !host.isEmpty, pieces.user == nil, pieces.password == nil,
              pieces.fragment == nil, pieces.query == nil, ["", "/"].contains(pieces.path) else { return nil }
        pieces.host = host.lowercased()
        pieces.path = ""
        if pieces.scheme?.lowercased() == "https" {
            pieces.scheme = "https"
            if pieces.port == 443 { pieces.port = nil }
            return pieces.url
        }
        #if DEBUG
        // Development builds may use plain HTTP to loopback or a private network address (a Mac on the
        // same Wi-Fi); release builds require HTTPS everywhere.
        if pieces.scheme == "http", isLocalDevelopmentHost(host.lowercased()) {
            return pieces.url
        }
        #endif
        return nil
    }

    func signIn(email: String, password: String) async throws -> Session {
        try await call("v1/session", body: Credentials(email: email, password: password))
    }

    /// Sign-up, resend and recovery; each answers alike whether or not the address has an account.
    func account(_ path: String, email: String, password: String?) async throws {
        struct Body: Encodable { let email: String; let password: String? }
        struct Reply: Decodable { let status: String }
        let _: Reply = try await call(path, body: Body(email: email, password: password))
    }

    var localServer: String? { base.host().flatMap { Self.isLocalDevelopmentHost($0) ? $0 : nil } }

    /// Waits until the server answers its health check. Free hosting sleeps after 15 idle minutes and takes up to a
    /// minute to start. Only this read-only request repeats: up to six times over about half a minute of pauses.
    func ready() async throws {
        let attempts = localServer == nil ? 6 : 1
        for attempt in 1...attempts {
            let started = ContinuousClock.now
            var problem = ServerProblem.unreachable
            do {
                let (_, response) = try await patient.data(from: base.appending(path: "healthz"))
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                Self.log.notice("healthz attempt \(attempt): HTTP \(status) in \(Self.elapsed(started), privacy: .public)")
                if status == 200 { return }
            } catch {
                try Task.checkCancellation()
                problem = ServerProblem(error) ?? .unreachable
                Self.log.error("healthz attempt \(attempt): \(Self.code(error), privacy: .public) in \(Self.elapsed(started), privacy: .public)")
            }
            // Repeating cannot restore a connection, fix a certificate or hurry a server that used the full minute.
            guard problem == .unreachable, attempt < attempts else { throw problem }
            try await Task.sleep(for: pause * (1 << (attempt - 1)))
        }
    }

    private static func code(_ error: Error) -> String { "\((error as NSError).domain) \((error as NSError).code)" }
    private static func elapsed(_ start: ContinuousClock.Instant) -> String {
        start.duration(to: .now).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2)))
    }

    func verifyLink(tokenHash: String, type: String) async throws -> LinkResult {
        try await call("v1/account/verify", body: ["tokenHash": tokenHash, "type": type])
    }

    func security(token: String) async throws -> SecurityInfo {
        try await call("v1/account/security", token: token)
    }

    func reauthenticate(password: String, code: String?, token: String) async throws -> Session {
        try await call("v1/account/reauthenticate", token: token, body: ["password": password, "code": code].compactMapValues { $0 })
    }

    func verifyCode(_ code: String, factorId: String?, token: String) async throws -> Session {
        try await call("v1/account/mfa/verify", token: token, body: ["code": code, "factorId": factorId].compactMapValues { $0 })
    }

    func enroll(token: String) async throws -> Enrollment {
        try await call("v1/account/mfa/enroll", token: token, body: [String: String]())
    }

    func removeFactor(_ id: String, token: String) async throws {
        struct Reply: Decodable { let removed: Bool }
        let _: Reply = try await call("v1/account/mfa/remove", token: token, body: ["factorId": id])
    }

    func revokeSessions(scope: String, token: String) async throws {
        struct Reply: Decodable { let signedOut: Bool }
        let _: Reply = try await call("v1/account/sessions/revoke", token: token, body: ["scope": scope])
    }

    func changePassword(_ password: String, token: String) async throws {
        struct Reply: Decodable { let changed: Bool }
        let _: Reply = try await call("v1/account/password", token: token, body: ["password": password])
    }

    /// Every record the server keeps for the account, as the JSON file the person saves.
    func exportAccount(token: String) async throws -> Data {
        try await send("v1/account/export", token: token)
    }

    /// Ends every session, erases the wallet and deletes the sign-in. Needs a recent confirmation of the password.
    func deleteAccount(token: String) async throws {
        struct Reply: Decodable { let deleted: Bool }
        let _: Reply = try await call("v1/account/delete", token: token, body: ["confirm": "delete"])
    }

    func refresh(token: String) async throws -> Session {
        try await call("v1/session", body: Credentials(refreshToken: token))
    }

    func revoke(_ session: Session) async throws {
        struct Result: Decodable { let signedOut: Bool }
        func revokeToken(_ token: String) async throws {
            let result: Result = try await call("v1/session/logout", token: token, body: [String: String]())
            guard result.signedOut else { throw URLError(.badServerResponse) }
        }
        do {
            try await revokeToken(session.accessToken)
        } catch let error as APIError where error.status == 401 {
            guard let refreshToken = session.refreshToken else { throw error }
            let renewed: Session
            do {
                renewed = try await refresh(token: refreshToken)
            } catch let error as APIError where error.status == 401 {
                return
            }
            guard renewed.user.id == session.user.id else { throw URLError(.userAuthenticationRequired) }
            try await revokeToken(renewed.accessToken)
        }
    }

    func user(token: String) async throws -> User {
        try await call("v1/me", token: token)
    }

    func wallet(token: String) async throws -> Wallet {
        try await call("v1/wallet", token: token)
    }

    func walletFeed(after: Int, token: String) async throws -> WalletFeedPage {
        try await call("v1/wallet/feed", token: token, query: [URLQueryItem(name: "after", value: String(after))])
    }

    func commit(_ mutation: Mutation, token: String) async throws -> Wallet {
        try await call("v1/wallet/mutations", token: token, body: mutation)
    }

    func previewScenario(_ request: ScenarioRequest, token: String) async throws -> ScenarioPreview {
        try await call("v1/scenarios/preview", token: token, body: request)
    }

    func compare(_ request: MultiverseRequest, token: String) async throws -> MultiverseResult {
        try await call("v1/multiverse/evaluate", token: token, body: request)
    }

    func decide(_ request: DecisionRequest, token: String) async throws -> DecisionResult {
        try await call("v1/decisions/evaluate", token: token, body: request)
    }

    func autopilot(_ request: AutopilotRequest, token: String) async throws -> AutopilotResult {
        try await call("v1/autopilot/run", token: token, body: request)
    }

    func replay(_ request: ReplayRequest, token: String) async throws -> ReplayPage {
        try await call("v1/replay", token: token, body: request)
    }

    func pulse(_ request: ReviewRequest, token: String) async throws -> PulseReport {
        try await call("v1/pulse", token: token, body: request)
    }

    func blackBox(_ request: RecorderRequest, token: String) async throws -> WalletRecording {
        try await call("v1/black-box", token: token, body: request)
    }

    func flightPlan(_ request: ReviewRequest, token: String) async throws -> FlightPlan {
        try await call("v1/flight-plan", token: token, body: request)
    }

    func inbox(_ request: ReviewRequest, token: String) async throws -> Inbox {
        try await call("v1/inbox", token: token, body: request)
    }

    func forecast(_ request: ForecastRequest, token: String) async throws -> Forecast {
        try await call("v1/forecast", token: token, body: request)
    }

    func reconcile(_ request: ReconciliationRequest, token: String) async throws -> ReconciliationPreview {
        try await call("v1/wallet/reconciliation/preview", token: token, body: request)
    }

    func reviewPaycheques(_ request: ReviewRequest, token: String) async throws -> PaychequeReview {
        try await call("v1/paycheques/review", token: token, body: request)
    }

    func parseStatement(_ request: StatementText, token: String) async throws -> ParsedStatement {
        try await call("v1/statements/parse", token: token, body: request)
    }

    private struct Credentials: Encodable {
        var email: String?
        var password: String?
        var refreshToken: String?
    }

    private func call<Result: Decodable>(
        _ path: String, token: String? = nil, body: (any Encodable)? = nil, query: [URLQueryItem] = []
    ) async throws -> Result {
        try JSONDecoder().decode(Result.self, from: await send(path, token: token, body: body, query: query))
    }

    private func send(
        _ path: String, token: String? = nil, body: (any Encodable)? = nil, query: [URLQueryItem] = []
    ) async throws -> Data {
        guard var pieces = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        if !query.isEmpty { pieces.queryItems = query }
        guard let url = pieces.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let started = ContinuousClock.now
        let data: Data, response: URLResponse
        do { (data, response) = try await http.data(for: request) } catch {
            if !Task.isCancelled { Self.log.error("\(path, privacy: .public): \(Self.code(error), privacy: .public) in \(Self.elapsed(started), privacy: .public)") }
            throw error
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
        let decoder = JSONDecoder()
        if !(200...299).contains(status) {
            var error = (try? decoder.decode(APIError.self, from: data)) ?? APIError(
                code: "http_error", message: "Barya could not complete this request."
            )
            error.status = status
            Self.log.notice("\(path, privacy: .public): HTTP \(status) \(error.code, privacy: .public) in \(Self.elapsed(started), privacy: .public)")
            throw error
        }
        Self.log.debug("\(path, privacy: .public): HTTP \(status) in \(Self.elapsed(started), privacy: .public)")
        return data
    }
}
