import CryptoKit
import Foundation

public struct WebexLogin: Sendable {
    public static let scheme = "com.schneidermayer.webex-lite"
    public static let redirect = scheme + "://oauth/callback"
    public static let scopes = "spark:all meeting:schedules_read meeting:schedules_write"
    let clientID: String
    let secret: String
    let state = UUID().uuidString
    let verifier = UUID().uuidString + UUID().uuidString

    public init(clientID: String, secret: String) {
        self.clientID = clientID.trimmed
        self.secret = secret.trimmed
    }

    public static func saved() -> Self? {
        guard let value = KeychainToken.load(), let saved = WebexSession.decode(value) else { return nil }
        return Self(clientID: saved.clientID, secret: saved.secret)
    }

    public var authorizationURL: URL {
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var url = URLComponents(string: "https://webexapis.com/v1/authorize")!
        url.queryItems = [
            "client_id": clientID, "response_type": "code", "redirect_uri": Self.redirect,
            "scope": Self.scopes, "state": state, "code_challenge": challenge, "code_challenge_method": "S256",
        ].map { URLQueryItem(name: $0.key, value: $0.value) }
        return url.url!
    }

    func code(from callback: URL) throws -> String {
        let invalid = WebexError.invalidInput("Invalid Webex sign-in response. Please try again.")
        guard var url = URLComponents(url: callback, resolvingAgainstBaseURL: false) else { throw invalid }
        let items = url.queryItems ?? []
        url.query = nil
        guard url.string == Self.redirect, items.filter({ $0.name == "state" }).map(\.value) == [state]
        else { throw invalid }
        if items.contains(where: { $0.name == "error" }) {
            throw WebexError.invalidInput("Webex didn’t grant access. Check your integration and organization permissions.")
        }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value, !code.isEmpty else { throw invalid }
        return code
    }

    func exchange(_ fields: [String: String], id: UUID = UUID()) async throws -> WebexSession {
        var request = URLRequest(url: URL(string: "https://webexapis.com/v1/access_token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        let parameters = fields.merging(["client_id": clientID, "client_secret": secret]) { _, new in new }
        form.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw WebexError.invalidInput("Webex rejected the sign-in. Check your integration details and sign in again.")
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
        return WebexSession(id: id, clientID: clientID, secret: secret, access: tokens.access_token,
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
        let login = WebexLogin(clientID: saved.clientID, secret: saved.secret)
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
