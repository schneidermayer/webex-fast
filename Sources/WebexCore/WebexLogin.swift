import CryptoKit
import Foundation

public struct WebexLogin: Sendable {
    public static let scheme = "squared"
    public static let redirect = scheme + "://oauth2"
    private static let clientID = "Ccb2581f071a0714c8ab7d4777f70ebed26f1ef5f3261597f00afbb3a53c1ad88"
    private static let secret = "3139c95731c7718f110fcca3609d6f688b66f1d38da362b639d6fb2e83b67753"
    private static let deviceID = "6df58e7269db64bdc4c9297ccd7257f6ad7bc0d0bbd1ff827edcb3eddf0441e3"
    private static let helper = "https://oauth-helper-k.wbx2.com/helperservice/v1/actions/"
    private static let scopes = "Identity:Config Identity:Organization Identity:SCIM bc-sp-standard:user cloudMeetings:cmr identity:things_read identity:things_rw identity:tokens_rw meeting:login meeting:recordings_read meeting:schedules_read spark:all spark:calendar_read spark:calls_read spark:calls_write spark:e2ei spark:hotdesking_sessions_read spark:hotdesking_sessions_write webex-squared:draft_create webex-squared:get_meeting webex-squared:reminder webexsquare:create_locus webexsquare:get_conversation"
    private let slotState: String
    private let state: String
    let verifier: String

    public init() {
        slotState = ""
        state = ""
        verifier = ""
    }

    init(slotState: String, state: String = "test-state", verifier: String = "test-verifier") {
        self.slotState = slotState
        self.state = state
        self.verifier = verifier
    }

    public static func begin() async throws -> Self {
        struct Slot: Decodable {
            let slotId: String
            let slotState: String
            let expiresIn: TimeInterval
        }
        let state = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let verifier = state + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let (data, response) = try await helper("GetSlot", [
            "slotStateParam": "", "slotType": "mac_wxa", "isLogout": false,
            "isOTPEnabled": true, "theme": "light",
        ])
        guard response.statusCode == 200 else { throw WebexError.invalidInput("Couldn’t start Webex sign-in.") }
        let slot = try JSONDecoder().decode(Slot.self, from: data)
        guard !slot.slotId.isEmpty, !slot.slotState.isEmpty, slot.expiresIn > 0 else {
            throw URLError(.badServerResponse)
        }
        return Self(slotState: slot.slotState, state: state, verifier: verifier)
    }

    public var authorizationURL: URL {
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var url = URLComponents(string: "https://idbroker-eu.webex.com/idb/oauth2/v1/authorize")!
        url.queryItems = [
            URLQueryItem(name: "cisKeepMeSignedInOption", value: "1"),
            URLQueryItem(name: "isHideAuthzCode", value: "true"),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "redirect_uri", value: Self.redirect),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: Self.scopes),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "goto", value: slotState),
        ]
        return url.url!
    }

    static func helper(_ action: String, _ fields: [String: Any]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: URL(string: helper + action + "/invoke")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }

    public func code(from callback: URL) throws -> String {
        let invalid = WebexError.invalidInput("Invalid Webex sign-in response. Please try again.")
        guard var url = URLComponents(url: callback, resolvingAgainstBaseURL: false) else { throw invalid }
        let items = url.queryItems ?? []
        url.query = nil
        guard url.string == Self.redirect, items.filter({ $0.name == "state" }).map(\.value) == [state]
        else { throw invalid }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value, !code.isEmpty else { throw invalid }
        return code
    }

    static func tokenRequest(_ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://idbroker-eu.webex.com/idb/oauth2/v1/access_token?self_contained_token=true&token_version=2")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("sparkmac/46.11.0.36194", forHTTPHeaderField: "User-Agent")
        var form = URLComponents()
        let parameters = fields.merging([
            "client_id": Self.clientID, "client_secret": Self.secret, "device_id": Self.deviceID,
        ]) { _, new in new }
        form.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        return request
    }

    func exchange(_ fields: [String: String], id: UUID = UUID()) async throws -> WebexSession {
        let request = Self.tokenRequest(fields)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let status = (response as? HTTPURLResponse)?.statusCode.description ?? "network error"
            let detail = String(decoding: data.prefix(500), as: UTF8.self)
            throw WebexError.invalidInput("Webex token exchange failed (\(status)): \(detail)")
        }
        struct Tokens: Decodable {
            let access_token: String
            let refresh_token: String?
            let expires_in: TimeInterval
        }
        let tokens = try JSONDecoder().decode(Tokens.self, from: data)
        guard !tokens.access_token.isEmpty, tokens.expires_in > 0,
              let refresh = tokens.refresh_token ?? fields["refresh_token"], !refresh.isEmpty
        else { throw URLError(.badServerResponse) }
        return WebexSession(id: id, clientID: Self.clientID, secret: Self.secret, access: tokens.access_token,
                            refresh: refresh, expires: Date().addingTimeInterval(tokens.expires_in))
    }
}

struct WebexSession: Codable, Sendable {
    let id: UUID
    let clientID: String
    let secret: String
    let access: String
    let refresh: String
    let expires: Date

    var stored: String {
        get throws { String(decoding: try JSONEncoder().encode(self), as: UTF8.self) }
    }

    static func decode(_ value: String) -> Self? {
        try? JSONDecoder().decode(Self.self, from: Data(value.utf8))
    }
}

actor SessionTokens {
    private var current: WebexSession
    private var pending: Task<String, Error>?

    private let renew: @Sendable (WebexSession) async throws -> WebexSession

    private static func refresh(_ saved: WebexSession) async throws -> WebexSession {
        let login = WebexLogin()
        let next = try await login.exchange(["grant_type": "refresh_token", "refresh_token": saved.refresh], id: saved.id)
        try await KeychainToken.replace(saved, with: next)
        return next
    }

    init(_ session: WebexSession,
         renew: @escaping @Sendable (WebexSession) async throws -> WebexSession = SessionTokens.refresh) {
        current = session
        self.renew = renew
    }

    func access() async throws -> String {
        if current.expires.timeIntervalSinceNow > 120 { return current.access }
        if let pending { return try await pending.value }
        let task = Task {
            current = try await renew(current)
            return current.access
        }
        pending = task
        defer { pending = nil }
        return try await task.value
    }
}

extension KeychainToken {
    @MainActor static func replace(_ previous: WebexSession, with next: WebexSession) throws {
        // A sign-out or account switch can finish while the refresh is in flight.
        guard let value = load(), let saved = WebexSession.decode(value),
              saved.id == previous.id, saved.access == previous.access else { throw CancellationError() }
        guard save(try next.stored) else { throw WebexError.invalidInput("Couldn’t update Webex in Keychain.") }
    }
}
