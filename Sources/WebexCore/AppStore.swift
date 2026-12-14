import Foundation
import Observation

public enum AppMode: Equatable, Sendable {
    case demo
    case live
}

public enum NavSection: String, CaseIterable, Identifiable, Sendable {
    case messaging = "Messaging"
    case meetings = "Meetings"
    case calling = "Calling"
    case teams = "Teams"
    case contacts = "Contacts"

    public var id: Self { self }
}

public enum SpaceTab: String, CaseIterable, Sendable {
    case all = "All"
    case direct = "Direct"
    case spaces = "Spaces"
}

public enum SpaceFilter: String, CaseIterable, Sendable {
    case all = "All messages"
    case unread = "Unread"
    case favorites = "Favorites"
    case drafts = "Drafts"
    case muted = "Muted"
}

@MainActor
@Observable
public final class AppStore {
    public var mode: AppMode { backend is DemoBackend ? .demo : .live }
    public private(set) var section: NavSection = .messaging
    public var tab: SpaceTab = .all
    public var filter: SpaceFilter = .all
    public var revealMessageId: String?
    public private(set) var history: (messages: [Message], anchor: String)?
    private struct Visit: Equatable {
        let section: NavSection
        let room: String?
    }
    private var back: [Visit] = []
    private var forward: [Visit] = []
    private var current: Visit { Visit(section: section, room: selectedSpaceId) }
    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }
    public var me = Person(id: "u-local", displayName: "Local User", email: "")
    public var teams: [Team] = []
    public var spaces: [Space] = []
    public var selectedSpaceId: String?
    public var messagesBySpace: [String: [Message]] = [:]
    public var drafts: [String: String] = [:]
    public var replyingTo: Message?
    public private(set) var editingMessage: Message?
    public var editText = ""
    public var attachments: [String: URL] = [:]
    public private(set) var sending = Set<String>()
    public private(set) var loading = Set<String>()
    private var hasEarlier = Set<String>()
    private var loaded = Set<String>()
    private static let pageSize = 100
    public private(set) var favorites = Set<String>()
    public private(set) var muted = Set<String>()
    public private(set) var pinned = Set<String>()
    public var meetings: [Meeting] = []
    public var activeCall: CallSession?
    public private(set) var startingCall = false
    public var canStartCall: Bool { activeCall == nil && !startingCall }
    public var incomingCall: CallSession?
    public private(set) var recentCalls: [RecentCall] = []
    public var isCallMinimized = false
    public var searchResults: [Message] = []
    public private(set) var connectionStatus = ConnectionStatus.connecting
    public var errorBanner: String?

    private var backend: any WebexBackend
    private var cache: CacheStore
    public private(set) var hasKeychainToken = false
    private let directory: URL
    private var accountFile: URL { directory.appending(path: "account.json") }
    @ObservationIgnored private var eventTask: Task<Void, Never>?

    public init(backend: (any WebexBackend)? = nil, cache: CacheStore? = nil, directory: URL = CacheStore.directory) {
        self.directory = directory
        self.backend = backend ?? DemoBackend()
        self.cache = cache ?? (try! CacheStore())
    }

    deinit { eventTask?.cancel() }

    public var selectedSpace: Space? {
        spaces.first { $0.id == selectedSpaceId }
    }

    public var canLoadEarlier: Bool {
        guard let id = selectedSpaceId else { return false }
        return hasEarlier.contains(id)
    }

    public var currentMessages: [Message] {
        guard let id = selectedSpaceId else { return [] }
        return messagesBySpace[id] ?? []
    }

    public var matchingSpaces: [Space] {
        spaces.filter { space in
            if tab == .direct && space.kind != .direct { return false }
            if tab == .spaces && space.kind == .direct { return false }
            return switch filter {
            case .all: true
            case .unread: space.unreadCount > 0
            case .favorites: favorites.contains(space.id)
            case .drafts: drafts[space.id]?.trimmed.isEmpty == false
            case .muted: muted.contains(space.id)
            }
        }
    }

    public var unreadCount: Int {
        spaces.reduce(0) { muted.contains($1.id) ? $0 : $0 + $1.unreadCount }
    }

    public func favorite(_ roomId: String) {
        favorites.formSymmetricDifference([roomId])
        cache.mark("favorite", id: roomId, enabled: favorites.contains(roomId))
    }

    public func mute(_ roomId: String) {
        muted.formSymmetricDifference([roomId])
        cache.mark("mute", id: roomId, enabled: muted.contains(roomId))
    }

    public func pin(_ message: Message) {
        pinned.formSymmetricDifference([message.id])
        cache.mark("pin", id: message.id, enabled: pinned.contains(message.id))
    }

    public func pins(in roomId: String) -> [Message] {
        cache.pinnedMessages(roomId: roomId)
    }

    public func bootstrap(forceDemo: Bool = false) async {
        guard eventTask == nil else { return }
        if forceDemo {
            if mode == .demo { await startSession() } else { await switchToDemo() }
            return
        }
        let environment = ProcessInfo.processInfo.environment["WEBEX_ACCESS_TOKEN"]
        guard let token = environment ?? KeychainToken.load() else {
            await startSession()
            return
        }
        hasKeychainToken = environment == nil
        guard await !connectLive(token: token, persistToken: false) else { return }
        let failure = errorBanner
        await startSession()
        errorBanner = failure
    }

    public func switchToDemo() async {
        do {
            cache = try CacheStore()
            backend = DemoBackend()
            await startSession()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    @discardableResult
    public func connectLive(token: String, persistToken: Bool = true) async -> Bool {
        guard !token.trimmed.isEmpty else {
            errorBanner = "Paste a valid Webex access token."
            return false
        }
        return await connect(WebexAPI(token: token.trimmed), persistToken: persistToken)
    }

    func connect(_ api: WebexAPI, persistToken: Bool) async -> Bool {
        let previous = cache
        do {
            let user: Person
            var offline = false
            do {
                user = try await api.me()
            } catch let error as URLError where !persistToken && error.isOffline {
                guard let saved = CachedAccount.load(from: accountFile, token: api.token) else { throw error }
                user = saved
                offline = true
            }
            guard cache === previous else { return false }
            let next = try CacheStore(path: CacheStore.defaultPath(accountId: user.id, directory: directory))
            if persistToken {
                guard KeychainToken.save(api.token) else {
                    throw WebexError.invalidInput("Couldn’t save the Webex token to Keychain.")
                }
                hasKeychainToken = true
            }
            if !offline {
                let profile = CachedAccount(user: user, token: api.token)
                try? JSONEncoder().encode(profile).write(to: accountFile, options: .atomic)
            }
            cache = next
            backend = api
            await startSession(user: user, offline: offline)
            return true
        } catch {
            if cache === previous { errorBanner = error.localizedDescription }
            return false
        }
    }

    public func signOut() async {
        guard !hasKeychainToken || KeychainToken.delete() else {
            errorBanner = "Couldn’t remove the Webex token from Keychain."
            return
        }
        hasKeychainToken = false
        try? FileManager.default.removeItem(at: accountFile)
        await switchToDemo()
    }

    public func syncAll(user: Person? = nil) async {
        errorBanner = nil
        let session = cache
        async let groups = perform { try await $0.listTeams() }
        async let schedule = perform { try await $0.listMeetings() }
        async let rooms = perform { try await $0.listSpaces() }

        if let user { me = user }
        else if let profile = await perform({ try await $0.me() }) { me = profile }
        if let rooms = await rooms, session === cache {
            apply(rooms)
            if connectionStatus != .polling { connectionStatus = mode == .demo ? .demo : .connected }
            if let id = selectedSpaceId { await loadMessages(for: id) }
        }
        if let groups = await groups, session === cache, groups != teams {
            teams = groups
            cache.saveTeams(teams)
        }
        if let schedule = await schedule, session === cache, schedule != meetings {
            meetings = schedule
            cache.saveMeetings(meetings)
        }
    }

    private func apply(_ rooms: [Space]) {
        let previous = Dictionary(spaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let refreshed = rooms.compactMap { room -> Space? in
            guard seen.insert(room.id).inserted else { return nil }
            guard let old = previous[room.id] else { return room }
            var space = room
            if room.members.isEmpty { space.members = old.members }
            space.unreadCount = old.unreadCount
            if room.lastActivity > old.lastActivity {
                loaded.remove(room.id)
                if !isReading(room.id) { space.unreadCount += 1 }
            }
            return space
        }
        if spaces != refreshed {
            spaces = refreshed
            cache.saveSpaces(spaces)
        }
        if selectedSpace == nil { selectedSpaceId = spaces.first?.id }
        if let id = selectedSpaceId, isReading(id) { markRead(id) }
    }

    private func isReading(_ id: String) -> Bool {
        id == selectedSpaceId && (section == .messaging || section == .teams && selectedSpace?.kind == .channel) && (activeCall == nil || isCallMinimized)
    }

    public func markRead(_ id: String, unread: Bool = false) {
        guard let index = spaces.firstIndex(where: { $0.id == id }), (spaces[index].unreadCount > 0) != unread else { return }
        spaces[index].unreadCount = unread ? 1 : 0
        cache.saveSpaces([spaces[index]], replacingAll: false)
    }

    public func navigate(_ destination: NavSection) async {
        await visit(Visit(section: destination, room: selectedSpaceId))
    }

    public func selectSpace(_ space: Space, inTeams: Bool = false) async {
        await visit(Visit(section: inTeams ? .teams : .messaging, room: space.id))
    }

    public func stepBack() async {
        guard let last = back.popLast() else { return }
        forward.append(current)
        await visit(last, recording: false)
    }

    public func stepForward() async {
        guard let next = forward.popLast() else { return }
        back.append(current)
        await visit(next, recording: false)
    }

    private func visit(_ destination: Visit, recording: Bool = true) async {
        if recording && current != destination {
            back.append(current)
            forward.removeAll()
        }
        section = destination.section
        history = nil
        if activeCall != nil { isCallMinimized = true }
        guard section == .messaging || section == .teams else { return }
        let id = destination.room ?? selectedSpaceId
        let available = section == .teams ? spaces.filter { $0.kind == .channel } : spaces
        guard let room = available.first(where: { $0.id == id }) ?? available.first else { return }
        if selectedSpaceId != room.id {
            selectedSpaceId = room.id
            beginEditing(nil)
            revealMessageId = nil
        }
        if tab != .all && (tab == .direct) != (room.kind == .direct) { tab = .all }
        markRead(room.id)
        if !loaded.contains(room.id) { await loadMessages(for: room.id) }
    }

    public func reveal(_ message: Message) async {
        guard let space = spaces.first(where: { $0.id == message.roomId }) else { return }
        await selectSpace(space)
        guard selectedSpaceId == space.id else { return }
        if currentMessages.contains(where: { $0.id == message.id }) {
            revealMessageId = message.id
        } else {
            browse(around: message)
        }
    }

    public func browse(around message: Message?) {
        guard let message else {
            history = nil
            revealMessageId = nil
            return
        }
        let older = cache.loadMessages(roomId: message.roomId, before: message, limit: 25)
        let newer = cache.loadMessages(roomId: message.roomId, after: message, limit: 25)
        history = (older + [message] + newer, message.id)
        revealMessageId = message.id
    }

    public func loadMessages(for roomId: String, earlier: Bool = false) async {
        guard loading.insert(roomId).inserted else { return }
        let session = cache
        defer { if session === cache { loading.remove(roomId) } }
        if messagesBySpace[roomId] == nil {
            messagesBySpace[roomId] = cache.loadMessages(roomId: roomId, limit: Self.pageSize)
        }
        let previous = messagesBySpace[roomId] ?? []
        let before = earlier ? previous.first : nil
        let page = connectionStatus == .offline ? nil : await perform {
            try await $0.listMessages(roomId: roomId, before: before?.id, max: Self.pageSize)
        }
        guard session === cache else { return }
        let batch = page ?? cache.loadMessages(roomId: roomId, before: before, limit: Self.pageSize)
        if batch.count == Self.pageSize { hasEarlier.insert(roomId) } else { hasEarlier.remove(roomId) }
        if page != nil { loaded.insert(roomId) }

        let current = messagesBySpace[roomId] ?? []
        if earlier {
            let ids = Set(current.map(\.id))
            let older = batch.filter { !ids.contains($0.id) }
            messagesBySpace[roomId] = older + current
            if page != nil { cache.saveMessages(older) }
            return
        }
        guard page != nil, batch != current else { return }

        let old = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
        let ids = Set(batch.map(\.id))
        let oldest = batch.count == Self.pageSize ? batch.first?.created : nil
        var merged = current.filter { message in
            if ids.contains(message.id) { return false }
            if old[message.id] == nil || message.created < (oldest ?? .distantPast) { return true }
            cache.deleteMessage(id: message.id)
            return false
        }
        merged += batch
        messagesBySpace[roomId] = merged.sorted { $0.created < $1.created }
        cache.saveMessages(batch.filter { old[$0.id] != $0 })
    }

    public func updateDraft(_ text: String, for roomId: String) {
        guard drafts[roomId] != text else { return }
        drafts[roomId] = text.isEmpty ? nil : text
        cache.saveDraft(roomId: roomId, text: text)
    }

    public func beginEditing(_ message: Message?) {
        editingMessage = message
        editText = message?.text ?? ""
        replyingTo = nil
    }

    public func download(_ url: URL) async -> Download? {
        await perform { try await $0.download(url) }
    }

    public func submitComposer() async {
        guard let roomId = selectedSpaceId, !sending.contains(roomId) else { return }
        let text = editingMessage == nil ? drafts[roomId] ?? "" : editText
        let file = editingMessage == nil ? attachments[roomId] : nil
        guard !text.trimmed.isEmpty || file != nil else { return }
        let session = cache
        sending.insert(roomId)
        defer { if session === cache { sending.remove(roomId) } }

        if let editing = editingMessage {
            if await editMessage(editing, newText: text.trimmed), editingMessage == editing, text == editText {
                beginEditing(nil)
            }
            return
        }

        let reply = replyingTo
        let parent = reply?.parentId ?? reply?.id
        guard let sent = await perform({
            try await $0.sendMessage(to: .space(roomId), text: text.trimmed, parentId: parent, file: file)
        }) else { return }
        if selectedSpaceId == roomId { history = nil }
        appendMessage(sent)
        if drafts[roomId] == text { updateDraft("", for: roomId) }
        if file != nil && attachments[roomId] == file { attachments[roomId] = nil }
        if replyingTo == reply { replyingTo = nil }
    }

    @discardableResult
    public func editMessage(_ message: Message, newText: String) async -> Bool {
        guard message.personId == me.id, !newText.trimmed.isEmpty, let updated = await perform({
            try await $0.editMessage(id: message.id, roomId: message.roomId, text: newText)
        }) else { return false }
        await handle(.messageUpdated(updated))
        return true
    }

    public func deleteMessage(_ message: Message) async {
        guard message.personId == me.id, await perform({
            try await $0.deleteMessage(id: message.id, roomId: message.roomId)
        }) != nil else { return }
        await handle(.messageDeleted(id: message.id, roomId: message.roomId))
    }

    private func perform<T>(_ action: (any WebexBackend) async throws -> T) async -> T? {
        let session = cache
        do {
            let value = try await action(backend)
            return session === cache ? value : nil
        } catch {
            guard session === cache, !Task.isCancelled else { return nil }
            if let error = error as? URLError, error.isOffline {
                connectionStatus = .offline
            } else {
                if case WebexError.unauthorized = error { connectionStatus = .signIn }
                errorBanner = error.localizedDescription
            }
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
              let message = await perform({ try await $0.sendMessage(to: .email(email), text: text.trimmed, parentId: nil, file: nil) })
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

    @discardableResult
    public func createMeeting(_ plan: MeetingPlan, joinImmediately: Bool = false) async -> Bool {
        guard !plan.title.isEmpty, plan.start < plan.end, plan.invitees.allSatisfy(\.isEmail),
              !joinImmediately || canStartCall else { return false }
        let session = cache
        if joinImmediately { startingCall = true }
        defer { if joinImmediately && session === cache { startingCall = false } }
        guard let meeting = await perform({ try await $0.createMeeting(plan) }) else { return false }
        await handle(.meetingUpdated(meeting))
        if joinImmediately, let call = await perform({ try await $0.joinMeeting(meeting, video: true) }) {
            activeCall = call
            isCallMinimized = false
        }
        return true
    }

    public func deleteMeeting(_ meeting: Meeting) async {
        guard await perform({ try await $0.deleteMeeting(id: meeting.id) }) != nil else { return }
        meetings.removeAll { $0.id == meeting.id }
        cache.saveMeetings(meetings)
    }

    public func startCall(in space: Space, video: Bool) async {
        await start { try await $0.startCall(space: space, video: video) }
    }

    public func joinLink(_ url: URL) {
        guard url.isWebexMeeting, canStartCall else { return }
        activeCall = CallSession(title: "Webex meeting", kind: .meeting, webLink: url)
        isCallMinimized = false
    }

    public func joinMeeting(_ meeting: Meeting, video: Bool) async {
        await start { try await $0.joinMeeting(meeting, video: video) }
    }

    private func start(_ action: (any WebexBackend) async throws -> CallSession) async {
        guard canStartCall else { return }
        let session = cache
        startingCall = true
        defer { if session === cache { startingCall = false } }
        guard let call = await perform(action) else { return }
        activeCall = call
        isCallMinimized = false
    }

    public func acceptIncomingCall(video: Bool) {
        guard canStartCall, var call = incomingCall else { return }
        call.isVideoOn = video
        call.kind = video ? .video : .audio
        call.incoming = true
        call.startedAt = .now
        incomingCall = nil
        activeCall = call
        isCallMinimized = false
    }

    public func declineIncomingCall() {
        if let incomingCall { record(incomingCall, declined: true) }
        incomingCall = nil
    }

    private func record(_ call: CallSession, declined: Bool = false) {
        let recent = RecentCall(call, declined: declined)
        recentCalls.insert(recent, at: 0)
        cache.record(recent)
    }

    public func clearCallHistory() {
        recentCalls.removeAll()
        cache.clearCalls()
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

    public func endCall() {
        if let activeCall { record(activeCall) }
        activeCall = nil
        isCallMinimized = false
    }

    // MARK: - Search & Demo Helpers

    public func search(_ query: String, inRoomOnly: Bool = false) {
        guard !query.trimmed.isEmpty else { searchResults = []; return }
        let ids = Set(spaces.map(\.id))
        searchResults = cache.searchMessages(query: query, roomId: inRoomOnly ? selectedSpaceId : nil)
            .filter { ids.contains($0.roomId) }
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

    private func startSession(user: Person? = nil, offline: Bool = false) async {
        eventTask?.cancel()
        connectionStatus = offline ? .offline : .connecting
        back = []
        forward = []
        section = .messaging
        tab = .all
        filter = .all
        revealMessageId = nil
        history = nil
        errorBanner = nil
        startingCall = false
        activeCall = nil
        incomingCall = nil
        isCallMinimized = false
        editingMessage = nil
        replyingTo = nil
        messagesBySpace = [:]
        attachments = [:]
        loading = []
        sending = []
        loaded = []
        hasEarlier = []
        editText = ""
        search("")
        teams = cache.loadTeams()
        spaces = cache.loadSpaces()
        meetings = cache.loadMeetings()
        recentCalls = cache.recentCalls()
        drafts = cache.loadDrafts()
        favorites = cache.marks("favorite")
        muted = cache.marks("mute")
        pinned = cache.marks("pin")
        selectedSpaceId = spaces.first?.id
        if let id = selectedSpaceId {
            let messages = cache.loadMessages(roomId: id, limit: Self.pageSize)
            messagesBySpace[id] = messages
            if messages.count == Self.pageSize { hasEarlier.insert(id) }
        }
        let session = cache
        if let user, offline {
            me = user
        } else {
            await syncAll(user: user)
        }
        guard cache === session else { return }

        let stream = backend.events()
        eventTask = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { return }
                await self.handle(event)
            }
        }
    }

    func handle(_ event: WebexEvent) async {
        switch event {
        case .messageReceived(let msg):
            appendMessage(msg)
        case .messageUpdated(let msg):
            if let index = history?.messages.firstIndex(where: { $0.id == msg.id }) { history?.messages[index] = msg }
            if let idx = messagesBySpace[msg.roomId]?.firstIndex(where: { $0.id == msg.id }) {
                messagesBySpace[msg.roomId]?[idx] = msg
            }
            cache.saveMessages([msg])
        case .messageDeleted(let id, let roomId):
            if history?.anchor == id { history = nil }
            history?.messages.removeAll { $0.id == id }
            if replyingTo?.id == id { replyingTo = nil }
            if editingMessage?.id == id { beginEditing(nil) }
            messagesBySpace[roomId]?.removeAll { $0.id == id }
            if pinned.remove(id) != nil { cache.mark("pin", id: id, enabled: false) }
            cache.deleteMessage(id: id)
        case .activity(let room, let deleted):
            guard let space = spaces.first(where: { $0.id == room || $0.id.webexResourceId == room }) else {
                await handle(.refresh)
                return
            }
            let id = space.id
            if let deleted, let message = messagesBySpace[id]?.first(where: {
                $0.id == deleted || $0.id.webexResourceId == deleted
            }) {
                await handle(.messageDeleted(id: message.id, roomId: id))
                return
            }
            let session = cache
            await loadMessages(for: id)
            guard session === cache, let latest = messagesBySpace[id]?.last,
                  var current = spaces.first(where: { $0.id == id }), latest.created > current.lastActivity else { return }
            if !isReading(id) && latest.personId != me.id { current.unreadCount += 1 }
            current.lastActivity = latest.created
            upsertSpace(current)
        case .refresh:
            if connectionStatus == .signIn { return }
            if connectionStatus == .offline {
                if let profile = await perform({ try await $0.me() }) {
                    connectionStatus = .polling
                    await syncAll(user: profile)
                }
                return
            }
            guard let rooms = await perform({ try await $0.listSpaces() }) else { return }
            apply(rooms)
            if let id = selectedSpaceId, !loaded.contains(id) { await loadMessages(for: id) }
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
            if canStartCall { incomingCall = call }
        case .connection(let status):
            if connectionStatus == .offline && status == .connected {
                await syncAll()
            } else if connectionStatus != .offline && connectionStatus != .signIn {
                connectionStatus = status
            }
        }
    }

    private func appendMessage(_ message: Message) {
        let roomId = message.roomId
        guard messagesBySpace[roomId]?.contains(where: { $0.id == message.id }) != true else { return }
        messagesBySpace[roomId, default: []].append(message)
        cache.saveMessages([message])

        guard var space = spaces.first(where: { $0.id == roomId }) else { return }
        if !isReading(roomId) && message.personId != me.id {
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
