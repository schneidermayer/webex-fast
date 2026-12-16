import Foundation
import Testing
@testable import WebexCore

struct WebexLoginTests {
    let login = WebexLogin(slotID: "slot-id", slotState: "slot-state", expires: .distantFuture)

    @Test func browserRequestUsesOfficialHelperFlow() throws {
        let url = login.authorizationURL
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.host == "idbroker.webex.com")
        #expect(url.path == "/idb/oauth2/v1/authorize")
        #expect(items.contains(URLQueryItem(name: "response_type", value: "code")))
        #expect(items.contains(URLQueryItem(name: "redirect_uri", value: "squared://oauth2")))
        #expect(items.contains(URLQueryItem(name: "state", value: "test-state")))
        #expect(items.contains(URLQueryItem(name: "goto", value: "slot-state")))
        #expect(items.contains { $0.name == "client_id" && $0.value?.hasPrefix("C") == true })
        #expect(items.contains { $0.name == "scope" && $0.value?.contains("spark:all") == true })
        #expect(!url.absoluteString.contains("client_secret"))
    }

    @Test func callbackCodeIsBoundToRequestState() throws {
        let callback = URL(string: "squared://oauth2?state=test-state&code=a%2Bb")!
        #expect(try login.code(from: callback) == "a+b")
        for invalid in ["squared://oauth2?state=other&code=a%2Bb",
                        "squared://oauth2?state=test-state&code=",
                        "squared://other?state=test-state&code=a%2Bb"] {
            #expect(throws: WebexError.self) { try login.code(from: URL(string: invalid)!) }
        }
    }

    @Test func authorizationCodeRequiresOneNonemptyValue() throws {
        #expect(try WebexLogin.authorizationCode(from: Data(#"{"code":"a+b"}"#.utf8)) == "a+b")
        for invalid in [#"{"code":""}"#, #"{"code":null}"#, #"{}"#] {
            #expect(throws: WebexError.self) {
                try WebexLogin.authorizationCode(from: Data(invalid.utf8))
            }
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
