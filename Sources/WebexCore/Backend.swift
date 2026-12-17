import CryptoKit
import Foundation
import Security

public enum Recipient: Sendable {
    case space(String)
    case email(String)
}

public protocol WebexBackend: Sendable {
    func me() async throws -> Person
    func people(matching query: String) async throws -> [Person]
    func people(ids: [String]) async throws -> [Person]
    func listTeams() async throws -> [Team]
    func listSpaces() async throws -> [Space]
    func publicSpaces() async throws -> [Space]
    func space(id: String) async throws -> Space
    func createTeam(name: String) async throws -> Team
    func createSpace(title: String, teamId: String?, publicDescription: String?) async throws -> Space
    func updateSpace(id: String, title: String, makePrivate: Bool) async throws -> Space
    func members(roomId: String) async throws -> [Person]
    func invite(email: String, roomId: String) async throws -> Person
    func remove(_ member: Person, roomId: String) async throws
    func message(id: String, roomId: String) async throws -> Message
    func listMessages(roomId: String, before: String?, max: Int) async throws -> [Message]
    func sendMessage(to recipient: Recipient, text: String, parentId: String?, file: URL?) async throws -> Message
    func attachmentInfo(_ url: URL) async throws -> SharedFile
    func download(_ url: URL) async throws -> Download
    /// Decrypting the title takes an extra request.
    func info(roomId: String, withTitle: Bool) async throws -> SpaceInfo
    func details(roomId: String, from: Date) async throws -> [String: MessageDetails]
    /// Returns the id that removes the reaction.
    func react(with name: String, to message: Message, by person: Person) async throws -> String
    func removeReaction(_ id: String, from message: Message, by person: Person) async throws
    func acknowledge(_ message: Message, by person: Person) async throws
    func image(_ picture: EncryptedImage) async throws -> Data
    func editMessage(id: String, roomId: String, text: String) async throws -> Message
    func deleteMessage(id: String, roomId: String) async throws
    func listMeetings() async throws -> [Meeting]
    func createMeeting(_ plan: MeetingPlan) async throws -> Meeting
    func updateMeeting(_ meeting: Meeting) async throws -> Meeting
    func deleteMeeting(id: String) async throws
    func startCall(space: Space, video: Bool) async throws -> CallSession
    func joinMeeting(_ meeting: Meeting, video: Bool) async throws -> CallSession
    func joinMeeting(number: String, password: String) async throws -> CallSession
    func events() -> AsyncStream<WebexEvent>
}

struct CachedAccount: Codable {
    let user: Person
    let fingerprint: Data

    init(user: Person, token: String) {
        self.user = user
        fingerprint = Data(SHA256.hash(data: Data(token.utf8)))
    }

    static func load(from file: URL, token: String) -> Person? {
        guard let data = try? Data(contentsOf: file),
              let account = try? JSONDecoder().decode(Self.self, from: data),
              SHA256.hash(data: Data(token.utf8)) == account.fingerprint else { return nil }
        return account.user
    }
}

extension URLError {
    var isOffline: Bool {
        [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
         .cannotConnectToHost, .dnsLookupFailed].contains(code)
    }
}

public enum KeychainToken {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            // Keep legacy service name so existing Keychain credentials stay valid across the rename.
            kSecAttrService as String: "com.schneidermayer.webex-lite",
            kSecAttrAccount as String: "access-token",
        ]
    }

    public static func load() -> String? {
        var attrs = query
        attrs[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(attrs as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func save(_ token: String) -> Bool {
        let data = Data(token.utf8)
        let change = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, change as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var attrs = query
        attrs[kSecValueData as String] = data
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    public static func delete() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
