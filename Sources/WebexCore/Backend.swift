import Foundation
import Security

public protocol WebexBackend: Sendable {
    func me() async throws -> Person
    func listTeams() async throws -> [Team]
    func listSpaces() async throws -> [Space]
    func createTeam(name: String) async throws -> Team
    func createSpace(title: String, kind: SpaceKind, teamId: String?, inviteEmail: String?) async throws -> Space
    func listMessages(roomId: String, max: Int) async throws -> [Message]
    func sendMessage(roomId: String, text: String, parentId: String?) async throws -> Message
    func editMessage(id: String, roomId: String, text: String) async throws -> Message
    func deleteMessage(id: String, roomId: String) async throws
    func listMeetings() async throws -> [Meeting]
    func createMeeting(title: String, start: Date, durationMinutes: Int) async throws -> Meeting
    func deleteMeeting(id: String) async throws
    func startCall(space: Space, video: Bool) async throws -> CallSession
    func joinMeeting(_ meeting: Meeting, video: Bool) async throws -> CallSession
    func endCall(_ session: CallSession) async
    func events() -> AsyncStream<WebexEvent>
}

public enum KeychainToken {
    private static let service = "com.schneidermayer.webex-lite"
    private static let account = "access-token"

    public static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func save(_ token: String) -> Bool {
        delete()
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(token.utf8),
        ]
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    public static func delete() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
