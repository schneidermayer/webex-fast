import Foundation
import Testing
@testable import WebexCore

struct WebexLoginTests {
    let login = WebexLogin(clientID: "test-client", secret: "private-secret")

    @Test func browserRequestKeepsCredentialsPrivate() throws {
        let url = login.authorizationURL
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.host == "webexapis.com")
        #expect(!url.absoluteString.contains(login.secret))
        #expect(!url.absoluteString.contains(login.verifier))
        #expect(items.contains(URLQueryItem(name: "redirect_uri", value: WebexLogin.redirect)))
        #expect(items.contains(URLQueryItem(name: "code_challenge_method", value: "S256")))
        #expect(items.first { $0.name == "code_challenge" }?.value?.count == 43)
    }

    @Test func callbackBoundToRequest() throws {
        let url = WebexLogin.redirect + "?state=\(login.state)&code=a%2Bb"
        #expect(try login.code(from: URL(string: url)!) == "a+b")
        for invalid in [url + "&state=other", url + "&code=other", url + "&error=access_denied",
                        url.replacingOccurrences(of: login.state, with: "wrong"),
                        url.replacingOccurrences(of: "oauth/", with: "other/")] {
            #expect(throws: WebexError.self) { try login.code(from: URL(string: invalid)!) }
        }
    }

    @Test func concurrentRefreshSharesOneResult() async throws {
        let saved = WebexSession(id: UUID(), clientID: "id", secret: "secret", access: "old",
                                 refresh: "refresh", expires: .distantPast)
        let restored = try #require(WebexSession.decode(try saved.stored))
        #expect(restored.id == saved.id)
        #expect(WebexSession.decode("manual-token") == nil)
        let tokens = SessionTokens(restored) { previous in
            try await Task.sleep(for: .milliseconds(10))
            return WebexSession(id: previous.id, clientID: previous.clientID, secret: previous.secret,
                                access: UUID().uuidString, refresh: "rotated", expires: .distantFuture)
        }
        async let first = tokens.access()
        async let second = tokens.access()
        let results = try await [first, second, tokens.access()]
        #expect(Set(results).count == 1)
        #expect(results.first != saved.access)
    }
}
