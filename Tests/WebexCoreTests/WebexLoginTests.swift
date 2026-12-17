import Foundation
import Testing
@testable import WebexCore

struct WebexLoginTests {
    let login = WebexLogin(slotState: "slot-state", state: "test-state", verifier: "test-verifier")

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

    @Test func callbackCodeIsBoundToRequestState() throws {
        let callback = URL(string: "squared://oauth2?state=test-state&code=a%2Bb")!
        #expect(try login.code(from: callback) == "a+b")
        for invalid in ["squared://oauth2?state=other&code=a%2Bb",
                        "squared://oauth2?state=test-state&code=",
                        "squared://other?state=test-state&code=a%2Bb"] {
            #expect(throws: WebexError.self) { try login.code(from: URL(string: invalid)!) }
        }
    }

    @Test func tokenRequestMatchesNativeFormAuthentication() throws {
        let request = WebexLogin.tokenRequest([
            "grant_type": "authorization_code", "code": "a+b", "code_verifier": "test-verifier",
        ])
        #expect(request.url?.host == "idbroker-eu.webex.com")
        #expect(request.url?.query == "self_contained_token=true&token_version=2")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body.contains("code=a%2Bb"))
        #expect(body.contains("grant_type=authorization_code"))
        #expect(body.contains("code_verifier=test-verifier"))
        #expect(body.contains("client_id=Ccb2581f071a0714c8ab7d4777f70ebed26f1ef5f3261597f00afbb3a53c1ad88"))
        #expect(body.contains("client_secret=3139c95731c7718f110fcca3609d6f688b66f1d38da362b639d6fb2e83b67753"))
        #expect(body.contains("device_id=6df58e7269db64bdc4c9297ccd7257f6ad7bc0d0bbd1ff827edcb3eddf0441e3"))
    }

    @Test func concurrentRefreshSharesOneResult() async throws {
        let saved = WebexSession(id: UUID(), access: "old", refresh: "refresh", expires: .distantPast)
        let restored = try #require(WebexSession.decode(try saved.stored))
        #expect(restored.id == saved.id)
        #expect(WebexSession.decode("manual-token") == nil)
        let refresh = RequestGate()
        let tokens = SessionTokens(restored) { previous in
            await refresh.pause()
            return WebexSession(id: previous.id, access: UUID().uuidString, refresh: "rotated", expires: .distantFuture)
        }
        async let first = tokens.access()
        await refresh.waitForRequest()
        let second = try await tokens.access(releasing: refresh)
        let results = try await [first, second, tokens.access()]
        #expect(Set(results).count == 1)
        #expect(results.first != saved.access)
    }
}

private extension SessionTokens {
    // Release the first refresh on this actor as the second caller checks for a pending task.
    func access(releasing refresh: RequestGate) async throws -> String {
        refresh.resume()
        return try await access()
    }
}
