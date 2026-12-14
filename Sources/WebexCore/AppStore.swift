import Foundation
import Observation

public enum AppMode: Equatable, Sendable {
    case demo
    case live
}

public enum NavSection: String, CaseIterable, Identifiable, Sendable {
    case chats = "Chats"
    case groups = "Groups"
    case channels = "Channels"
    case meetings = "Meetings"

    public var id: String { rawValue }
}

@MainActor
@Observable
public final class AppStore {
    public var mode: AppMode = .demo
    public var section: NavSection = .chats
    public var me = Person(id: "u-local", displayName: "Local User", email: "")
    public var teams: [Team] = []
    public var spaces: [Space] = []
    public var selectedSpaceId: String?
    public var messagesBySpace: [String: [Message]] = [:]
    public var drafts: [String: String] = [:]
    public var replyingTo: Message?
    public var editingMessage: Message?
    public var meetings: [Meeting] = []
    public var activeCall: CallSession?
    public var incomingCall: CallSession?
    public var isCallMinimized = false
    public var searchQuery = ""
    public var searchResults: [Message] = []
    public var connectionStatus = "Connecting…"
    public var errorBanner: String?

    private var backend: any WebexBackend
    private var cache: CacheStore
    @ObservationIgnored private var eventTask: Task<Void, Never>?

    public init(backend: (any WebexBackend)? = nil, cache: CacheStore? = nil) {
        self.backend = backend ?? DemoBackend()
        self.cache = cache ?? (try! CacheStore())
    }

    deinit { eventTask?.cancel() }

    public var selectedSpace: Space? {
        spaces.first { $0.id == selectedSpaceId }
    }

    public var currentMessages: [Message] {
        guard let id = selectedSpaceId else { return [] }
        return messagesBySpace[id] ?? []
    }

    public func spaces(for section: NavSection) -> [Space] {
        switch section {
        case .chats: spaces.filter { $0.kind == .direct }
        case .groups: spaces.filter { $0.kind == .group }
        case .channels: spaces.filter { $0.kind == .channel }
        case .meetings: []
        }
    }

    public func bootstrap(forceDemo: Bool = false) async {
        if !forceDemo, let token = ProcessInfo.processInfo.environment["WEBEX_ACCESS_TOKEN"] ?? KeychainToken.load(), !token.isEmpty {
            await connectLive(token: token, persistToken: false)
        } else if mode == .demo, backend is DemoBackend {
            await startSession()
        } else {
            await switchToDemo()
        }
    }

    public func switchToDemo() async {
        do {
            cache = try CacheStore()
            backend = DemoBackend()
            mode = .demo
            await startSession()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func connectLive(token: String, persistToken: Bool = true) async {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorBanner = "Paste a valid Webex access token."
            return
        }
        errorBanner = nil
        connectionStatus = "Connecting to Webex…"

        let api = WebexAPI(token: trimmed)
        let previous = cache
        do {
            let user = try await api.me()
            guard cache === previous else { return }
            cache = try CacheStore(path: CacheStore.defaultPath(accountId: user.id))
            if persistToken { KeychainToken.save(trimmed) }
            mode = .live
            backend = api
            await startSession(user: user)
        } catch {
            guard cache === previous else { return }
            errorBanner = error.localizedDescription
            connectionStatus = "Connection failed"
        }
    }

    public func signOut() async {
        KeychainToken.delete()
        await switchToDemo()
    }

    public func syncAll(user: Person? = nil) async {
        let session = cache
        let backend = self.backend
        do {
            async let teamsReq = backend.listTeams()
            async let spacesReq = backend.listSpaces()
            async let meetingsReq = backend.listMeetings()

            let profile = if let user { user } else { try await backend.me() }
            guard cache === session else { return }
            me = profile
            let rooms = try await (teamsReq, spacesReq)
            guard cache === session else { return }
            (teams, spaces) = rooms
            let schedule = try await meetingsReq
            guard cache === session else { return }
            meetings = schedule
            handle(.connected)

            cache.saveTeams(teams)
            cache.saveSpaces(spaces)
            cache.saveMeetings(meetings)

            if selectedSpace == nil {
                selectedSpaceId = spaces.first?.id
            }
            if let sid = selectedSpaceId {
                await loadMessages(for: sid)
            }
        } catch {
            guard cache === session else { return }
            errorBanner = error.localizedDescription
        }
    }

    public func selectSpace(_ space: Space) async {
        selectedSpaceId = space.id
        if !searchQuery.isEmpty { search(searchQuery, inRoomOnly: true) }
        replyingTo = nil
        editingMessage = nil
        switch space.kind {
        case .direct: section = .chats
        case .group: section = .groups
        case .channel: section = .channels
        }
        if let idx = spaces.firstIndex(where: { $0.id == space.id }), spaces[idx].unreadCount > 0 {
            spaces[idx].unreadCount = 0
            cache.saveSpaces([spaces[idx]], replacingAll: false)
        }
        await loadMessages(for: space.id)
    }

    public func loadMessages(for roomId: String) async {
        let session = cache
        if messagesBySpace[roomId] == nil {
            let cached = cache.loadMessages(roomId: roomId)
            if !cached.isEmpty { messagesBySpace[roomId] = cached }
        }
        do {
            let fresh = try await backend.listMessages(roomId: roomId, max: 100)
            guard cache === session, fresh != messagesBySpace[roomId] else { return }
            messagesBySpace[roomId] = fresh
            cache.saveMessages(fresh)
        } catch {
            guard cache === session else { return }
            errorBanner = error.localizedDescription
        }
    }

    public func updateDraft(_ text: String, for roomId: String) {
        guard drafts[roomId] != text else { return }
        drafts[roomId] = text
        cache.saveDraft(roomId: roomId, text: text)
    }

    public func submitComposer() async {
        guard let roomId = selectedSpaceId else { return }
        let text = (drafts[roomId] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        if let editing = editingMessage {
            await editMessage(editing, newText: text)
            editingMessage = nil
            updateDraft("", for: roomId)
            return
        }

        let parentId = replyingTo?.parentId ?? replyingTo?.id
        replyingTo = nil
        updateDraft("", for: roomId)

        do {
            let sent = try await backend.sendMessage(to: .space(roomId), text: text, parentId: parentId)
            appendMessage(sent)
        } catch {
            updateDraft(text, for: roomId)
            errorBanner = error.localizedDescription
        }
    }

    public func editMessage(_ message: Message, newText: String) async {
        do {
            let updated = try await backend.editMessage(id: message.id, roomId: message.roomId, text: newText)
            handle(.messageUpdated(updated))
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func deleteMessage(_ message: Message) async {
        do {
            try await backend.deleteMessage(id: message.id, roomId: message.roomId)
            handle(.messageDeleted(id: message.id, roomId: message.roomId))
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func perform<T>(_ action: (any WebexBackend) async throws -> T) async -> T? {
        let session = cache
        do {
            let value = try await action(backend)
            return session === cache ? value : nil
        } catch {
            if session === cache && !Task.isCancelled { errorBanner = error.localizedDescription }
            return nil
        }
    }

    public func createTeam(name: String) async -> Team? {
        guard !name.trimmed.isEmpty, let team = await perform({ try await $0.createTeam(name: name.trimmed) }) else {
            return nil
        }
        teams.append(team)
        cache.saveTeams(teams)
        return team
    }

    public func sendDirect(to email: String, text: String) async -> Bool {
        let email = email.trimmed
        guard email.isEmail, !text.trimmed.isEmpty,
              let message = await perform({ try await $0.sendMessage(to: .email(email), text: text.trimmed, parentId: nil) })
        else { return false }

        let session = cache
        var room = spaces.first { $0.id == message.roomId }
        if room == nil { room = await perform { try await $0.space(id: message.roomId) } }
        guard session === cache else { return false }
        let space = room ?? Space(id: message.roomId, title: email, kind: .direct)
        upsertSpace(space)
        await selectSpace(space)
        if session === cache { appendMessage(message) }
        return true
    }

    public func createSpace(title: String, teamId: String? = nil, inviteEmail: String = "") async -> Bool {
        let email = inviteEmail.trimmed
        guard !title.trimmed.isEmpty, email.isEmpty || email.isEmail,
              let space = await perform({ try await $0.createSpace(title: title.trimmed, teamId: teamId) })
        else { return false }
        let session = cache
        upsertSpace(space)
        await selectSpace(space)
        if session === cache && !email.isEmpty { await invite(email, to: space.id) }
        return true
    }

    public func loadMembers(of roomId: String) async {
        guard let people = await perform({ try await $0.members(roomId: roomId) }),
              var room = spaces.first(where: { $0.id == roomId }) else { return }
        room.members = people
        upsertSpace(room)
    }

    @discardableResult
    public func invite(_ email: String, to roomId: String) async -> Bool {
        guard email.trimmed.isEmail, spaces.contains(where: { $0.id == roomId && $0.kind != .direct }),
              let person = await perform({ try await $0.invite(email: email.trimmed, roomId: roomId) }),
              var room = spaces.first(where: { $0.id == roomId }) else { return false }
        if !room.members.contains(where: { $0.id == person.id }) { room.members.append(person) }
        upsertSpace(room)
        return true
    }

    public func createMeeting(title: String, start: Date, durationMinutes: Int, joinImmediately: Bool = false) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let meeting = try await backend.createMeeting(title: trimmed, start: start, durationMinutes: durationMinutes)
            handle(.meetingUpdated(meeting))
            if joinImmediately {
                await joinMeeting(meeting, video: true)
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func deleteMeeting(_ meeting: Meeting) async {
        do {
            try await backend.deleteMeeting(id: meeting.id)
            meetings.removeAll { $0.id == meeting.id }
            cache.saveMeetings(meetings)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Calls & Meetings

    public func startCall(in space: Space, video: Bool) async {
        do {
            activeCall = try await backend.startCall(space: space, video: video)
            isCallMinimized = false
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func joinMeeting(_ meeting: Meeting, video: Bool) async {
        do {
            activeCall = try await backend.joinMeeting(meeting, video: video)
            isCallMinimized = false
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func acceptIncomingCall(video: Bool) {
        guard var call = incomingCall else { return }
        call.isVideoOn = video
        call.kind = video ? .video : .audio
        incomingCall = nil
        activeCall = call
        isCallMinimized = false
    }

    public func declineIncomingCall() {
        incomingCall = nil
    }

    public func toggleMute() {
        activeCall?.isMuted.toggle()
    }

    public func toggleVideo() {
        activeCall?.isVideoOn.toggle()
    }

    public func toggleScreenShare() {
        activeCall?.isScreenSharing.toggle()
    }

    public func toggleHandRaise() {
        activeCall?.isHandRaised.toggle()
    }

    public func endCall() async {
        guard let session = activeCall else { return }
        activeCall = nil
        isCallMinimized = false
        await backend.endCall(session)
    }

    // MARK: - Search & Demo Helpers

    public func search(_ query: String, inRoomOnly: Bool = false) {
        searchQuery = query
        searchResults = cache.searchMessages(query: query, roomId: inRoomOnly ? selectedSpaceId : nil)
    }

    public func triggerDemoIncomingMessage() async {
        guard let demo = backend as? DemoBackend else { return }
        let other = spaces.first { $0.id != selectedSpaceId }?.id ?? selectedSpaceId
        await demo.injectIncomingMessage(roomId: other)
    }

    public func triggerDemoIncomingCall() async {
        guard let demo = backend as? DemoBackend else { return }
        await demo.simulateIncomingCall(video: true)
    }

    // MARK: - Sessions and events

    private func startSession(user: Person? = nil) async {
        eventTask?.cancel()
        errorBanner = nil
        activeCall = nil
        incomingCall = nil
        isCallMinimized = false
        editingMessage = nil
        replyingTo = nil
        messagesBySpace = [:]
        search("")
        teams = cache.loadTeams()
        spaces = cache.loadSpaces()
        meetings = cache.loadMeetings()
        drafts = cache.loadDrafts()
        selectedSpaceId = spaces.first?.id
        if let id = selectedSpaceId {
            messagesBySpace[id] = cache.loadMessages(roomId: id)
        }
        let session = cache
        await syncAll(user: user)
        guard cache === session else { return }

        let stream = backend.events()
        eventTask = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: WebexEvent) {
        switch event {
        case .messageReceived(let msg):
            appendMessage(msg)
        case .messageUpdated(let msg):
            if let idx = messagesBySpace[msg.roomId]?.firstIndex(where: { $0.id == msg.id }) {
                messagesBySpace[msg.roomId]?[idx] = msg
            }
            cache.saveMessages([msg])
        case .messageDeleted(let id, let roomId):
            messagesBySpace[roomId]?.removeAll { $0.id == id }
            cache.deleteMessage(id: id)
        case .spaceUpdated(let space):
            upsertSpace(space)
        case .meetingUpdated(let meeting):
            if let idx = meetings.firstIndex(where: { $0.id == meeting.id }) {
                guard meetings[idx] != meeting else { return }
                meetings[idx] = meeting
            } else {
                meetings.append(meeting)
            }
            meetings.sort { $0.start < $1.start }
            cache.saveMeetings(meetings)
        case .incomingCall(let call):
            incomingCall = call
        case .connected:
            connectionStatus = mode == .demo ? "Demo (Local)" : "Connected"
        case .disconnected(let reason):
            connectionStatus = reason
        }
    }

    private func appendMessage(_ message: Message) {
        let roomId = message.roomId
        guard messagesBySpace[roomId]?.contains(where: { $0.id == message.id }) != true else { return }
        messagesBySpace[roomId, default: []].append(message)
        cache.saveMessages([message])

        guard var space = spaces.first(where: { $0.id == roomId }) else { return }
        if roomId != selectedSpaceId && message.personId != me.id {
            space.unreadCount += 1
        }
        space.lastActivity = message.created
        upsertSpace(space)
    }

    private func upsertSpace(_ space: Space) {
        if let idx = spaces.firstIndex(where: { $0.id == space.id }) {
            guard spaces[idx] != space else { return }
            spaces[idx] = space
        } else {
            spaces.append(space)
        }
        spaces.sort { $0.lastActivity > $1.lastActivity }
        cache.saveSpaces([space], replacingAll: false)
    }
}
