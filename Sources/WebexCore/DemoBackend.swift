import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public actor DemoBackend: WebexBackend {
    private static let agenda = URL(string: "demo://files/Review%20agenda.txt")!
    private static let mockup = URL(string: "demo://files/Mobile%20layout.png")!
    private let currentUser: Person
    private let teammates: [Person]
    private var teams: [Team]
    private var spaces: [Space]
    private var discoverable: [Space]
    private var messages: [String: [Message]]
    private var meetings: [Meeting]
    private var reactions: [String: [Reaction]] = [
        "m-e6": [Reaction(name: "thumbsup", count: 1, people: ["u-hannes"], ownId: "thumbsup")],
        "m-d1": [Reaction(name: "celebrate", count: 2, people: ["u-elena", "u-lukas"])],
        "m-perf-1": [Reaction(name: "heart", count: 1, people: ["u-lukas"]), Reaction(name: "🚀", count: 1, people: ["u-sara"])],
    ]
    private let eventsChannel = AsyncStream<WebexEvent>.makeStream()

    public init() {
        let hannes = Person(id: "u-hannes", displayName: "Hannes Schneidermayer", email: "hannes@inndevs.com", status: .active)
        let elena = Person(id: "u-elena", displayName: "Elena Novak", email: "elena@inndevs.com", status: .active)
        let lukas = Person(id: "u-lukas", displayName: "Lukas Weber", email: "lukas@inndevs.com", status: .doNotDisturb)
        let sara = Person(id: "u-sara", displayName: "Sara Lindqvist", email: "sara@inndevs.com", status: .meeting)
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
            Space(id: "grp-launch", title: "Product launch", kind: .group, lastActivity: now.addingTimeInterval(-420), unreadCount: 2, members: [hannes, elena, lukas, sara]),
            Space(id: "grp-design", title: "Design studio", kind: .group, lastActivity: now.addingTimeInterval(-3600),
                  publicDescription: "Share work in progress and ask for feedback.", members: [hannes, sara, marco]),
            Space(id: "ch-general", title: "general", kind: .channel, teamId: engTeam.id, lastActivity: now.addingTimeInterval(-300), members: [hannes, elena, lukas, sara, marco]),
            Space(id: "ch-perf", title: "design-review", kind: .channel, teamId: engTeam.id, lastActivity: now.addingTimeInterval(-900), unreadCount: 1, members: [hannes, elena, lukas]),
            Space(id: "ch-releases", title: "releases", kind: .channel, teamId: prodTeam.id, lastActivity: now.addingTimeInterval(-2400), members: [hannes, sara, marco]),
        ]

        self.discoverable = [
            Space(id: "coffee", title: "Coffee club", kind: .group, publicDescription: "Find a coffee break near you.", members: [lukas]),
        ]

        func post(
            _ id: String, _ roomId: String, _ author: Person,
            _ secondsAgo: TimeInterval, _ text: String, parent: String? = nil, files: [URL] = []
        ) -> Message {
            Message(
                id: id, roomId: roomId, parentId: parent,
                personId: author.id, personName: author.displayName, personEmail: author.email,
                text: text, files: files, created: now.addingTimeInterval(-secondsAgo)
            )
        }

        self.messages = Dictionary(grouping: [
            post("m-e1", "dm-elena", elena, 1100, "Can we run through the design review together?"),
            post("m-e2", "dm-elena", hannes, 960, "Yes, I have 15 minutes after standup."),
            post("m-e3", "dm-elena", elena, 720, "Here’s the outline. Anything you’d change?", files: [Self.agenda]),
            post("m-e4", "dm-elena", hannes, 540, "Let’s start with the calendar, then show search.", parent: "m-e3"),
            post("m-e5", "dm-elena", elena, 480, "Sounds good. I’ll share my screen.", parent: "m-e3"),
            post("m-e6", "dm-elena", elena, 120, "I also added the [keyboard shortcuts](https://help.webex.com/en-us/article/7wr87q) to the notes."),
            post("m-l1", "dm-lukas", lukas, 1800, "I’m at the café across the street. Want to join?"),
            post("m-g1", "grp-launch", sara, 600, "Who’s covering the Q&A at the launch?"),
            post("m-g2", "grp-launch", lukas, 420, "I can take it. Send me any questions in advance."),
            post("m-d1", "grp-design", marco, 3600, "The new icons are ready for review.", files: [Self.mockup]),
            post("m-c1", "ch-general", hannes, 300, "Standup is starting. See you there!"),
            post("m-perf-1", "ch-perf", elena, 1200, "Can we show the mobile layout too?"),
            post("m-perf-2", "ch-perf", lukas, 900, "I’ll bring the phone.", parent: "m-perf-1"),
            post("m-r1", "ch-releases", sara, 2400, "The release notes are ready to review."),
        ], by: \.roomId)

        self.meetings = [
            Meeting(
                id: "mtg-standup",
                title: "Daily standup",
                start: now.addingTimeInterval(-300),
                end: now.addingTimeInterval(1500),
                hostName: elena.displayName,
                sipAddress: "standup@inndevs.webex.com",
                meetingNumber: "2481 904 112",
                roomId: "ch-general",
                state: .inProgress
            ),
            Meeting(
                id: "mtg-arch",
                title: "Design review",
                start: now.addingTimeInterval(3600),
                end: now.addingTimeInterval(7200),
                hostName: hannes.displayName,
                sipAddress: "arch@inndevs.webex.com",
                meetingNumber: "2481 904 205",
                roomId: "ch-perf"
            ),
            Meeting(
                id: "mtg-demo",
                title: "Launch rehearsal",
                start: now.addingTimeInterval(86400),
                end: now.addingTimeInterval(90000),
                hostName: sara.displayName,
                sipAddress: "demo@inndevs.webex.com",
                meetingNumber: "2481 904 389",
                roomId: "grp-launch"
            ),
        ]
    }

    var allMessages: [Message] { messages.values.flatMap { $0 } }

    public func me() -> Person { currentUser }
    public func people(matching query: String) -> [Person] {
        teammates.filter { $0.displayName.localizedStandardContains(query) || $0.email.localizedStandardContains(query) }
    }

    public func people(ids: [String]) -> [Person] {
        (teammates + [currentUser]).filter { ids.contains($0.id) }
    }

    public func info(roomId: String) -> SpaceInfo {
        let people = members(roomId: roomId)
        let last = messages[roomId]?.last?.created ?? .now
        return SpaceInfo(people: people, seen: Dictionary(uniqueKeysWithValues: people.filter { $0.id != currentUser.id }.map { ($0.id, last) }))
    }

    public func details(roomId: String, from: Date) -> [String: MessageDetails] {
        var details: [String: MessageDetails] = [:]
        for message in messages[roomId] ?? [] {
            let files = message.files.map { url in
                SharedFile(name: url.lastPathComponent, size: nil,
                           preview: url == Self.mockup ? EncryptedImage(url: url, width: 640, height: 400) : nil)
            }
            details[message.id] = MessageDetails(reactions: reactions[message.id] ?? [], files: files)
        }
        return details
    }

    public func react(with name: String, to message: Message, by person: Person) -> String {
        var list = reactions[message.id] ?? []
        let index = list.firstIndex { $0.name == name } ?? list.endIndex
        if index == list.endIndex { list.append(Reaction(name: name, count: 0, people: [])) }
        list[index].count += 1
        list[index].people.append(person.id)
        list[index].ownId = name
        reactions[message.id] = list
        return name
    }

    public func removeReaction(_ id: String, from message: Message, by person: Person) {
        reactions[message.id] = reactions[message.id]?.compactMap { reaction in
            var reaction = reaction
            guard reaction.ownId == id else { return reaction }
            reaction.ownId = nil
            reaction.count -= 1
            reaction.people.removeAll { $0 == person.id }
            return reaction.count == 0 ? nil : reaction
        }
    }

    public func acknowledge(_ message: Message, by person: Person) {}

    public func image(_ picture: EncryptedImage) throws -> Data { try Self.drawing() }

    private static func drawing() throws -> Data {
        let data = NSMutableData()
        let colors = [CGColor(red: 0.03, green: 0.43, blue: 0.79, alpha: 1), CGColor(red: 0.2, green: 0.8, blue: 0.6, alpha: 1)]
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 640, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)
        else { throw WebexError.invalidInput("This file is unavailable.") }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 640, y: 400), options: [])
        guard let image = context.makeImage(),
              let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw WebexError.invalidInput("This file is unavailable.") }
        CGImageDestinationAddImage(output, image, nil)
        CGImageDestinationFinalize(output)
        return data as Data
    }

    public func listTeams() -> [Team] { teams }
    public func listSpaces() -> [Space] { spaces.sorted { $0.lastActivity > $1.lastActivity } }
    public func publicSpaces() -> [Space] { spaces.filter(\.isPublic) + discoverable }
    public func listMeetings() -> [Meeting] { meetings.sorted { $0.start < $1.start } }

    public func createTeam(name: String) -> Team {
        let team = Team(id: "t-\(UUID().uuidString.prefix(8))", name: name)
        teams.append(team)
        return team
    }

    public func space(id: String) throws -> Space {
        try spaces[roomIndex(id)]
    }

    public func createSpace(title: String, teamId: String?, publicDescription: String? = nil) -> Space {
        let space = Space(id: UUID().uuidString, title: title, kind: teamId == nil ? .group : .channel,
                          teamId: teamId, publicDescription: publicDescription, members: [currentUser])
        spaces.insert(space, at: 0)
        return space
    }

    public func updateSpace(id: String, title: String, makePrivate: Bool) throws -> Space {
        let index = try roomIndex(id)
        spaces[index].title = title
        if makePrivate { spaces[index].publicDescription = nil }
        return spaces[index]
    }

    private func roomIndex(_ id: String) throws -> Int {
        guard let index = spaces.firstIndex(where: { $0.id == id }) else {
            throw WebexError.invalidInput("Space not found.")
        }
        return index
    }

    public func members(roomId: String) -> [Person] {
        spaces.first { $0.id == roomId }?.members ?? []
    }

    public func invite(email: String, roomId: String) throws -> Person {
        if email == currentUser.email, let index = discoverable.firstIndex(where: { $0.id == roomId }) {
            spaces.append(discoverable.remove(at: index))
        }
        let index = try roomIndex(roomId)
        let person = email == currentUser.email ? currentUser : contact(email)
        if !spaces[index].members.contains(where: { $0.id == person.id }) {
            spaces[index].members.append(person)
        }
        return person
    }

    public func remove(_ member: Person, roomId: String) throws {
        let index = try roomIndex(roomId)
        spaces[index].members.removeAll { $0.id == member.id }
        if member.id == currentUser.id {
            let room = spaces.remove(at: index)
            if room.isPublic { discoverable.append(room) }
        }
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

    public func message(id: String, roomId: String) throws -> Message {
        guard let message = messages[roomId]?.first(where: { $0.id == id }) else {
            throw WebexError.invalidInput("Message not found.")
        }
        return message
    }

    public func listMessages(roomId: String, before: String? = nil, max: Int = 50) -> [Message] {
        let history = messages[roomId] ?? []
        let end = history.firstIndex { $0.id == before } ?? history.endIndex
        return Array(history[..<end].suffix(max))
    }

    public func download(_ url: URL) throws -> Download {
        if url == Self.agenda {
            let text = """
                Design review
                • Walk through the calendar and search on desktop and mobile
                • Collect feedback on the icons
                • Agree on next steps
                """
            return Download(name: url.lastPathComponent, data: Data(text.utf8))
        }
        if url == Self.mockup { return Download(name: url.lastPathComponent, data: try Self.drawing()) }
        guard url.isFileURL else { throw WebexError.invalidInput("This file is unavailable.") }
        return try Download(name: url.lastPathComponent, data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    public func sendMessage(to recipient: Recipient, text: String, parentId: String?, file: URL? = nil) -> Message {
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
            text: text,
            files: file.map { [$0] } ?? []
        )
        append(msg)
        return msg
    }

    public func editMessage(id: String, roomId: String, text: String) throws -> Message {
        guard let idx = messages[roomId]?.firstIndex(where: { $0.id == id }),
              var message = messages[roomId]?[idx]
        else { throw WebexError.invalidInput("Message not found") }
        message.text = text
        message.updated = .now
        messages[roomId]?[idx] = message
        return message
    }

    public func deleteMessage(id: String, roomId: String) {
        messages[roomId]?.removeAll { $0.id == id }
    }

    public func createMeeting(_ plan: MeetingPlan) -> Meeting {
        let meeting = Meeting(
            id: UUID().uuidString,
            title: plan.title,
            start: plan.start,
            end: plan.end,
            hostName: currentUser.displayName,
            sipAddress: "\(plan.title.lowercased().filter(\.isLetter))@inndevs.webex.com",
            meetingNumber: "\(Int.random(in: 1000...9999)) \(Int.random(in: 100...999)) \(Int.random(in: 100...999))",
            roomId: plan.roomId,
            state: plan.start <= .now ? .inProgress : .scheduled
        )
        meetings.append(meeting)
        return meeting
    }

    public func updateMeeting(_ meeting: Meeting) throws -> Meeting {
        guard let index = meetings.firstIndex(where: { $0.id == meeting.id }) else {
            throw WebexError.invalidInput("Meeting not found.")
        }
        meetings[index] = meeting
        return meeting
    }

    public func deleteMeeting(id: String) {
        meetings.removeAll { $0.id == id }
    }

    public func startCall(space: Space, video: Bool) -> CallSession {
        CallSession(title: space.title, spaceId: space.id, kind: video ? .video : .audio,
                    participants: participants(space.members, video: video), isVideoOn: video)
    }

    public func joinMeeting(_ meeting: Meeting, video: Bool) -> CallSession {
        let people = meeting.roomId.map { members(roomId: $0) } ?? teammates
        return CallSession(title: meeting.title, spaceId: meeting.roomId, meetingId: meeting.id, kind: .meeting,
                           participants: participants(people, video: video), isVideoOn: video)
    }

    public func joinMeeting(number: String, password: String) throws -> CallSession {
        guard let meeting = meetings.first(where: { $0.meetingNumber?.filter(\.isNumber) == number }) else {
            throw WebexError.invalidInput("Enter a scheduled demo meeting number.")
        }
        return joinMeeting(meeting, video: true)
    }

    private func participants(_ people: [Person], video: Bool) -> [CallParticipant] {
        let me = CallParticipant(id: currentUser.id, name: currentUser.displayName, isSelf: true, isVideoOn: video)
        let others = people.filter { $0.id != currentUser.id }
        return [me] + others.enumerated().map { index, person in
            CallParticipant(id: person.id, name: person.displayName, isMuted: index == 2,
                            isVideoOn: video && index < 2, isSpeaking: index == 0)
        }
    }

    nonisolated public func events() -> AsyncStream<WebexEvent> {
        eventsChannel.stream
    }

    public func injectIncomingMessage(roomId: String? = nil, text: String? = nil) {
        let targetId = roomId ?? spaces.first?.id ?? "dm-elena"
        guard let sender = members(roomId: targetId).first(where: { $0.id != currentUser.id }) ?? teammates.first else { return }
        let msg = Message(
            id: "m-in-\(UUID().uuidString.prefix(8))",
            roomId: targetId,
            personId: sender.id,
            personName: sender.displayName,
            personEmail: sender.email,
            text: text ?? "I’ve updated the invitation. Does that time work for you?"
        )
        append(msg)
        eventsChannel.continuation.yield(.messageReceived(msg))
    }

    public func simulateIncomingCall(video: Bool = true) {
        guard let caller = teammates.first else { return }
        let call = CallSession(
            title: caller.displayName,
            spaceId: "dm-elena",
            kind: video ? .video : .audio,
            participants: participants([caller], video: video),
            isVideoOn: video
        )
        eventsChannel.continuation.yield(.incomingCall(call))
    }

    private func append(_ message: Message) {
        messages[message.roomId, default: []].append(message)
        if let index = spaces.firstIndex(where: { $0.id == message.roomId }) {
            spaces[index].lastActivity = message.created
        }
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
