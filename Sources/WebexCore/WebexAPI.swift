import Foundation

public final class WebexAPI: WebexBackend {
    private static let baseURL = URL(string: "https://webexapis.com/v1")!

    let token: String
    let cacheKey: String
    private let session: URLSession
    let services: WebexServices
    let calls: LocusClient

    convenience init(login: WebexSession) {
        let tokens = SessionTokens(login)
        self.init(token: login.access, cacheKey: login.id.uuidString, session: .uncached) { try await tokens.access() }
    }

    public convenience init(token: String, session: URLSession = .uncached) {
        self.init(token: token, cacheKey: token, session: session) { token }
    }

    init(token: String, cacheKey: String, session: URLSession,
         access: @escaping @Sendable () async throws -> String) {
        self.token = token
        self.cacheKey = cacheKey
        self.session = session
        services = WebexServices(session: session, access: access)
        calls = LocusClient(services: services)
    }

    private func authorized(_ request: URLRequest) async throws -> URLRequest {
        var request = request
        request.setValue("Bearer \(try await services.access())", forHTTPHeaderField: "Authorization")
        return request
    }

    public func me() async throws -> Person {
        let user: PersonDTO = try await request("GET", path: "people/me")
        return user.model
    }

    public func people(matching query: String) async throws -> [Person] {
        let field = query.isEmail ? "email" : "displayName"
        let page: ItemsDTO<PersonDTO> = try await request("GET", path: "people", query: [field: query, "max": "20"])
        return page.items.map(\.model)
    }

    public func people(ids: [String]) async throws -> [Person] {
        var people: [Person] = []
        for start in stride(from: 0, to: ids.count, by: 85) {
            let batch = ids[start..<min(start + 85, ids.count)].joined(separator: ",")
            let page: ItemsDTO<PersonDTO> = try await request("GET", path: "people", query: ["id": batch])
            people += page.items.map(\.model)
        }
        return people
    }

    public func listTeams() async throws -> [Team] {
        try await list(Team.self, path: "teams")
    }

    public func listSpaces() async throws -> [Space] {
        try await list(RoomDTO.self, path: "rooms", query: ["sortBy": "lastactivity"]).map(\.model)
    }

    public func publicSpaces() async throws -> [Space] {
        try await list(RoomDTO.self, path: "rooms", query: ["orgPublicSpaces": "true"]).map(\.model)
    }

    public func space(id: String) async throws -> Space {
        let room: RoomDTO = try await request("GET", path: "rooms/\(id)")
        return room.model
    }

    public func createTeam(name: String) async throws -> Team {
        try await request("POST", path: "teams", body: ["name": name])
    }

    public func createSpace(title: String, teamId: String?, publicDescription: String? = nil) async throws -> Space {
        var body: [String: Any] = ["title": title]
        body["teamId"] = teamId
        if let publicDescription {
            body["isPublic"] = true
            body["description"] = publicDescription
        }
        let room: RoomDTO = try await request("POST", path: "rooms", body: body)
        return room.model
    }

    public func updateSpace(id: String, title: String, makePrivate: Bool) async throws -> Space {
        var body: [String: Any] = ["title": title]
        if makePrivate { body["isPublic"] = false }
        let dto: RoomDTO = try await request("PUT", path: "rooms/\(id)", body: body)
        return dto.model
    }

    public func members(roomId: String) async throws -> [Person] {
        try await list(Membership.self, path: "memberships", query: ["roomId": roomId]).map(\.person)
    }

    public func invite(email: String, roomId: String) async throws -> Person {
        let member: Membership = try await request("POST", path: "memberships", body: [
            "roomId": roomId, "personEmail": email,
        ])
        return member.person
    }

    public func remove(_ member: Person, roomId: String) async throws {
        guard let id = member.membershipId else { throw WebexError.invalidInput("Refresh the people in this space.") }
        try await send(makeRequest("DELETE", path: "memberships/\(id)"))
    }

    public func message(id: String, roomId: String) async throws -> Message {
        let dto: MessageDTO = try await request("GET", path: "messages/\(id)")
        guard dto.roomId == roomId else { throw WebexError.invalidInput("Message belongs to a different space.") }
        return dto.model
    }

    public func listMessages(roomId: String, before: String? = nil, max: Int = 50) async throws -> [Message] {
        var query = ["roomId": roomId, "max": String(max)]
        query["beforeMessage"] = before
        let page: ItemsDTO<MessageDTO> = try await request("GET", path: "messages", query: query)
        return page.items.map(\.model).sorted { $0.created < $1.created }
    }

    public func sendMessage(to recipient: Recipient, text: String, parentId: String?, file: URL? = nil) async throws -> Message {
        var body = text.isEmpty ? [:] : ["markdown": text]
        switch recipient {
        case .space(let id): body["roomId"] = id
        case .email(let email): body["toPersonEmail"] = email
        }
        body["parentId"] = parentId
        if let file {
            let upload = Upload()
            defer { try? FileManager.default.removeItem(at: upload.body) }
            try upload.write(file, fields: body)
            var request = try makeRequest("POST", path: "messages")
            request.setValue("multipart/form-data; boundary=\(upload.boundary)", forHTTPHeaderField: "Content-Type")
            let (data, response) = try await session.upload(for: authorized(request), fromFile: upload.body)
            _ = try checked(response, data: data)
            return try JSONDecoder().decode(MessageDTO.self, from: data).model
        }
        let dto: MessageDTO = try await request("POST", path: "messages", body: body)
        return dto.model
    }

    private func attachment(_ url: URL, method: String) async throws -> URLRequest {
        guard url.scheme == "https", url.host == Self.baseURL.host, url.port == nil,
              url.path.hasPrefix("/v1/contents/") else {
            throw WebexError.invalidInput("Invalid Webex attachment address.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        return try await authorized(request)
    }

    private func sharedFile(_ http: HTTPURLResponse) -> SharedFile {
        let name = http.suggestedFilename ?? "Attachment"
        // Foundation reads raw UTF-8 file names as Latin-1.
        let repaired = name.data(using: .isoLatin1).flatMap { String(data: $0, encoding: .utf8) }
        let size = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init)
        return SharedFile(name: repaired ?? name, size: size, preview: nil, mimeType: http.mimeType)
    }

    public func attachmentInfo(_ url: URL) async throws -> SharedFile {
        let (data, response) = try await session.data(for: attachment(url, method: "HEAD"))
        return sharedFile(try checked(response, data: data))
    }

    /// Streams to disk, so large files never sit in memory.
    public func download(_ url: URL) async throws -> Download {
        let (file, response) = try await session.download(for: attachment(url, method: "GET"))
        do {
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                // The file holds the error reply.
                _ = try checked(response, data: (try? Data(contentsOf: file)) ?? Data())
                throw URLError(.badServerResponse)
            }
            return Download(name: sharedFile(http).name, file: file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    public func editMessage(id: String, roomId: String, text: String) async throws -> Message {
        let dto: MessageDTO = try await request("PUT", path: "messages/\(id)", body: [
            "roomId": roomId,
            "markdown": text,
        ])
        return dto.model
    }

    public func deleteMessage(id: String, roomId: String) async throws {
        try await send(makeRequest("DELETE", path: "messages/\(id)"))
    }

    public func listMeetings() async throws -> [Meeting] {
        let today = Calendar.current.startOfDay(for: .now)
        let query = [
            "meetingType": "scheduledMeeting",
            "from": today.ISO8601Format(),
            "to": today.addingTimeInterval(30 * 86400).ISO8601Format(),
        ]
        return try await list(MeetingDTO.self, path: "meetings", query: query).map(\.model).sorted { $0.start < $1.start }
    }

    public func createMeeting(_ plan: MeetingPlan) async throws -> Meeting {
        var body: [String: Any] = [
            "title": plan.title, "start": plan.start.ISO8601Format(), "end": plan.end.ISO8601Format(),
        ]
        body["roomId"] = plan.roomId
        if !plan.invitees.isEmpty { body["invitees"] = plan.invitees.map { ["email": $0] } }
        let dto: MeetingDTO = try await request("POST", path: "meetings", body: body)
        var meeting = dto.model
        meeting.roomId = plan.roomId
        return meeting
    }

    public func updateMeeting(_ meeting: Meeting) async throws -> Meeting {
        let dto: MeetingDTO = try await request("PATCH", path: "meetings/\(meeting.id)", body: [
            "title": meeting.title, "start": meeting.start.ISO8601Format(), "end": meeting.end.ISO8601Format(),
        ])
        var updated = dto.model
        updated.roomId = dto.roomId ?? meeting.roomId
        return updated
    }

    public func deleteMeeting(id: String) async throws {
        try await send(makeRequest("DELETE", path: "meetings/\(id)"))
    }

    public func startCall(space: Space, video: Bool) async throws -> CallSession {
        var target = CallTarget.space(space.id)
        if space.kind == .direct {
            async let people = members(roomId: space.id)
            let user = try await me()
            guard let peer = try await people.first(where: { $0.id != user.id }), !peer.email.isEmpty else {
                throw WebexError.invalidInput("There’s nobody else to call in this space.")
            }
            target = .person(peer.email)
        }
        return CallSession(title: space.title, spaceId: space.id, kind: video ? .video : .audio,
                           transport: .native(target), isVideoOn: video)
    }

    public func joinMeeting(_ meeting: Meeting, video: Bool) async throws -> CallSession {
        let transport: CallTransport
        if let address = meeting.sipAddress, !address.isEmpty {
            transport = .native(.meeting(address: address, page: try? await joinURL(for: meeting)))
        } else {
            transport = .web(try await joinURL(for: meeting))
        }
        return CallSession(title: meeting.title, spaceId: meeting.roomId, meetingId: meeting.id,
                           kind: .meeting, transport: transport, isVideoOn: video)
    }

    public func joinMeeting(number: String, password: String) async throws -> CallSession {
        var fields = ["meetingNumber": number]
        if !password.isEmpty { fields["password"] = password }
        let url = try await joinURL(fields)
        return CallSession(title: "Webex meeting", kind: .meeting, transport: .web(url), isVideoOn: true)
    }

    private func joinURL(for meeting: Meeting) async throws -> URL {
        if let link = meeting.webLink, link.isWebexMeeting { return link }
        return try await joinURL(["meetingId": meeting.id])
    }

    private func joinURL(_ fields: [String: String]) async throws -> URL {
        struct Links: Decodable { let startLink, joinLink: URL? }
        var body: [String: Any] = fields
        body["joinDirectly"] = false
        let links: Links = try await request("POST", path: "meetings/join", body: body)
        guard let url = links.startLink ?? links.joinLink, url.isWebexMeeting else {
            throw WebexError.invalidInput("This meeting has no valid Webex join link.")
        }
        return url
    }

    public func events() -> AsyncStream<WebexEvent> {
        let services = services
        let mercury = MercuryClient(services: services, session: session, calls: calls)
        return AsyncStream { continuation in
            let task = Task {
                while !Task.isCancelled {
                    do { try await mercury.run { continuation.yield($0) } } catch {
                        continuation.yield(.connection(.polling))
                        await services.forgetDevice()
                        do { try await Task.sleep(for: .seconds(15)) } catch { break }
                        continuation.yield(.refresh)
                    }
                }
                continuation.finish()
            }
            let polling = Task { [calls] in await calls.poll() }
            continuation.onTermination = { _ in
                task.cancel()
                polling.cancel()
            }
        }
    }

    public func makeRequest(
        _ method: String,
        path: String,
        query: [String: String] = [:],
        body: [String: Any]? = nil
    ) throws -> URLRequest {
        var comps = URLComponents(url: Self.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty {
            comps?.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
            if let encoded = comps?.percentEncodedQuery, encoded.contains("+") {
                comps?.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
            }
        }
        guard let url = comps?.url else { throw WebexError.invalidInput("Invalid URL path: \(path)") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue(method == "PATCH" ? "application/json-patch+json" : "application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    private func request<T: Decodable>(
        _ method: String,
        path: String,
        query: [String: String] = [:],
        body: [String: Any]? = nil
    ) async throws -> T {
        let (data, _) = try await send(makeRequest(method, path: path, query: query, body: body))
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func list<Item: Decodable>(
        _ type: Item.Type, path: String, query: [String: String] = [:]
    ) async throws -> [Item] {
        var query = query
        query["max"] = "100"
        var request = try makeRequest("GET", path: path, query: query)
        var items: [Item] = []
        var visited = Set<URL>()
        while let url = request.url, visited.insert(url).inserted {
            let (data, response) = try await send(request)
            items += try JSONDecoder().decode(ItemsDTO<Item>.self, from: data).items
            guard let links = response.value(forHTTPHeaderField: "Link"),
                  let next = links.firstMatch(of: /<([^>]+)>;\s*rel="next"/),
                  let link = URL(string: String(next.1)),
                  link.scheme == url.scheme, link.host == url.host, link.port == url.port, link.path == url.path
            else { break }
            request.url = link
        }
        return items
    }

    @discardableResult
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: authorized(request))
        return (data, try checked(response, data: data))
    }

    private func checked(_ response: URLResponse, data: Data) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 401 { throw WebexError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            struct Failure: Decodable { let message: String }
            let reason = (try? JSONDecoder().decode(Failure.self, from: data))?.message
            throw WebexError.httpStatus(http.statusCode, reason ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return http
    }
}

extension URLSession {
    /// Keeps no cookies and no copies of replies.
    public static var uncached: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }
}

private struct ItemsDTO<T: Decodable>: Decodable { let items: [T] }

private struct PersonDTO: Decodable {
    let id: String
    let displayName: String?
    let emails: [String]?
    let status: String?
    let avatar: String?

    var model: Person {
        Person(
            id: id,
            displayName: displayName ?? emails?.first ?? "Unknown",
            email: emails?.first ?? "",
            status: PresenceStatus(webex: status),
            avatar: avatar.flatMap(URL.init(string:))
        )
    }
}

private struct Membership: Decodable {
    let id: String?
    let isModerator: Bool?
    let personId: String
    let personEmail: String?
    let personDisplayName: String?

    var person: Person {
        var member = Person(id: personId, displayName: personDisplayName ?? personEmail ?? "Webex user",
                            email: personEmail ?? "")
        member.membershipId = id
        member.isModerator = isModerator
        return member
    }
}

private struct RoomDTO: Decodable {
    let id: String
    let title: String?
    let type: String?
    let teamId: String?
    let lastActivity: String?
    let created: String?
    let isLocked: Bool?
    let isPublic: Bool?
    let isReadOnly: Bool?
    let isAnnouncementOnly: Bool?
    let description: String?

    var model: Space {
        let kind: SpaceKind = if type == "direct" { .direct }
            else if teamId != nil { .channel }
            else { .group }
        return Space(
            id: id,
            title: title ?? "Untitled",
            kind: kind,
            teamId: teamId,
            lastActivity: WebexDate.parse(lastActivity ?? created) ?? .distantPast,
            isLocked: isLocked ?? false,
            isReadOnly: isReadOnly ?? false,
            isAnnouncementOnly: isAnnouncementOnly ?? false,
            publicDescription: isPublic == true ? description ?? "" : nil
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
    let files: [URL]?
    let created: String?
    let updated: String?
    let mentionedPeople: [String]?
    let mentionedGroups: [String]?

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
            text: markdown ?? text ?? "",
            files: files ?? [],
            created: WebexDate.parse(created) ?? .now,
            updated: WebexDate.parse(updated),
            mentioned: (mentionedPeople ?? []) + (mentionedGroups ?? [])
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
    let roomId: String?
    let state: String?

    var model: Meeting {
        let status: MeetingState = switch state {
        case "lobby", "inProgress": .inProgress
        case "ended", "expired", "missed": .ended
        default: .scheduled
        }
        return Meeting(
            id: id,
            title: title ?? "Webex Meeting",
            start: WebexDate.parse(start) ?? .now,
            end: WebexDate.parse(end) ?? .now.addingTimeInterval(1800),
            hostName: hostDisplayName ?? "Host",
            webLink: webLink.flatMap(URL.init(string:)),
            sipAddress: sipAddress,
            meetingNumber: meetingNumber,
            roomId: roomId,
            state: status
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
