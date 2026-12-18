import Foundation
import Observation

public enum AppMode: Equatable, Sendable {
    case demo
    case live
}

@MainActor
@Observable
public final class AppStore {
    public var mode: AppMode { backend is DemoBackend ? .demo : .live }

    var back: [Visit] = []
    var forward: [Visit] = []
    public internal(set) var section: NavSection = .messaging
    public var tab: SpaceTab = .all
    public var filter: SpaceFilter = .all

    public internal(set) var me = Person(id: "u-local", displayName: "Local User", email: "")
    public internal(set) var presenceMode = PresenceMode.automatic
    public internal(set) var presenceError: String?
    @ObservationIgnored var presenceTask: Task<Void, Never>?
    public internal(set) var teams: [Team] = []
    public internal(set) var spaces: [Space] = []
    public internal(set) var selectedSpaceId: String?
    public internal(set) var favorites = Set<String>()
    public internal(set) var muted = Set<String>()

    public internal(set) var currentMessages: [Message] = []
    public internal(set) var drafts: [String: String] = [:]
    var replies: [String: Message] = [:]
    public var quotedMessage: Message?
    public internal(set) var editingMessage: Message?
    public var editText = ""
    public var attachments: [String: [URL]] = [:]
    @ObservationIgnored var fileInfo: [URL: SharedFile] = [:]
    public internal(set) var sending = Set<String>()
    public internal(set) var loading = Set<String>()
    public internal(set) var canLoadEarlier = false
    /// Messages after this date were unread when the space opened.
    public internal(set) var unreadSince: Date?
    var loaded = Set<String>()
    var loadedMembers = Set<String>()
    static let pageSize = 100
    public internal(set) var pinned = Set<String>()

    public internal(set) var people: [String: Person] = [:]
    var resolved: [String: Date] = [:]
    public internal(set) var details: [String: MessageDetails] = [:]
    public internal(set) var seen: [String: [String: Date]] = [:]
    public internal(set) var pictures: [String: EncryptedImage] = [:]
    /// When each person last started typing, by space.
    public internal(set) var typing: [String: [String: Date]] = [:]
    @ObservationIgnored var typingSent: [String: Date] = [:]
    public var sendsReceipts = false
    /// My changes that the server’s summaries may not include yet.
    @ObservationIgnored var reacted: [String: [String: (ownId: String?, date: Date)]] = [:]
    @ObservationIgnored var acknowledged: [String: String] = [:]
    @ObservationIgnored var detailsTask: Task<Void, Never>?
    @ObservationIgnored var detailsScope = DetailsScope.latest
    @ObservationIgnored var spacesTask: Task<Void, Never>?
    @ObservationIgnored var readersTask: Task<Void, Never>?
    @ObservationIgnored var informed = Set<String>()
    var keptUnread = Set<String>()

    public var revealMessageId: String?
    public internal(set) var history: (messages: [Message], anchor: String)?
    public internal(set) var searchResults: [Message] = []

    public internal(set) var meetings: [Meeting] = []
    public var activeCall: CallSession?
    @ObservationIgnored var native: NativeCall?
    public internal(set) var startingCall = false
    public var canStartCall: Bool { isFree && incomingCall == nil && !startingCall }
    var isFree: Bool { activeCall?.phase.isOver ?? true }
    public var incomingCall: CallSession? {
        didSet { if incomingCall?.id != oldValue?.id { ringingChanged() } }
    }
    @ObservationIgnored var ringTimeout: Task<Void, Never>?
    @ObservationIgnored var silencedCalls = Set<String>()
    var waitingCalls: [URL: CallSession] = [:]
    /// Requests that end a call and must outlive it.
    @ObservationIgnored var farewells: [UUID: Task<Void, Never>] = [:]
    public internal(set) var recentCalls: [RecentCall] = []
    public var isCallMinimized = false

    public private(set) var connectionStatus = ConnectionStatus.connecting
    public var errorBanner: String?
    public var viewingMessages = true
    /// macOS keeps a visible window’s scene active while another app is frontmost.
    @ObservationIgnored public var isFrontmost = true {
        didSet {
            guard isFrontmost, let id = selectedSpaceId, isReading(id) else { return }
            markRead(id)
            Task { await sendReceipt() }
        }
    }
    /// Receives a space with a new unread message from someone else, which mentions me if the space is muted.
    @ObservationIgnored public var onUnread: ((Space, Message) -> Void)?
    @ObservationIgnored public var onRead: ((String) -> Void)?
    @ObservationIgnored public var onMissedCall: ((CallSession) -> Void)?
    /// Receives the ringing call, then `nil` when ringing stops.
    @ObservationIgnored public var onRing: ((CallSession?) -> Void)?

    private var backend: any WebexBackend
    var live: WebexAPI? { backend as? WebexAPI }
    private(set) var cache: CacheStore
    public private(set) var hasKeychainToken = false
    /// Invalidates pending sign-ins on account changes.
    @ObservationIgnored private var accountChanges = 0
    private let directory: URL
    private var accountFile: URL { directory.appending(path: "account.json") }
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var callTask: Task<Void, Never>?

    public init(backend: any WebexBackend = DemoBackend(), cache: CacheStore? = nil,
                directory: URL = CacheStore.directory) throws {
        self.directory = directory
        self.backend = backend
        self.cache = try cache ?? CacheStore()
        open(backend, cache: self.cache)
    }

    deinit {
        eventTask?.cancel()
        callTask?.cancel()
        presenceTask?.cancel()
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
        let connected = if environment == nil, let saved = WebexSession.decode(token) {
            await connect(WebexAPI(login: saved), persistToken: false)
        } else {
            await connectLive(token: token, persistToken: false)
        }
        // Someone may have signed in meanwhile.
        guard !connected, mode == .demo else { return }
        let failure = errorBanner
        await startSession()
        errorBanner = failure
    }

    public func switchToDemo() async {
        do {
            let empty = try CacheStore()
            accountChanges += 1
            open(DemoBackend(), cache: empty)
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

    public func signIn(_ login: WebexLogin, code: String) async throws -> Bool {
        let session = try await WebexLogin.exchange([
            "grant_type": "authorization_code", "code": code,
            "redirect_uri": WebexLogin.redirect, "code_verifier": login.verifier,
        ])
        return try await connect(WebexAPI(login: session), persistToken: true, credential: session.stored)
    }

    /// Shows the cached account at once if this token opened it before.
    func connect(_ api: WebexAPI, persistToken: Bool, credential: String? = nil) async -> Bool {
        func store(for user: Person) throws -> CacheStore {
            try CacheStore(path: CacheStore.defaultPath(accountId: user.id, directory: directory))
        }
        let saved = persistToken ? nil : CachedAccount.load(from: accountFile, token: api.cacheKey)
        let started = accountChanges
        do {
            if let saved { open(api, cache: try store(for: saved), user: saved) }
            let user: Person
            do {
                user = try await api.me()
            } catch let error as URLError where saved != nil && error.isOffline {
                guard accountChanges == started else { return false }
                connectionStatus = .offline
                await startSession()
                return true
            }
            guard accountChanges == started else { return false }
            let next = saved == nil ? try store(for: user) : cache
            if persistToken {
                guard KeychainToken.save(credential ?? api.token) else {
                    throw WebexError.invalidInput("Couldn’t save the Webex token to Keychain.")
                }
                hasKeychainToken = true
            }
            let profile = CachedAccount(user: user, token: api.cacheKey)
            try? JSONEncoder().encode(profile).write(to: accountFile, options: .atomic)
            if saved == nil {
                accountChanges += 1
                open(api, cache: next, user: user)
            }
            await startSession(user: user)
            return true
        } catch {
            guard accountChanges == started else { return false }
            if saved != nil, let empty = try? CacheStore() { open(DemoBackend(), cache: empty) }
            errorBanner = error.localizedDescription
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

    /// Switches accounts and shows what is cached.
    private func open(_ backend: any WebexBackend, cache: CacheStore, user: Person? = nil) {
        eventTask?.cancel()
        callTask?.cancel()
        presenceTask?.cancel()
        releaseCall()
        self.backend = backend
        self.cache = cache
        presenceMode = cache.marks("presence").first.flatMap(PresenceMode.init) ?? .automatic
        presenceError = nil
        if let user { me = user }
        connectionStatus = .connecting
        back = []
        forward = []
        section = .messaging
        tab = .all
        filter = .all
        errorBanner = nil
        startingCall = false
        activeCall = nil
        waitingCalls = [:]
        incomingCall = nil
        isCallMinimized = false
        attachments = [:]
        fileInfo = [:]
        loading = []
        sending = []
        loaded = []
        loadedMembers = []
        searchResults = []
        people = cache.loadPeople()
        resolved = [:]
        details = [:]
        seen = [:]
        pictures = [:]
        typing = [:]
        acknowledged = [:]
        reacted = [:]
        informed = []
        keptUnread = cache.marks("unread")
        readersTask?.cancel()
        detailsTask?.cancel()
        spacesTask?.cancel()
        teams = cache.loadTeams()
        spaces = cache.loadSpaces()
        meetings = cache.loadMeetings()
        recentCalls = cache.recentCalls()
        drafts = cache.loadDrafts()
        replies = drafts.isEmpty ? [:] : cache.draftReplies()
        favorites = cache.marks("favorite")
        muted = cache.marks("mute")
        pinned = cache.marks("pin")
        openRoom(spaces.first?.id)
    }

    /// Catches up with Webex, then follows its events.
    private func startSession(user: Person? = nil) async {
        let session = cache
        if let demo = backend as? DemoBackend {
            let messages = await demo.allMessages
            guard cache === session else { return }
            cache.saveMessages(messages)
        }
        if connectionStatus != .offline { await syncAll(user: user) }
        guard cache === session else { return }

        watchPresence()
        callTask = live.map { observeCalls(of: $0.calls) }
        let stream = backend.events()
        eventTask = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { return }
                await self.handle(event)
            }
        }
        refreshDetails()
        watchSpaces()
    }

    public func syncAll(user: Person? = nil) async {
        errorBanner = nil
        loadedMembers.removeAll()
        let session = cache
        async let groups = perform { try await $0.listTeams() }
        async let schedule = perform { try await $0.listMeetings() }
        async let rooms = perform { try await $0.listSpaces() }

        if let user { me = user }
        else if let profile = await perform({ try await $0.me() }) { me = profile }
        if mode == .demo && presenceMode == .away { me.status = .away }
        if let rooms = await rooms, session === cache {
            let active = apply(rooms)
            if connectionStatus != .polling { connectionStatus = mode == .demo ? .demo : .connected }
            for (id, date) in active { await catchUp(id, until: date) }
            if let id = selectedSpaceId, active[id] == nil { await loadMessages(for: id) }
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

    func handle(_ event: WebexEvent) async {
        switch event {
        case .messageReceived(let msg):
            appendMessage(msg)
        case .activity(let room, let message, let deleted):
            guard let id = space(for: room)?.id else {
                await handle(.refresh)
                return
            }
            if let deleted {
                removeMessage(id.webexMessageId(deleted), from: id)
                return
            }
            if let message {
                let key = id.webexMessageId(message)
                guard !cache.containsMessage(key) else { return }
                if let post = await perform({ try await $0.message(id: key, roomId: id) }) {
                    appendMessage(post)
                }
                return
            }
            await catchUp(id)
        case .details(let room):
            if let id = selectedSpaceId, id.webexResourceId == room || id == room { refreshDetails(.latest) }
        case .edited(let room, let message):
            guard let id = space(for: room)?.id else { return }
            await reload(id.webexMessageId(message), in: id)
        case .typing(let room, let person, let active):
            guard let id = space(for: room)?.id, person != me.id else { return }
            typing[id, default: [:]][person] = active ? .now : nil
        case .seen(let room, let person, let date):
            guard let id = space(for: room)?.id else { return }
            seen[id, default: [:]][person] = max(date, seen[id]?[person] ?? .distantPast)
            if person == me.id { markRead(id) } else if id == selectedSpaceId { refreshReaders() }
        case .refresh:
            loadedMembers.removeAll()
            if connectionStatus == .signIn { return }
            if connectionStatus == .offline {
                if let profile = await perform({ try await $0.me() }) {
                    connectionStatus = .polling
                    await syncAll(user: profile)
                }
                return
            }
            guard let rooms = await perform({ try await $0.listSpaces() }) else { return }
            for (id, date) in apply(rooms) { await catchUp(id, until: date) }
            if let id = selectedSpaceId, !loaded.contains(id) { await loadMessages(for: id) }
        case .incomingCall(let call):
            if canStartCall { incomingCall = call }
        case .connection(let status):
            if connectionStatus == .offline && status == .connected {
                await syncAll()
            } else if connectionStatus != .offline && connectionStatus != .signIn {
                connectionStatus = status
            }
            if status == .connected {
                refreshDetails()
                watchSpaces()
            }
        }
    }

    /// Events name a room by its bare id, the API by an encoded one.
    private func space(for room: String) -> Space? {
        spaces.first { $0.id == room || $0.id.webexResourceId == room }
    }

    /// Suppresses background errors without changing connection status.
    func quietly<T>(_ action: (any WebexBackend) async throws -> T) async -> T? {
        let session = cache
        guard connectionStatus != .offline, let value = try? await action(backend), session === cache else { return nil }
        return value
    }

    func perform<T>(_ action: (any WebexBackend) async throws -> T) async -> T? {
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

    public func triggerDemoIncomingMessage() async {
        guard let demo = backend as? DemoBackend,
              let room = spaces.first(where: { $0.id != selectedSpaceId })?.id ?? selectedSpaceId else { return }
        await demo.injectIncomingMessage(roomId: room)
    }

    public func triggerDemoIncomingCall() async {
        await (backend as? DemoBackend)?.simulateIncomingCall()
    }
}
