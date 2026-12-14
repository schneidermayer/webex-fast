import Foundation

public actor DemoBackend: WebexBackend {
    private let currentUser: Person
    private var teammates: [Person]
    private var teams: [Team]
    private var spaces: [Space]
    private var messages: [String: [Message]]
    private var meetings: [Meeting]
    private var continuations: [UUID: AsyncStream<WebexEvent>.Continuation] = [:]

    public init() {
        let hannes = Person(id: "u-hannes", displayName: "Hannes Schneidermayer", email: "hannes@inndevs.com", status: .active)
        let elena = Person(id: "u-elena", displayName: "Elena Novak", email: "elena@inndevs.com", status: .active)
        let lukas = Person(id: "u-lukas", displayName: "Lukas Weber", email: "lukas@inndevs.com", status: .busy)
        let sara = Person(id: "u-sara", displayName: "Sara Lindqvist", email: "sara@inndevs.com", status: .active)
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

        let mPerf1 = Message(
            id: "m-perf-1", roomId: "ch-perf", personId: elena.id, personName: elena.displayName,
            personEmail: elena.email, text: "Idle footprint is down to ~35 MB without WebView mounted.",
            created: now.addingTimeInterval(-1200)
        )
        let mPerf2 = Message(
            id: "m-perf-2", roomId: "ch-perf", parentId: mPerf1.id, personId: lukas.id, personName: lukas.displayName,
            personEmail: lukas.email, text: "Nice — official Webex sits at 1.1 GB on the same Mac.",
            created: now.addingTimeInterval(-900)
        )

        self.messages = [
            "dm-elena": [
                Message(id: "m-e1", roomId: "dm-elena", personId: elena.id, personName: elena.displayName, personEmail: elena.email, text: "Quick sanity check before the standup — video loopback ready?", created: now.addingTimeInterval(-300)),
                Message(id: "m-e2", roomId: "dm-elena", personId: hannes.id, personName: hannes.displayName, personEmail: hannes.email, text: "Yes, lazy WebKit WebRTC mounts only while a call is active.", created: now.addingTimeInterval(-200)),
                Message(id: "m-e3", roomId: "dm-elena", personId: elena.id, personName: elena.displayName, personEmail: elena.email, text: "Perfect, ping me when you want to test a video call.", created: now.addingTimeInterval(-120)),
            ],
            "dm-lukas": [
                Message(id: "m-l1", roomId: "dm-lukas", personId: lukas.id, personName: lukas.displayName, personEmail: lukas.email, text: "SQLite FTS5 search feels instant across all spaces.", created: now.addingTimeInterval(-1800)),
            ],
            "grp-launch": [
                Message(id: "m-g1", roomId: "grp-launch", personId: sara.id, personName: sara.displayName, personEmail: sara.email, text: "Checklist: 1:1 chats, group chats, channels, threads, calls, video, meetings.", created: now.addingTimeInterval(-600)),
                Message(id: "m-g2", roomId: "grp-launch", personId: lukas.id, personName: lukas.displayName, personEmail: lukas.email, text: "All wired up and tested locally.", created: now.addingTimeInterval(-420)),
            ],
            "grp-design": [
                Message(id: "m-d1", roomId: "grp-design", personId: marco.id, personName: marco.displayName, personEmail: marco.email, text: "Mini call bar lets you keep reading chats while in a meeting.", created: now.addingTimeInterval(-3600)),
            ],
            "ch-general": [
                Message(id: "m-c1", roomId: "ch-general", personId: hannes.id, personName: hannes.displayName, personEmail: hannes.email, text: "Welcome to webex-lite. Keep it fast, lean, and native.", created: now.addingTimeInterval(-300)),
            ],
            "ch-perf": [mPerf1, mPerf2],
            "ch-releases": [
                Message(id: "m-r1", roomId: "ch-releases", personId: sara.id, personName: sara.displayName, personEmail: sara.email, text: "Release 0.1 builds with zero third-party packages.", created: now.addingTimeInterval(-2400)),
            ],
        ]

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
                meetingNumber: "2481 904 205",
                state: .scheduled
            ),
            Meeting(
                id: "mtg-demo",
                title: "Friday Demo & Ship",
                start: now.addingTimeInterval(86400),
                end: now.addingTimeInterval(90000),
                hostName: sara.displayName,
                sipAddress: "demo@inndevs.webex.com",
                meetingNumber: "2481 904 389",
                state: .scheduled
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

    public func createSpace(title: String, kind: SpaceKind, teamId: String?, inviteEmail: String?) async throws -> Space {
        var members = [currentUser]
        if let email = inviteEmail, !email.isEmpty {
            let existing = teammates.first { $0.email.caseInsensitiveCompare(email) == .orderedSame }
            let name = existing?.displayName ?? email.split(separator: "@").first.map(String.init) ?? email
            members.append(existing ?? Person(id: "u-\(UUID().uuidString.prefix(6))", displayName: name, email: email))
        }
        let resolvedTitle = title.isEmpty ? (members.last?.displayName ?? "New Chat") : title
        let space = Space(
            id: "\(kind.rawValue)-\(UUID().uuidString.prefix(8))",
            title: resolvedTitle,
            kind: kind,
            teamId: kind == .channel ? teamId : nil,
            lastActivity: .now,
            members: members
        )
        spaces.insert(space, at: 0)
        messages[space.id] = []
        emit(.spaceUpdated(space))
        return space
    }

    public func listMessages(roomId: String, max: Int = 50) async throws -> [Message] {
        Array((messages[roomId] ?? []).suffix(max))
    }

    public func sendMessage(roomId: String, text: String, parentId: String?) async throws -> Message {
        let msg = Message(
            id: "m-\(UUID().uuidString.prefix(8))",
            roomId: roomId,
            parentId: parentId,
            personId: currentUser.id,
            personName: currentUser.displayName,
            personEmail: currentUser.email,
            text: text,
            created: .now
        )
        messages[roomId, default: []].append(msg)
        touchSpace(roomId)
        return msg
    }

    public func editMessage(id: String, roomId: String, text: String) async throws -> Message {
        guard let idx = messages[roomId]?.firstIndex(where: { $0.id == id }) else {
            throw WebexError.invalidInput("Message not found")
        }
        messages[roomId]?[idx].text = text
        messages[roomId]?[idx].updated = .now
        return messages[roomId]![idx]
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
        let others = space.members.filter { $0.id != currentUser.id }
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

    public func endCall(_ session: CallSession) async {}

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
        let sender = teammates.randomElement() ?? Person(id: "u-elena", displayName: "Elena Novak", email: "elena@inndevs.com")
        let msg = Message(
            id: "m-in-\(UUID().uuidString.prefix(8))",
            roomId: targetId,
            personId: sender.id,
            personName: sender.displayName,
            personEmail: sender.email,
            text: text ?? "Heads up — pushed the latest benchmark numbers.",
            created: .now
        )
        messages[targetId, default: []].append(msg)
        touchSpace(targetId)
        emit(.messageReceived(msg))
    }

    public func simulateIncomingCall(video: Bool = true) {
        let caller = teammates.first ?? Person(id: "u-elena", displayName: "Elena Novak", email: "elena@inndevs.com")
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

        for s in 0..<spaceCount {
            let sid = "bench-s-\(s)"
            let kind: SpaceKind = s % 3 == 0 ? .direct : (s % 3 == 1 ? .group : .channel)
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
