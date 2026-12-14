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
    private var eventTask: Task<Void, Never>?

    public init(backend: (any WebexBackend)? = nil, cache: CacheStore? = nil) {
        self.backend = backend ?? DemoBackend()
        self.cache = (try? cache ?? CacheStore(path: ":memory:")) ?? (try! CacheStore(path: ":memory:"))
    }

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
        } else {
            await switchToDemo()
        }
    }

    public func switchToDemo() async {
        eventTask?.cancel()
        mode = .demo
        backend = DemoBackend()
        cache = (try? CacheStore(path: ":memory:")) ?? cache
        await syncAll()
        startEventLoop()
    }

    public func connectLive(token: String, persistToken: Bool = true) async {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorBanner = "Paste a valid Webex access token."
            return
        }
        eventTask?.cancel()
        errorBanner = nil
        connectionStatus = "Connecting to Webex…"

        let api = WebexAPI(token: trimmed)
        do {
            let user = try await api.me()
            if persistToken { KeychainToken.save(trimmed) }
            mode = .live
            me = user
            backend = api
            cache = (try? CacheStore(path: CacheStore.defaultPath(accountId: user.id))) ?? cache
            loadFromCache()
            await syncAll()
            startEventLoop()
        } catch {
            errorBanner = error.localizedDescription
            connectionStatus = "Auth failed"
        }
    }

    public func signOut() async {
        KeychainToken.delete()
        activeCall = nil
        incomingCall = nil
        await switchToDemo()
    }

    public func syncAll() async {
        do {
            async let meReq = backend.me()
            async let teamsReq = backend.listTeams()
            async let spacesReq = backend.listSpaces()
            async let meetingsReq = backend.listMeetings()

            me = try await meReq
            teams = try await teamsReq
            spaces = try await spacesReq
            meetings = try await meetingsReq
            connectionStatus = mode == .demo ? "Demo (Local)" : "Connected"

            cache.saveTeams(teams)
            cache.saveSpaces(spaces)
            cache.saveMeetings(meetings)

            if selectedSpaceId == nil || !spaces.contains(where: { $0.id == selectedSpaceId }) {
                selectedSpaceId = spaces.first?.id
            }
            if let sid = selectedSpaceId {
                await loadMessages(for: sid)
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func selectSpace(_ space: Space) async {
        selectedSpaceId = space.id
        replyingTo = nil
        editingMessage = nil
        switch space.kind {
        case .direct: section = .chats
        case .group: section = .groups
        case .channel: section = .channels
        }
        if let idx = spaces.firstIndex(where: { $0.id == space.id }) {
            spaces[idx].unreadCount = 0
            cache.saveSpaces(spaces)
        }
        await loadMessages(for: space.id)
    }

    public func loadMessages(for roomId: String) async {
        if messagesBySpace[roomId] == nil {
            let cached = cache.loadMessages(roomId: roomId)
            if !cached.isEmpty { messagesBySpace[roomId] = cached }
        }
        do {
            let fresh = try await backend.listMessages(roomId: roomId, max: 100)
            messagesBySpace[roomId] = fresh
            cache.saveMessages(fresh)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func updateDraft(_ text: String, for roomId: String) {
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
            let sent = try await backend.sendMessage(roomId: roomId, text: text, parentId: parentId)
            appendMessage(sent)
        } catch {
            updateDraft(text, for: roomId)
            errorBanner = error.localizedDescription
        }
    }

    public func editMessage(_ message: Message, newText: String) async {
        do {
            let updated = try await backend.editMessage(id: message.id, roomId: message.roomId, text: newText)
            if let idx = messagesBySpace[message.roomId]?.firstIndex(where: { $0.id == message.id }) {
                messagesBySpace[message.roomId]?[idx] = updated
            }
            cache.saveMessages([updated])
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func deleteMessage(_ message: Message) async {
        do {
            try await backend.deleteMessage(id: message.id, roomId: message.roomId)
            messagesBySpace[message.roomId]?.removeAll { $0.id == message.id }
            cache.deleteMessage(id: message.id)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func createTeam(name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let team = try await backend.createTeam(name: trimmed)
            teams.append(team)
            cache.saveTeams(teams)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func createSpace(title: String, kind: SpaceKind, teamId: String?, inviteEmail: String?) async {
        do {
            let space = try await backend.createSpace(
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                kind: kind,
                teamId: teamId,
                inviteEmail: inviteEmail?.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            upsertSpace(space)
            await selectSpace(space)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func createMeeting(title: String, start: Date, durationMinutes: Int, joinImmediately: Bool = false) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let meeting = try await backend.createMeeting(title: trimmed, start: start, durationMinutes: durationMinutes)
            meetings.append(meeting)
            meetings.sort { $0.start < $1.start }
            cache.saveMeetings(meetings)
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
        if let idx = call.participants.firstIndex(where: \.isSelf) {
            call.participants[idx].isVideoOn = video
        }
        incomingCall = nil
        activeCall = call
        isCallMinimized = false
    }

    public func declineIncomingCall() {
        incomingCall = nil
    }

    public func toggleMute() {
        guard activeCall != nil else { return }
        activeCall?.isMuted.toggle()
        let muted = activeCall?.isMuted ?? false
        updateSelfParticipant { $0.isMuted = muted }
    }

    public func toggleVideo() {
        guard activeCall != nil else { return }
        activeCall?.isVideoOn.toggle()
        let on = activeCall?.isVideoOn ?? false
        updateSelfParticipant { $0.isVideoOn = on }
    }

    public func toggleScreenShare() {
        guard activeCall != nil else { return }
        activeCall?.isScreenSharing.toggle()
        let sharing = activeCall?.isScreenSharing ?? false
        updateSelfParticipant { $0.isScreenSharing = sharing }
    }

    private func updateSelfParticipant(_ mutate: (inout CallParticipant) -> Void) {
        guard let idx = activeCall?.participants.firstIndex(where: \.isSelf) else { return }
        mutate(&activeCall!.participants[idx])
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
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            return
        }
        searchResults = cache.searchMessages(query: trimmed, roomId: inRoomOnly ? selectedSpaceId : nil)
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

    // MARK: - Private

    private func loadFromCache() {
        teams = cache.loadTeams()
        spaces = cache.loadSpaces()
        meetings = cache.loadMeetings()
        drafts = cache.loadDrafts()
        if selectedSpaceId == nil { selectedSpaceId = spaces.first?.id }
        if let sid = selectedSpaceId {
            messagesBySpace[sid] = cache.loadMessages(roomId: sid)
        }
    }

    private func startEventLoop() {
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
            if msg.roomId != selectedSpaceId, let idx = spaces.firstIndex(where: { $0.id == msg.roomId }) {
                spaces[idx].unreadCount += 1
                spaces[idx].lastActivity = msg.created
                spaces.sort { $0.lastActivity > $1.lastActivity }
                cache.saveSpaces(spaces)
            }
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

    private func appendMessage(_ msg: Message) {
        var list = messagesBySpace[msg.roomId] ?? []
        if !list.contains(where: { $0.id == msg.id }) {
            list.append(msg)
            messagesBySpace[msg.roomId] = list
        }
        cache.saveMessages([msg])
        if let idx = spaces.firstIndex(where: { $0.id == msg.roomId }) {
            spaces[idx].lastActivity = msg.created
            spaces.sort { $0.lastActivity > $1.lastActivity }
            cache.saveSpaces(spaces)
        }
    }

    private func upsertSpace(_ space: Space) {
        if let idx = spaces.firstIndex(where: { $0.id == space.id }) {
            spaces[idx] = space
        } else {
            spaces.insert(space, at: 0)
        }
        spaces.sort { $0.lastActivity > $1.lastActivity }
        cache.saveSpaces(spaces)
    }
}
