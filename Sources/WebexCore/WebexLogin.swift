import CryptoKit
import Foundation

public struct WebexLogin: Sendable {
    public static let scheme = "squared"
    public static let redirect = scheme + "://oauth2"
    private static let clientID = "C70e4e60e38d9914894b5f284eae801eb07e22c997b5e6dbf726907ff113f1903"
    private static let secret = "91bd597ac08388493484ec8baf2392eceb2094a37007e7f99509371a5828b3fa"
    private static let helper = "https://oauth-helper-k.wbx2.com/helperservice/v1/actions/"
    private static let scopes = "Identity:Organization Identity:SCIM spark:all webexsquare:get_conversation"
    private let slotID: String
    private let slotState: String
    private let expires: Date
    private let state: String
    let verifier: String

    public init() {
        slotID = ""
        slotState = ""
        expires = .distantFuture
        state = ""
        verifier = ""
    }

    init(slotID: String, slotState: String, expires: Date, state: String = "test-state",
         verifier: String = "test-verifier") {
        self.slotID = slotID
        self.slotState = slotState
        self.expires = expires
        self.state = state
        self.verifier = verifier
    }

    public static func begin(email: String) async throws -> Self {
        struct Slot: Decodable {
            let slotId: String
            let slotState: String
            let expiresIn: TimeInterval
        }
        let state = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let verifier = state + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let (data, response) = try await helper("GetSlot", [
            "slotStateParam": email, "slotType": "mac_wxa", "isLogout": false,
            "isOTPEnabled": true, "theme": "light",
        ])
        guard response.statusCode == 200 else { throw WebexError.invalidInput("Couldn’t start Webex sign-in.") }
        let slot = try JSONDecoder().decode(Slot.self, from: data)
        guard !slot.slotId.isEmpty, !slot.slotState.isEmpty, slot.expiresIn > 0 else {
            throw URLError(.badServerResponse)
        }
        return Self(slotID: slot.slotId, slotState: slot.slotState,
                    expires: Date().addingTimeInterval(slot.expiresIn), state: state, verifier: verifier)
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

    static func authorizationCode(from data: Data) throws -> String {
        struct Grant: Decodable { let code: String? }
        guard let code = try JSONDecoder().decode(Grant.self, from: data).code, !code.isEmpty else {
            throw WebexError.invalidInput("Invalid Webex sign-in response. Please try again.")
        }
        return code
    }

    public func code() async throws -> String {
        while Date() < expires {
            let (data, response) = try await Self.helper("GetAuthZCode", ["slotId": slotID, "OTP": ""])
            if response.statusCode == 200 { return try Self.authorizationCode(from: data) }
            guard response.statusCode == 404 else {
                throw WebexError.invalidInput("Webex sign-in didn’t complete. Please try again.")
            }
            try await Task.sleep(for: .seconds(2))
        }
        throw WebexError.invalidInput("Webex sign-in timed out. Please try again.")
    }

    static func tokenRequest(_ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://idbroker.webex.com/idb/oauth2/v1/access_token?self_contained_token=true&token_version=2")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("sparkmac/46.11.0.36194", forHTTPHeaderField: "User-Agent")
        let credentials = Data("\(Self.clientID):\(Self.secret)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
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
