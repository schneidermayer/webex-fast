import Foundation

public extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    var isEmail: Bool {
        let parts = split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && !$0.contains(where: \.isWhitespace) }
    }

    var initials: String {
        String(split(separator: " ").prefix(2).compactMap(\.first)).uppercased()
    }

    var meetingDigits: String? {
        let digits = filter { !$0.isWhitespace && $0 != "-" }
        return !digits.isEmpty && digits.allSatisfy(\.isNumber) ? digits : nil
    }
}

extension Date {
    /// The cache rounds dates slightly, so equal server dates can differ after a restart.
    func isAfter(_ other: Date) -> Bool { timeIntervalSince(other) > 0.001 }
}

public extension Set {
    @discardableResult
    mutating func toggle(_ element: Element) -> Bool {
        if insert(element).inserted { return true }
        remove(element)
        return false
    }
}

public enum PresenceStatus: String, Sendable, Codable {
    case active, busy, away, offline, doNotDisturb, call, meeting, presenting, outOfOffice, unknown

    init(webex status: String?) {
        self = switch status {
        case "DoNotDisturb", "dnd", "quiet": .doNotDisturb
        case "OutOfOffice", "ooo": .outOfOffice
        case "inactive": .away
        case "calendarItem": .busy
        default: status.flatMap(Self.init(rawValue:)) ?? .unknown
        }
    }
}

public struct Person: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public var displayName: String
    public var email: String
    public var status: PresenceStatus
    public var avatar: URL?
    public var membershipId: String?
    public var isModerator: Bool?

    public init(id: String, displayName: String, email: String, status: PresenceStatus = .unknown, avatar: URL? = nil) {
        self.id = id
        self.displayName = displayName
        self.email = email
        self.status = status
        self.avatar = avatar?.scheme == "https" ? avatar : nil
    }
}

public struct Team: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public enum SpaceKind: String, Sendable {
    case direct, group, channel
}

public struct Space: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var kind: SpaceKind
    public var teamId: String?
    public var lastActivity: Date
    public var unreadCount: Int
    public var isLocked: Bool
    public var isReadOnly: Bool
    public var isAnnouncementOnly: Bool
    public var publicDescription: String?
    /// Webex returns this for direct messages whose other person left.
    static let untitled = "Empty Title"
    public var isPublic: Bool { publicDescription != nil }
    public var members: [Person]

    public init(
        id: String,
        title: String,
        kind: SpaceKind,
        teamId: String? = nil,
        lastActivity: Date = .now,
        unreadCount: Int = 0,
        isLocked: Bool = false,
        isReadOnly: Bool = false,
        isAnnouncementOnly: Bool = false,
        publicDescription: String? = nil,
        members: [Person] = []
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.teamId = teamId
        self.lastActivity = lastActivity
        self.unreadCount = unreadCount
        self.isLocked = isLocked
        self.isReadOnly = isReadOnly
        self.isAnnouncementOnly = isAnnouncementOnly
        self.publicDescription = publicDescription
        self.members = members
    }

    public func isModerator(_ person: Person) -> Bool {
        members.contains { $0.id == person.id && $0.isModerator == true }
    }

    public func canPost(as person: Person) -> Bool {
        !isReadOnly && (!isAnnouncementOnly || isModerator(person))
    }

    public func peer(for person: Person) -> Person? {
        kind == .direct ? members.first { $0.id != person.id } : nil
    }
}

public struct Message: Identifiable, Hashable, Sendable {
    public let id: String
    public let roomId: String
    public let parentId: String?
    public let personId: String
    public var personName: String
    public var personEmail: String
    public var text: String
    public var files: [URL]
    public let created: Date
    public var updated: Date?
    /// Person IDs and groups (`all`) the API reports as mentioned. The cache doesn’t keep them.
    @Uncompared public var mentioned: [String] = []

    public var displayText: String {
        guard text.contains("<@") else { return text }
        return text.replacing(/<@(?:personId|personEmail):[^|>]+(?:\|([^>]+))?>/) { "@\($0.1 ?? "person")" }
            .replacingOccurrences(of: "<@all>", with: "@all")
    }

    public var quoteText: String {
        if !text.isEmpty { return displayText }
        return files.count > 1 ? "\(files.count) files" : "File"
    }

    /// Whether someone else mentions this person or everyone; cached and demo messages only have the text markup.
    public func mentions(_ person: Person) -> Bool {
        guard personId != person.id else { return false }
        let id = person.id.webexResourceId
        return mentioned.contains { $0 == "all" || $0.webexResourceId == id }
            || text.contains("<@") && (text.contains("<@all>") || text.contains("<@personId:\(person.id)")
                || text.contains("<@personId:\(id)") || !person.email.isEmpty && text.contains("<@personEmail:\(person.email)"))
    }

    /// Whether to reuse the previous message’s avatar and sender name.
    public func continues(_ previous: Message) -> Bool {
        personId == previous.personId && parentId == previous.parentId && updated == nil
            && (0..<300).contains(created.timeIntervalSince(previous.created))
            && Calendar.current.isDate(created, inSameDayAs: previous.created)
    }

    func quoting(as name: String) -> String {
        "> **\(name)**\n> " + quoteText.replacingOccurrences(of: "\n", with: "\n> ")
    }

    public init(
        id: String,
        roomId: String,
        parentId: String? = nil,
        personId: String,
        personName: String,
        personEmail: String,
        text: String,
        files: [URL] = [],
        created: Date = .now,
        updated: Date? = nil,
        mentioned: [String] = []
    ) {
        self.id = id
        self.roomId = roomId
        self.parentId = parentId
        self.personId = personId
        self.personName = personName
        self.personEmail = personEmail
        self.text = text
        self.files = files
        self.created = created
        self.updated = updated
        self.mentioned = mentioned
    }
}

/// Leaves a property out of equality, so cached and fetched values still match.
@propertyWrapper
public struct Uncompared<Value: Sendable>: Hashable, Sendable {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    public static func == (_: Self, _: Self) -> Bool { true }
    public func hash(into _: inout Hasher) {}
}

public struct MessageThread: Identifiable {
    public let root: Message
    public let replies: [Message]
    public var id: String { root.id }
    public var standalone: Message? { replies.isEmpty ? root : nil }

    public static func group(_ messages: [Message]) -> [Self] {
        let ids = Set(messages.map(\.id))
        let replies = Dictionary(grouping: messages, by: \.parentId)
        return messages.compactMap { message in
            if let parent = message.parentId, ids.contains(parent) { return nil }
            return Self(root: message, replies: replies[message.id] ?? [])
        }
    }
}

public struct MeetingPlan: Sendable {
    public let title: String
    public let start: Date
    public let end: Date
    public let roomId: String?
    public let invitees: [String]

    public init(title: String, start: Date, durationMinutes: Int, roomId: String? = nil, invitees: [String] = []) {
        self.title = title.trimmed
        self.start = start
        self.end = start.addingTimeInterval(Double(durationMinutes) * 60)
        self.roomId = roomId
        self.invitees = invitees
    }
}

public enum MeetingState: String, Sendable {
    case scheduled, inProgress, ended
}

public struct Meeting: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var hostName: String
    public var webLink: URL?
    public var sipAddress: String?
    public var meetingNumber: String?
    public var roomId: String?
    public var state: MeetingState

    public func hasEnded(at date: Date) -> Bool {
        state == .ended || end <= date
    }

    public func showQuickJoin(at date: Date) -> Bool {
        !hasEnded(at: date) && (state == .inProgress || start.timeIntervalSince(date) <= 600)
    }

    public init(
        id: String,
        title: String,
        start: Date,
        end: Date,
        hostName: String,
        webLink: URL? = nil,
        sipAddress: String? = nil,
        meetingNumber: String? = nil,
        roomId: String? = nil,
        state: MeetingState = .scheduled
    ) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.hostName = hostName
        self.webLink = webLink
        self.sipAddress = sipAddress
        self.meetingNumber = meetingNumber
        self.roomId = roomId
        self.state = state
    }
}

public extension URL {
    var isWebexMeeting: Bool {
        guard scheme == "https", user == nil, password == nil, port == nil || port == 443,
              let host = host?.lowercased() else { return false }
        return host == "webex.com" || host.hasSuffix(".webex.com")
    }
}

public enum CallKind: String, Sendable, Codable {
    case audio, video, meeting
}

public struct RecentCall: Identifiable, Codable, Sendable {
    public enum Direction: String, Codable, Sendable {
        case incoming, outgoing, declined, missed
    }

    public let id: String
    public let title: String
    public let kind: CallKind
    public let spaceId: String?
    public let meetingId: String?
    public let date: Date
    public let direction: Direction
    public let duration: TimeInterval

    init(_ call: CallSession, as outcome: Direction?) {
        id = call.id
        title = call.title
        kind = call.kind
        spaceId = call.spaceId
        meetingId = call.meetingId
        date = call.startedAt
        direction = outcome ?? (call.incoming ? .incoming : .outgoing)
        duration = outcome == nil ? call.connectedAt.map { max(0, -$0.timeIntervalSinceNow) } ?? 0 : 0
    }
}

public struct CallParticipant: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var isSelf: Bool
    public var isMuted: Bool
    public var isVideoOn: Bool
    public var isSpeaking: Bool
    public var isScreenSharing: Bool
    public var isHandRaised: Bool

    public init(
        id: String,
        name: String,
        isSelf: Bool = false,
        isMuted: Bool = false,
        isVideoOn: Bool = false,
        isSpeaking: Bool = false,
        isScreenSharing: Bool = false,
        isHandRaised: Bool = false
    ) {
        self.id = id
        self.name = name
        self.isSelf = isSelf
        self.isMuted = isMuted
        self.isVideoOn = isVideoOn
        self.isSpeaking = isSpeaking
        self.isScreenSharing = isScreenSharing
        self.isHandRaised = isHandRaised
    }
}

public enum CallTransport: Equatable, Sendable {
    case demo
    /// Signalling in the app, media in a local page.
    case native(CallTarget)
    /// Webex’s own meeting page.
    case web(URL)
}

public enum CallPhase: Equatable, Sendable {
    case connecting, calling, ringing, lobby, connected, reconnecting
    case ended(String)
    case failed(String)

    public var isOver: Bool {
        switch self {
        case .ended, .failed: true
        default: false
        }
    }

    public var label: String {
        switch self {
        case .connecting: "Connecting…"
        case .calling: "Calling…"
        case .ringing: "Ringing…"
        case .lobby: "Waiting in the lobby…"
        case .connected: "Connected"
        case .reconnecting: "Reconnecting…"
        case .ended(let reason), .failed(let reason): reason
        }
    }
}

public struct CallSession: Identifiable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var spaceId: String?
    public var meetingId: String?
    public var kind: CallKind
    public var transport: CallTransport
    public var phase: CallPhase
    public var startedAt: Date
    public var connectedAt: Date?
    public var incoming = false
    public var caller: String?
    var isDirect = false
    /// A problem worth showing that doesn’t end the call.
    public var notice: String?
    public var participants: [CallParticipant]
    private var selfIndex: Int? { participants.firstIndex(where: \.isSelf) }
    public var isMuted: Bool {
        didSet { if let selfIndex { participants[selfIndex].isMuted = isMuted } }
    }
    public var isVideoOn: Bool {
        didSet { if let selfIndex { participants[selfIndex].isVideoOn = isVideoOn } }
    }
    public var isScreenSharing: Bool {
        didSet { if let selfIndex { participants[selfIndex].isScreenSharing = isScreenSharing } }
    }
    public var isHandRaised: Bool

    public init(
        id: String = UUID().uuidString,
        title: String,
        spaceId: String? = nil,
        meetingId: String? = nil,
        kind: CallKind,
        transport: CallTransport = .demo,
        startedAt: Date = .now,
        participants: [CallParticipant] = [],
        isMuted: Bool = false,
        isVideoOn: Bool = false,
        isScreenSharing: Bool = false,
        isHandRaised: Bool = false
    ) {
        self.id = id
        self.title = title
        self.spaceId = spaceId
        self.meetingId = meetingId
        self.kind = kind
        self.transport = transport
        self.startedAt = startedAt
        if case .native = transport {
            phase = .connecting
        } else {
            phase = .connected
            connectedAt = startedAt
        }
        self.participants = participants
        self.isMuted = isMuted
        self.isVideoOn = isVideoOn
        self.isScreenSharing = isScreenSharing
        self.isHandRaised = isHandRaised
    }
}

public enum ConnectionStatus: String, Sendable {
    case demo = "Demo"
    case connecting = "Connecting…"
    case connected = "Connected"
    case reconnecting = "Reconnecting…"
    case polling = "Connected via polling"
    case offline = "Offline"
    case signIn = "Sign in again"
}

public enum WebexEvent: Sendable {
    case messageReceived(Message)
    case activity(room: String, message: String? = nil, deleted: String? = nil)
    /// Reactions or files of messages in the space changed.
    case details(room: String)
    case edited(room: String, message: String)
    case typing(room: String, person: String, active: Bool)
    case seen(room: String, person: String, date: Date)
    case refresh
    case incomingCall(CallSession)
    case connection(ConnectionStatus)
}

public enum WebexError: LocalizedError, Sendable {
    case unauthorized
    case httpStatus(Int, String)
    case invalidInput(String)
    case sqlite(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "Webex token rejected (401). Check your access token."
        case .httpStatus(let code, let body): "Webex API error \(code): \(body)"
        case .invalidInput(let msg): msg
        case .sqlite(let msg): "Cache error: \(msg)"
        }
    }
}
