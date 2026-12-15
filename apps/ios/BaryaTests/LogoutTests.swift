import Foundation
import Testing
@testable import Barya

private nonisolated final class LogoutProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var respond: ((URLRequest) async throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Task { @MainActor in
            do {
                let handler = try #require(Self.respond)
                let (status, data) = try await handler(request)
                let response = try #require(HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil))
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch { client?.urlProtocol(self, didFailWithError: error) }
        }
    }
    override func stopLoading() {}
}

@Suite(.serialized) struct LogoutTests {
    @Test(arguments: ["current", "expired", "invalid-refresh", "wrong-owner", "outage", "limited", "negative", "missing", "offline", "no-refresh"])
    func currentSessionRevocation(mode: String) async throws {
        let user = User(id: UUID(), email: nil)
        let session = Session(accessToken: "old", refreshToken: mode == "no-refresh" ? nil : "refresh", expiresIn: 1, user: user)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LogoutProtocol.self]
        let api = API(base: URL(string: "https://logout.example.test")!, configuration: config)
        var requests: [String] = []
        LogoutProtocol.respond = { request in
            let path = request.url!.path
            requests.append(path)
            #expect(request.httpMethod == "POST")
            if mode == "offline" { throw URLError(.notConnectedToInternet) }
            if path == "/v1/session" {
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                if mode == "invalid-refresh" { return (401, Data()) }
                if mode == "outage" { return (503, Data()) }
                if mode == "limited" { return (429, Data()) }
                let renewed = Session(accessToken: "renewed", refreshToken: "rotated", expiresIn: 3600,
                                      user: mode == "wrong-owner" ? User(id: UUID(), email: nil) : user)
                return (200, try JSONEncoder().encode(renewed))
            }
            #expect(path == "/v1/session/logout")
            let token = request.value(forHTTPHeaderField: "Authorization")
            #expect(token == (requests.count == 1 ? "Bearer old" : "Bearer renewed"))
            if mode == "negative" { return (200, Data(#"{"signedOut":false}"#.utf8)) }
            if mode == "missing" { return (200, Data("{}".utf8)) }
            if mode != "current", token == "Bearer old" { return (401, Data()) }
            return (200, Data(#"{"signedOut":true}"#.utf8))
        }
        defer { LogoutProtocol.respond = nil }
        var failed = false
        do { try await api.revoke(session) } catch { failed = true }
        #expect(failed == !["current", "expired", "invalid-refresh"].contains(mode))
        let count = mode == "expired" ? 3 : (["invalid-refresh", "wrong-owner", "outage", "limited"].contains(mode) ? 2 : 1)
        #expect(requests.count == count)
    }

    @Test(arguments: [200, 401]) func signOutDuringRefreshCannotReopenTheWallet(status: Int) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LogoutProtocol.self]
        let store = WalletStore(api: API(base: URL(string: "https://closed.example.test")!, configuration: config))
        let user = User(id: UUID(), email: nil)
        let opened = await store.openConfirmed(Session(accessToken: "old", refreshToken: "refresh", expiresIn: 1, user: user))
        try #require(opened == nil)
        var refreshed = false
        LogoutProtocol.respond = { request in
            if request.url!.path == "/v1/wallet" { return (401, Data()) }
            #expect(request.url!.path == "/v1/session")
            refreshed = true
            await store.signOut(revoke: false)
            return (status, try JSONEncoder().encode(Session(accessToken: "renewed", refreshToken: "rotated", expiresIn: 3600, user: user)))
        }
        defer { LogoutProtocol.respond = nil }
        await store.sync()
        #expect(refreshed)
        #expect(store.connection == .connecting)
        #expect(store.session == nil && store.wallet == nil && !store.syncing)
    }

    /// Shares this suite's stub. Health checks may repeat; a password goes out once, and only to a server that answered.
    @Test(arguments: ["awake", "asleep", "offline", "insecure", "down", "no-answer", "lost", "rejected", "limited"])
    func signInWakesTheServerAndSendsThePasswordOnce(mode: String) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LogoutProtocol.self]
        let store = WalletStore(api: API(base: URL(string: "https://wake.example.test")!, configuration: config, pause: .milliseconds(1)))
        var checks = 0, passwords = 0
        LogoutProtocol.respond = { request in
            if request.url!.path == "/healthz" {
                checks += 1
                #expect(request.httpMethod == "GET" && request.httpBody == nil && request.value(forHTTPHeaderField: "Authorization") == nil)
                switch mode {
                case "asleep" where checks == 1: throw URLError(.cannotConnectToHost)
                case "asleep" where checks == 2: return (503, Data())
                case "offline": throw URLError(.notConnectedToInternet)
                case "insecure": throw URLError(.serverCertificateUntrusted)
                case "down": throw URLError(.cannotFindHost)
                case "no-answer": throw URLError(.timedOut)
                default: return (200, Data())
                }
            }
            #expect(request.url!.path == "/v1/session")
            passwords += 1
            if mode == "lost" { throw URLError(.timedOut) }
            if mode == "rejected" { return (401, Data()) }
            if mode == "limited" { return (429, Data()) }
            // An account with an authenticator stops at the code step, so nothing reaches the keychain.
            return (200, try JSONEncoder().encode(Session(accessToken: "a", refreshToken: nil, expiresIn: 1, user: User(id: UUID(), email: nil, mfa: "required"))))
        }
        defer { LogoutProtocol.respond = nil }
        let result = await store.signIn(email: "person@example.test", password: "synthetic")
        let expected: (WalletStore.SignInProblem, Int, Int) = switch mode {
        case "awake": (.codeRequired, 1, 1)
        case "asleep": (.codeRequired, 3, 1)
        case "offline": (.unanswered("You’re offline. Connect to the internet, then try again."), 1, 0)
        case "insecure": (.unanswered(ServerProblem.insecure.message(local: nil)), 1, 0)
        case "down": (.unanswered("Barya could not reach the server. Try again in a moment."), 6, 0)
        case "no-answer": (.unanswered("The server took too long to answer. Try again in a moment."), 1, 0)
        case "lost": (.unanswered("The server took too long to answer. Try again in a moment."), 1, 1)
        case "rejected": (.message("The email or password is not correct."), 1, 1)
        default: (.message("Too many attempts. Wait a few minutes, then try again."), 1, 1)
        }
        #expect(result == expected.0)
        #expect(checks == expected.1 && passwords == expected.2)
    }

    @Test func localBuildsNameTheirServer() {
        #expect(API(base: URL(string: "http://10.0.0.5:8870")!).localServer == "10.0.0.5")
        #expect(API(base: URL(string: "https://api.example.com")!).localServer == nil)
        #expect(ServerProblem.unreachable.message(local: "10.0.0.5").contains("10.0.0.5"))
    }

    @Test func localAddressesMustBeCanonical() {
        for host in ["10.example.0.0.1", "192.168..1.1", "010.0.0.1", "172.16.0.1.example.org"] {
            #expect(!API.isLocalDevelopmentHost(host))
        }
    }

    @Test func autoLockWaitsForItsInterval() {
        let left = Date(timeIntervalSince1970: 1_000)
        #expect(AutoLock.immediately.due(leftAt: left, now: left))
        #expect(AutoLock.fifteenMinutes.due(leftAt: left, now: left.addingTimeInterval(-1)))
        #expect(!AutoLock.oneMinute.due(leftAt: left, now: left.addingTimeInterval(59)))
        #expect(AutoLock.oneMinute.due(leftAt: left, now: left.addingTimeInterval(60)))
        #expect(!AutoLock.fifteenMinutes.due(leftAt: left, now: left.addingTimeInterval(899)))
    }

    /// A signed-in wallet calls a sleeping server "waking"; only a device without a network is "offline".
    @Test func aSleepingServerIsNotOffline() {
        #expect(WalletStore.connection(after: URLError(.notConnectedToInternet)) == .offline)
        #expect(WalletStore.connection(after: URLError(.timedOut)) == .waking)
        #expect(WalletStore.connection(after: URLError(.cannotConnectToHost)) == .waking)
        #expect(WalletStore.connection(after: APIError(code: "unavailable", message: "", status: 503)) == .waking)
        #expect(WalletStore.connection(after: APIError(code: "bad_request", message: "", status: 400)) == .offline)
    }
}
