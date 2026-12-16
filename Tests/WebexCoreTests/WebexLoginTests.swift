import Foundation
import Testing
@testable import WebexCore

struct WebexLoginTests {
    let login = WebexLogin(slotID: "slot-id", slotState: "slot-state", expires: .distantFuture)

    @Test func browserRequestUsesOfficialHelperFlow() throws {
        let url = login.authorizationURL
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.host == "idbroker-eu.webex.com")
        #expect(url.path == "/idb/oauth2/v1/authorize")
        #expect(items.contains(URLQueryItem(name: "response_type", value: "code")))
        #expect(items.contains(URLQueryItem(name: "redirect_uri", value: "squared://oauth2")))
        #expect(items.contains(URLQueryItem(name: "state", value: "test-state")))
        #expect(items.contains(URLQueryItem(name: "goto", value: "slot-state")))
        #expect(items.contains(URLQueryItem(name: "cisKeepMeSignedInOption", value: "1")))
        #expect(items.contains(URLQueryItem(name: "isHideAuthzCode", value: "true")))
        #expect(items.contains(URLQueryItem(name: "code_challenge_method", value: "S256")))
        #expect(items.first { $0.name == "code_challenge" }?.value?.count == 43)
        #expect(items.contains { $0.name == "client_id" && $0.value?.hasPrefix("C") == true })
        #expect(items.contains { $0.name == "scope" && $0.value?.contains("spark:all") == true })
        #expect(!url.absoluteString.contains("client_secret"))
    }

    @Test func authorizationCodeRequiresOneNonemptyValue() throws {
        #expect(try WebexLogin.authorizationCode(from: Data(#"{"code":"a+b"}"#.utf8)) == "a+b")
        for invalid in [#"{"code":""}"#, #"{"code":null}"#, #"{}"#] {
            #expect(throws: WebexError.self) {
                try WebexLogin.authorizationCode(from: Data(invalid.utf8))
            }
        }
    }

    @Test func tokenRequestUsesBasicClientAuthentication() throws {
        let request = WebexLogin.tokenRequest([
            "grant_type": "authorization_code", "code": "a+b", "code_verifier": "test-verifier",
        ])
        #expect(request.url?.host == "idbroker.webex.com")
        #expect(request.url?.query == "self_contained_token=true&token_version=2")
        #expect(request.value(forHTTPHeaderField: "Authorization") ==
            "Basic QzcwZTRlNjBlMzhkOTkxNDg5NGI1ZjI4NGVhZTgwMWViMDdlMjJjOTk3YjVlNmRiZjcyNjkwN2ZmMTEzZjE5MDM6OTFiZDU5N2FjMDgzODg0OTM0ODRlYzhiYWYyMzkyZWNlYjIwOTRhMzcwMDdlN2Y5OTUwOTM3MWE1ODI4YjNmYQ==")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body.contains("code=a%2Bb"))
        #expect(body.contains("grant_type=authorization_code"))
        #expect(body.contains("code_verifier=test-verifier"))
        #expect(!body.contains("client_id"))
        #expect(!body.contains("client_secret"))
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
