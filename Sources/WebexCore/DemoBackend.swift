import Foundation

public actor DemoBackend: WebexBackend {
    private let currentUser: Person
    private let teammates: [Person]
    private var teams: [Team]
    private var spaces: [Space]
    private var messages: [String: [Message]]
    private var meetings: [Meeting]
    private var continuations: [UUID: AsyncStream<WebexEvent>.Continuation] = [:]

    public init() {
        let hannes = Person(id: "u-hannes", displayName: "Hannes Schneidermayer", email: "hannes@inndevs.com")
        let elena = Person(id: "u-elena", displayName: "Elena Novak", email: "elena@inndevs.com")
        let lukas = Person(id: "u-lukas", displayName: "Lukas Weber", email: "lukas@inndevs.com", status: .busy)
        let sara = Person(id: "u-sara", displayName: "Sara Lindqvist", email: "sara@inndevs.com")
        let marco = Person(id: "u-marco", displayName: "Marco Keller", email: "marco@inndevs.com", status: .away)

        self.currentUser = hannes
        self.teammates = [elena, lukas, sara, marco]

        let engTeam = Team(id: "t-eng", name: "Core Engineering")
        let prodTeam = Team(id: "t-prod", name: "Product & Ops")
        self.teams = [engTeam, prodTeam]

        let now = Date.now
        self.spaces = [
            Space(id: "dm-elena", title: "Elena Novak", kind: .direct, lastActivity: now.addingTimeInterval(-120), unreadCount: 1, members: [hannes, elena]),
            Space(id: "dm-lukas", title: "Lukas Weber", kind: .direct, lastActivity: now.addingTimeInterval(-1800), members: [hannes, lukas]),
            Space(id: "grp-launch", title: "v1 Launch Crew", kind: .group, lastActivity: now.addingTimeInterval(-420), unreadCount: 2, members: [hannes, elena, lukas, sara]),
            Space(id: "grp-design", title: "Audio & Video QA", kind: .group, lastActivity: now.addingTimeInterval(-3600), members: [hannes, sara, marco]),
            Space(id: "ch-general", title: "general", kind: .channel, teamId: engTeam.id, lastActivity: now.addingTimeInterval(-300), members: [hannes, elena, lukas, sara, marco]),
            Space(id: "ch-perf", title: "performance", kind: .channel, teamId: engTeam.id, lastActivity: now.addingTimeInterval(-900), unreadCount: 1, members: [hannes, elena, lukas]),
            Space(id: "ch-releases", title: "releases", kind: .channel, teamId: prodTeam.id, lastActivity: now.addingTimeInterval(-2400), members: [hannes, sara, marco]),
        ]

        func post(
            _ id: String, _ roomId: String, _ author: Person,
            _ secondsAgo: TimeInterval, _ text: String, parent: String? = nil
        ) -> Message {
            Message(
                id: id, roomId: roomId, parentId: parent,
                personId: author.id, personName: author.displayName, personEmail: author.email,
                text: text, created: now.addingTimeInterval(-secondsAgo)
            )
        }

        self.messages = Dictionary(grouping: [
            post("m-e1", "dm-elena", elena, 300, "Is video loopback ready for standup?"),
            post("m-e2", "dm-elena", hannes, 200, "Yes, WebKit loads when the call starts."),
            post("m-e3", "dm-elena", elena, 120, "Ping me when you want to test a video call."),
            post("m-l1", "dm-lukas", lukas, 1800, "SQLite FTS5 search works offline."),
            post("m-g1", "grp-launch", sara, 600, "Have we tested chats, threads and calls?"),
            post("m-g2", "grp-launch", lukas, 420, "Yes, all three passed locally."),
            post("m-d1", "grp-design", marco, 3600, "Use the mini call bar to read chats during a meeting."),
            post("m-c1", "ch-general", hannes, 300, "Welcome to webex-lite."),
            post("m-perf-1", "ch-perf", elena, 1200, "Can we measure the idle footprint?"),
            post("m-perf-2", "ch-perf", lukas, 900, "I’ll run the benchmark.", parent: "m-perf-1"),
            post("m-r1", "ch-releases", sara, 2400, "The release build is ready to test."),
        ], by: \.roomId)

        self.meetings = [
            Meeting(
                id: "mtg-standup",
                title: "Daily Engineering Standup",
                start: now.addingTimeInterval(-300),
                end: now.addingTimeInterval(1500),
                hostName: elena.displayName,
                sipAddress: "standup@inndevs.webex.com",
                meetingNumber: "2481 904 112",
                state: .inProgress
            ),
            Meeting(
                id: "mtg-arch",
                title: "WebRTC & Footprint Review",
                start: now.addingTimeInterval(3600),
                end: now.addingTimeInterval(7200),
                hostName: hannes.displayName,
                sipAddress: "arch@inndevs.webex.com",
                meetingNumber: "2481 904 205"
            ),
            Meeting(
                id: "mtg-demo",
                title: "Friday Demo & Ship",
                start: now.addingTimeInterval(86400),
                end: now.addingTimeInterval(90000),
                hostName: sara.displayName,
                sipAddress: "demo@inndevs.webex.com",
                meetingNumber: "2481 904 389"
            ),
        ]
    }

    public func me() async throws -> Person { currentUser }
    public func listTeams() async throws -> [Team] { teams }
    public func listSpaces() async throws -> [Space] { spaces.sorted { $0.lastActivity > $1.lastActivity } }
    public func listMeetings() async throws -> [Meeting] { meetings.sorted { $0.start < $1.start } }

    public func createTeam(name: String) async throws -> Team {
        let team = Team(id: "t-\(UUID().uuidString.prefix(8))", name: name)
        teams.append(team)
        return team
    }

    public func space(id: String) throws -> Space {
        guard let space = spaces.first(where: { $0.id == id }) else {
            throw WebexError.invalidInput("Space not found.")
        }
        return space
    }

    public func createSpace(title: String, teamId: String?) -> Space {
        let space = Space(id: UUID().uuidString, title: title, kind: teamId == nil ? .group : .channel,
                          teamId: teamId, members: [currentUser])
        spaces.insert(space, at: 0)
        return space
    }

    public func members(roomId: String) -> [Person] {
        spaces.first { $0.id == roomId }?.members ?? []
    }

    public func invite(email: String, roomId: String) throws -> Person {
        guard let index = spaces.firstIndex(where: { $0.id == roomId }) else {
            throw WebexError.invalidInput("Space not found.")
        }
        let person = contact(email)
        if !spaces[index].members.contains(where: { $0.id == person.id }) {
            spaces[index].members.append(person)
        }
        return person
    }

    private func contact(_ email: String) -> Person {
        teammates.first { $0.email.caseInsensitiveCompare(email) == .orderedSame }
            ?? Person(id: email.lowercased(), displayName: String(email.prefix { $0 != "@" }), email: email, status: .unknown)
    }

    private func directSpace(_ email: String) -> String {
        let person = contact(email)
        if let room = spaces.first(where: { $0.kind == .direct && $0.members.contains(person) }) {
            return room.id
        }
        let space = Space(id: UUID().uuidString, title: person.displayName, kind: .direct, members: [currentUser, person])
        spaces.insert(space, at: 0)
        return space.id
    }

    public func listMessages(roomId: String, before: String? = nil, max: Int = 50) -> [Message] {
        let history = messages[roomId] ?? []
        let end = history.firstIndex { $0.id == before } ?? history.endIndex
        return Array(history[..<end].suffix(max))
    }

    public func sendMessage(to recipient: Recipient, text: String, parentId: String?) -> Message {
        let roomId = switch recipient {
        case .space(let id): id
        case .email(let email): directSpace(email)
        }
        let msg = Message(
            id: "m-\(UUID().uuidString.prefix(8))",
            roomId: roomId,
            parentId: parentId,
            personId: currentUser.id,
            personName: currentUser.displayName,
            personEmail: currentUser.email,
            text: text
        )
        messages[roomId, default: []].append(msg)
        touchSpace(roomId)
        return msg
    }

    public func editMessage(id: String, roomId: String, text: String) async throws -> Message {
        guard let idx = messages[roomId]?.firstIndex(where: { $0.id == id }),
              var message = messages[roomId]?[idx]
        else { throw WebexError.invalidInput("Message not found") }
        message.text = text
        message.updated = .now
        messages[roomId]?[idx] = message
        return message
    }

    public func deleteMessage(id: String, roomId: String) async throws {
        messages[roomId]?.removeAll { $0.id == id }
    }

    public func createMeeting(title: String, start: Date, durationMinutes: Int) async throws -> Meeting {
        let meeting = Meeting(
            id: "mtg-\(UUID().uuidString.prefix(8))",
            title: title,
            start: start,
            end: start.addingTimeInterval(TimeInterval(durationMinutes * 60)),
            hostName: currentUser.displayName,
            sipAddress: "\(title.lowercased().filter(\.isLetter))@inndevs.webex.com",
            meetingNumber: "\(Int.random(in: 1000...9999)) \(Int.random(in: 100...999)) \(Int.random(in: 100...999))",
            state: start.timeIntervalSinceNow <= 300 ? .inProgress : .scheduled
        )
        meetings.append(meeting)
        emit(.meetingUpdated(meeting))
        return meeting
    }

    public func deleteMeeting(id: String) async throws {
        meetings.removeAll { $0.id == id }
    }

    public func startCall(space: Space, video: Bool) async throws -> CallSession {
        var participants = [CallParticipant(id: currentUser.id, name: currentUser.displayName, isSelf: true, isVideoOn: video)]
        let others = space.members.lazy.filter { $0.id != self.currentUser.id }
        for (i, person) in others.prefix(4).enumerated() {
            participants.append(CallParticipant(
                id: person.id,
                name: person.displayName,
                isMuted: i == 2,
                isVideoOn: video && i < 2,
                isSpeaking: i == 0
            ))
        }
        return CallSession(
            title: space.title,
            spaceId: space.id,
            kind: video ? .video : .audio,
            participants: participants,
            isVideoOn: video
        )
    }

    public func joinMeeting(_ meeting: Meeting, video: Bool) async throws -> CallSession {
        var participants = [CallParticipant(id: currentUser.id, name: currentUser.displayName, isSelf: true, isVideoOn: video)]
        for (i, person) in teammates.prefix(3).enumerated() {
            participants.append(CallParticipant(
                id: person.id,
                name: person.displayName,
                isMuted: i == 1,
                isVideoOn: i == 0,
                isSpeaking: i == 0
            ))
        }
        return CallSession(
            title: meeting.title,
            meetingId: meeting.id,
            kind: .meeting,
            participants: participants,
            isVideoOn: video
        )
    }

    nonisolated public func events() -> AsyncStream<WebexEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            Task { await self.addContinuation(id, continuation) }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func addContinuation(_ id: UUID, _ continuation: AsyncStream<WebexEvent>.Continuation) {
        continuations[id] = continuation
        continuation.yield(.connected)
    }

    // MARK: - Demo Triggers

    public func injectIncomingMessage(roomId: String? = nil, text: String? = nil) {
        let targetId = roomId ?? spaces.first?.id ?? "dm-elena"
        guard let sender = teammates.randomElement() else { return }
        let msg = Message(
            id: "m-in-\(UUID().uuidString.prefix(8))",
            roomId: targetId,
            personId: sender.id,
            personName: sender.displayName,
            personEmail: sender.email,
            text: text ?? "I pushed the latest benchmark numbers."
        )
        messages[targetId, default: []].append(msg)
        touchSpace(targetId)
        emit(.messageReceived(msg))
    }

    public func simulateIncomingCall(video: Bool = true) {
        guard let caller = teammates.first else { return }
        let call = CallSession(
            title: caller.displayName,
            spaceId: "dm-elena",
            kind: video ? .video : .audio,
            participants: [
                CallParticipant(id: currentUser.id, name: currentUser.displayName, isSelf: true, isVideoOn: video),
                CallParticipant(id: caller.id, name: caller.displayName, isVideoOn: video, isSpeaking: true),
            ],
            isVideoOn: video
        )
        emit(.incomingCall(call))
    }

    private func touchSpace(_ roomId: String) {
        if let idx = spaces.firstIndex(where: { $0.id == roomId }) {
            spaces[idx].lastActivity = .now
        }
    }

    private func emit(_ event: WebexEvent) {
        for c in continuations.values { c.yield(event) }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    public static func makeBenchmarkFixture(spaceCount: Int = 24, messagesPerSpace: Int = 100) -> ([Space], [Message]) {
        let now = Date.now
        var spaces: [Space] = []
        var msgs: [Message] = []
        spaces.reserveCapacity(spaceCount)
        msgs.reserveCapacity(spaceCount * messagesPerSpace)

        let kinds = SpaceKind.allCases
        for s in 0..<spaceCount {
            let sid = "bench-s-\(s)"
            let kind = kinds[s % kinds.count]
            spaces.append(Space(id: sid, title: "Space \(s)", kind: kind, lastActivity: now.addingTimeInterval(Double(-s * 60))))
            for m in 0..<messagesPerSpace {
                msgs.append(Message(
                    id: "bench-m-\(s)-\(m)",
                    roomId: sid,
                    personId: "u-\(m % 4)",
                    personName: "User \(m % 4)",
                    personEmail: "u\(m % 4)@example.com",
                    text: "Benchmark message \(m) in space \(s) latency footprint check",
                    created: now.addingTimeInterval(Double(-((messagesPerSpace - m) * 10)))
                ))
            }
        }
        return (spaces, msgs)
    }
}
