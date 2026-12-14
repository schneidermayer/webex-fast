import Foundation

public final class WebexAPI: WebexBackend {
    public static let defaultBaseURL = URL(string: "https://webexapis.com/v1")!

    private let token: String
    private let baseURL: URL
    private let session: URLSession

    public init(token: String, baseURL: URL = defaultBaseURL, session: URLSession = .shared) {
        self.token = token
        self.baseURL = baseURL
        self.session = session
    }

    public func me() async throws -> Person {
        let data = try await send("GET", path: "people/me")
        return try Self.decodePerson(data)
    }

    public func listTeams() async throws -> [Team] {
        let res: ItemsDTO<Team> = try await request("GET", path: "teams", query: ["max": "100"])
        return res.items
    }

    public func listSpaces() async throws -> [Space] {
        let data = try await send("GET", path: "rooms", query: ["sortBy": "lastactivity", "max": "100"])
        return try Self.decodeRooms(data)
    }

    public func createTeam(name: String) async throws -> Team {
        try await request("POST", path: "teams", body: ["name": name])
    }

    public func createSpace(title: String, kind: SpaceKind, teamId: String?, inviteEmail: String?) async throws -> Space {
        if kind == .direct, let email = inviteEmail, !email.isEmpty {
            let msg: MessageDTO = try await request("POST", path: "messages", body: [
                "toPersonEmail": email,
                "text": "Started conversation",
            ])
            let room: RoomDTO = try await request("GET", path: "rooms/\(msg.roomId)")
            return room.model
        }
        var payload: [String: String] = ["title": title]
        if let teamId, kind == .channel { payload["teamId"] = teamId }
        let room: RoomDTO = try await request("POST", path: "rooms", body: payload)
        if let email = inviteEmail, !email.isEmpty {
            try await send("POST", path: "memberships", body: [
                "roomId": room.id,
                "personEmail": email,
            ])
        }
        return room.model
    }

    public func listMessages(roomId: String, max: Int = 50) async throws -> [Message] {
        let data = try await send("GET", path: "messages", query: ["roomId": roomId, "max": String(max)])
        return try Self.decodeMessages(data).sorted { $0.created < $1.created }
    }

    public func sendMessage(roomId: String, text: String, parentId: String?) async throws -> Message {
        var body: [String: String] = ["roomId": roomId, "markdown": text]
        if let parentId { body["parentId"] = parentId }
        let dto: MessageDTO = try await request("POST", path: "messages", body: body)
        return dto.model
    }

    public func editMessage(id: String, roomId: String, text: String) async throws -> Message {
        let dto: MessageDTO = try await request("PUT", path: "messages/\(id)", body: [
            "roomId": roomId,
            "markdown": text,
        ])
        return dto.model
    }

    public func deleteMessage(id: String, roomId: String) async throws {
        try await send("DELETE", path: "messages/\(id)")
    }

    public func listMeetings() async throws -> [Meeting] {
        let data = try await send("GET", path: "meetings", query: ["max": "50"])
        return try Self.decodeMeetings(data).sorted { $0.start < $1.start }
    }

    public func createMeeting(title: String, start: Date, durationMinutes: Int) async throws -> Meeting {
        let end = start.addingTimeInterval(TimeInterval(durationMinutes * 60))
        let dto: MeetingDTO = try await request("POST", path: "meetings", body: [
            "title": title,
            "start": start.ISO8601Format(),
            "end": end.ISO8601Format(),
        ])
        return dto.model
    }

    public func deleteMeeting(id: String) async throws {
        try await send("DELETE", path: "meetings/\(id)")
    }

    public func startCall(space: Space, video: Bool) async throws -> CallSession {
        let meeting = try await createMeeting(title: space.title, start: .now, durationMinutes: 60)
        var call = try await joinMeeting(meeting, video: video)
        call.title = space.title
        call.spaceId = space.id
        call.kind = video ? .video : .audio
        return call
    }

    public func joinMeeting(_ meeting: Meeting, video: Bool) async throws -> CallSession {
        CallSession(
            title: meeting.title,
            meetingId: meeting.id,
            kind: .meeting,
            webLink: meeting.webLink,
            participants: [CallParticipant(id: "self", name: "You", isSelf: true, isVideoOn: video)],
            isVideoOn: video
        )
    }

    public func events() -> AsyncStream<WebexEvent> {
        let mercury = MercuryClient(token: token, session: session)
        return AsyncStream { continuation in
            let task = Task {
                do {
                    try await mercury.run { event in
                        continuation.yield(event)
                    }
                } catch {
                    continuation.yield(.disconnected("Mercury unavailable — polling"))
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(15)) } catch { break }
                        if let spaces = try? await self.listSpaces() {
                            for space in spaces { continuation.yield(.spaceUpdated(space)) }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - HTTP

    public func makeRequest(
        _ method: String,
        path: String,
        query: [String: String] = [:],
        body: [String: String]? = nil
    ) throws -> URLRequest {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty {
            comps?.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps?.url else { throw WebexError.invalidInput("Invalid URL path: \(path)") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    private func request<T: Decodable>(
        _ method: String,
        path: String,
        query: [String: String] = [:],
        body: [String: String]? = nil
    ) async throws -> T {
        let data = try await send(method, path: path, query: query, body: body)
        return try JSONDecoder().decode(T.self, from: data)
    }

    @discardableResult
    private func send(
        _ method: String,
        path: String,
        query: [String: String] = [:],
        body: [String: String]? = nil
    ) async throws -> Data {
        let req = try makeRequest(method, path: path, query: query, body: body)
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw WebexError.unauthorized }
        guard (200..<300).contains(code) else {
            throw WebexError.httpStatus(code, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    // MARK: - Decoding

    public static func decodePerson(_ data: Data) throws -> Person {
        try JSONDecoder().decode(PersonDTO.self, from: data).model
    }

    public static func decodeRooms(_ data: Data) throws -> [Space] {
        try JSONDecoder().decode(ItemsDTO<RoomDTO>.self, from: data).items.map(\.model)
    }

    public static func decodeMessages(_ data: Data) throws -> [Message] {
        try JSONDecoder().decode(ItemsDTO<MessageDTO>.self, from: data).items.map(\.model)
    }

    public static func decodeMeetings(_ data: Data) throws -> [Meeting] {
        try JSONDecoder().decode(ItemsDTO<MeetingDTO>.self, from: data).items.map(\.model)
    }
}

// MARK: - DTOs & ISO-8601

private struct ItemsDTO<T: Decodable>: Decodable { let items: [T] }

private struct PersonDTO: Decodable {
    let id: String
    let displayName: String?
    let emails: [String]?
    let status: String?

    var model: Person {
        Person(
            id: id,
            displayName: displayName ?? emails?.first ?? "Unknown",
            email: emails?.first ?? "",
            status: PresenceStatus(rawValue: status ?? "active") ?? .active
        )
    }
}

private struct RoomDTO: Decodable {
    let id: String
    let title: String?
    let type: String?
    let teamId: String?
    let lastActivity: String?
    let isLocked: Bool?

    var model: Space {
        let kind: SpaceKind = if type == "direct" { .direct }
            else if teamId != nil { .channel }
            else { .group }
        return Space(
            id: id,
            title: title ?? "Untitled",
            kind: kind,
            teamId: teamId,
            lastActivity: WebexDate.parse(lastActivity) ?? .now,
            isLocked: isLocked ?? false
        )
    }
}

private struct MessageDTO: Decodable {
    let id: String
    let roomId: String
    let parentId: String?
    let personId: String?
    let personEmail: String?
    let text: String?
    let markdown: String?
    let created: String?
    let updated: String?

    var model: Message {
        let email = personEmail ?? ""
        let name = email.split(separator: "@").first.map(String.init) ?? "Webex User"
        return Message(
            id: id,
            roomId: roomId,
            parentId: parentId,
            personId: personId ?? email,
            personName: name,
            personEmail: email,
            text: text ?? markdown ?? "",
            created: WebexDate.parse(created) ?? .now,
            updated: WebexDate.parse(updated)
        )
    }
}

private struct MeetingDTO: Decodable {
    let id: String
    let title: String?
    let start: String?
    let end: String?
    let hostDisplayName: String?
    let webLink: String?
    let sipAddress: String?
    let meetingNumber: String?
    let state: String?

    var model: Meeting {
        Meeting(
            id: id,
            title: title ?? "Webex Meeting",
            start: WebexDate.parse(start) ?? .now,
            end: WebexDate.parse(end) ?? .now.addingTimeInterval(1800),
            hostName: hostDisplayName ?? "Host",
            webLink: webLink.flatMap(URL.init(string:)),
            sipAddress: sipAddress,
            meetingNumber: meetingNumber,
            state: state.flatMap(MeetingState.init(rawValue:)) ?? .scheduled
        )
    }
}

enum WebexDate {
    static func parse(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: raw.contains("."))
        return try? style.parse(raw)
    }
}
