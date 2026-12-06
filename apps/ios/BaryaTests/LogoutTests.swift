import Foundation
import Testing
@testable import Barya

private nonisolated final class LogoutProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var respond: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Task { @MainActor in
            do {
                let handler = try #require(Self.respond)
                let (status, data) = try handler(request)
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
}
