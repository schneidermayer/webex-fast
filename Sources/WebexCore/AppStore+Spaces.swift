import Foundation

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
    case publicSpaces = "Public"

    func includes(_ space: Space) -> Bool {
        switch self {
        case .all: true
        case .direct: space.kind == .direct
        case .spaces: space.kind != .direct
        case .publicSpaces: space.isPublic
        }
    }
}

public enum SpaceFilter: String, CaseIterable, Sendable {
    case all = "All messages"
    case unread = "Unread"
    case favorites = "Favorites"
    case drafts = "Drafts"
    case muted = "Muted"
}

extension AppStore {
    struct Visit: Equatable {
        let section: NavSection
        let room: String?
    }
    private var current: Visit { Visit(section: section, room: selectedSpaceId) }
    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    public var selectedSpace: Space? {
        spaces.first { $0.id == selectedSpaceId }
    }

    public var matchingSpaces: [Space] {
        spaces.filter { space in
            guard tab.includes(space) else { return false }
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
        cache.mark("favorite", id: roomId, enabled: favorites.toggle(roomId))
    }

    public func mute(_ roomId: String) {
        let isMuted = muted.toggle(roomId)
        cache.mark("mute", id: roomId, enabled: isMuted)
        if isMuted { onRead?(roomId) }
    }

    /// Returns the rooms with new activity to catch up on, with their latest activity date.
    @discardableResult
    func apply(_ rooms: [Space]) -> [String: Date] {
        let previous = Dictionary(spaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var active: [String: Date] = [:]
        let refreshed = rooms.compactMap { room -> Space? in
            guard seen.insert(room.id).inserted else { return nil }
            guard let old = previous[room.id] else { return room }
            var space = room
            if room.members.isEmpty { space.members = old.members }
            if room.title == Space.untitled { space.title = old.title }
            space.unreadCount = old.unreadCount
            if room.lastActivity.isAfter(old.lastActivity) {
                loaded.remove(room.id)
                // At launch, count without loading every room; later, let the latest message decide.
                if connectionStatus == .connecting {
                    if !isReading(room.id) { space.unreadCount += 1 }
                } else {
                    space.lastActivity = old.lastActivity
                    active[room.id] = room.lastActivity
                }
            }
            return space
        }
        guard spaces != refreshed else { return active }
        for id in previous.keys where !seen.contains(id) {
            loaded.remove(id)
            loadedMembers.remove(id)
            attachments[id] = nil
            cache.deleteSpace(id: id)
            onRead?(id)
        }
        searchResults.removeAll { !seen.contains($0.roomId) }
        spaces = refreshed
        cache.saveSpaces(refreshed.filter { previous[$0.id] != $0 })
        if selectedSpace == nil {
            let next = section == .teams ? spaces.first { $0.kind == .channel } : matchingSpaces.first
            openRoom((next ?? spaces.first)?.id)
            if let space = selectedSpace {
                if !tab.includes(space) { tab = .all }
                if isReading(space.id) { markRead(space.id) }
            }
        }
        return active
    }

    func isReading(_ id: String) -> Bool {
        let chat = section == .messaging || section == .teams && selectedSpace?.kind == .channel
        return isFrontmost && viewingMessages && chat && selectedSpaceId == id && (activeCall == nil || isCallMinimized)
    }

    func received(_ message: Message, in space: inout Space) {
        guard !isReading(space.id) else { return }
        space.unreadCount += 1
        guard connectionStatus != .connecting, !muted.contains(space.id) || message.mentions(me) else { return }
        onUnread?(space, message)
    }

    /// Catches up on rooms with new activity in parallel.
    func catchUp(_ active: [String: Date]) async {
        await withDiscardingTaskGroup { group in
            for (id, date) in active { group.addTask { await self.catchUp(id, until: date) } }
        }
    }

    /// Loads a room with new activity and counts its latest message if someone else sent it since.
    func catchUp(_ id: String, until activity: Date = .distantPast) async {
        let session = cache
        let latest = await loadMessages(for: id)
        guard session === cache, var space = spaces.first(where: { $0.id == id }) else { return }
        if let latest, latest.created.isAfter(space.lastActivity) && latest.personId != me.id { received(latest, in: &space) }
        // A room that is already loading still moves to its place in the list.
        space.lastActivity = max(space.lastActivity, latest?.created ?? .distantPast, activity)
        upsertSpace(space)
    }

    public func markRead(_ id: String, unread: Bool = false) {
        guard let index = spaces.firstIndex(where: { $0.id == id }), (spaces[index].unreadCount > 0) != unread else { return }
        spaces[index].unreadCount = unread ? 1 : 0
        if unread { keptUnread.insert(id) } else { keptUnread.remove(id) }
        cache.mark("unread", id: id, enabled: unread)
        if !unread { onRead?(id) }
        cache.setUnreadCount(spaces[index].unreadCount, roomId: id)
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
        if selectedSpaceId != room.id { openRoom(room.id) }
        if !tab.includes(room) { tab = .all }
        if filter != .all && !matchingSpaces.contains(where: { $0.id == room.id }) { filter = .all }
        let unread = room.unreadCount
        noteUnread(unread)
        markRead(room.id)
        refreshDetails()
        guard !loaded.contains(room.id) else { return await sendReceipt() }
        await loadMessages(for: room.id)
        // The cache may lack the newest messages until they load.
        if selectedSpaceId == room.id { noteUnread(unread) }
    }

    func openRoom(_ id: String?) {
        selectedSpaceId = id
        unreadSince = nil
        beginEditing(nil)
        quotedMessage = nil
        revealMessageId = nil
        history = nil
        currentMessages = id.map { cache.loadMessages(roomId: $0, limit: Self.pageSize) } ?? []
        canLoadEarlier = currentMessages.count == Self.pageSize
    }

    public func createTeam(name: String) async -> Team? {
        guard !name.trimmed.isEmpty, let team = await perform({ try await $0.createTeam(name: name.trimmed) }) else {
            return nil
        }
        teams.append(team)
        cache.saveTeams(teams)
        return team
    }

    public func createSpace(title: String, teamId: String? = nil, inviteEmail: String = "",
                            publicDescription: String? = nil) async -> Bool {
        let email = inviteEmail.trimmed
        let description = publicDescription?.trimmed
        guard !title.trimmed.isEmpty, email.isEmpty || email.isEmail,
              description == nil || (teamId == nil && description?.isEmpty == false),
              let space = await perform({
                  try await $0.createSpace(title: title.trimmed, teamId: teamId, publicDescription: description)
              })
        else { return false }
        let session = cache
        upsertSpace(space)
        loaded.insert(space.id)
        await selectSpace(space)
        if session === cache && !email.isEmpty { await invite(email, to: space.id) }
        return true
    }

    public func discoverSpaces() async -> [Space] {
        await perform { try await $0.publicSpaces() } ?? []
    }

    public func join(_ space: Space) async -> Bool {
        guard space.isPublic, !spaces.contains(where: { $0.id == space.id }),
              let membership = await perform({ try await $0.invite(email: me.email, roomId: space.id) }) else { return false }
        var joined = space
        joined.members.append(membership)
        upsertSpace(joined)
        await selectSpace(joined)
        return true
    }

    public func updateSpace(_ space: Space, title: String, makePrivate: Bool = false) async {
        let title = title.trimmed
        guard space.kind != .direct, !title.isEmpty, space.title != title || makePrivate && space.isPublic,
              let updated = await perform({
                  try await $0.updateSpace(id: space.id, title: title, makePrivate: makePrivate)
              }), var room = spaces.first(where: { $0.id == space.id }) else { return }
        room.title = updated.title
        room.publicDescription = updated.publicDescription
        if !tab.includes(room) { tab = .all }
        upsertSpace(room)
    }

    public func people(matching query: String) async -> [Person] {
        guard !query.trimmed.isEmpty, connectionStatus != .offline else { return [] }
        let people = await perform { try await $0.people(matching: query.trimmed) } ?? []
        return people.filter { $0.id != me.id }
    }

    public func loadMembers(of roomId: String) async {
        guard connectionStatus != .offline, loadedMembers.insert(roomId).inserted else { return }
        guard let members = await perform({ try await $0.members(roomId: roomId) }) else {
            loadedMembers.remove(roomId)
            return
        }
        guard var room = spaces.first(where: { $0.id == roomId }) else { return }
        room.members = members
        upsertSpace(room)
        await resolve(members.map(\.id))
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

    public func remove(_ member: Person, from roomId: String) async {
        guard let room = spaces.first(where: { $0.id == roomId }), room.kind != .direct,
              room.members.contains(member),
              await perform({ try await $0.remove(member, roomId: roomId) }) != nil else { return }
        if member.id == me.id {
            apply(spaces.filter { $0.id != roomId })
            if let id = selectedSpaceId, !loaded.contains(id) { await loadMessages(for: id) }
        } else if var room = spaces.first(where: { $0.id == roomId }) {
            room.members.removeAll { $0.id == member.id }
            upsertSpace(room)
        }
    }

    func upsertSpace(_ space: Space) {
        if let idx = spaces.firstIndex(where: { $0.id == space.id }) {
            guard spaces[idx] != space else { return }
            spaces.remove(at: idx)
        }
        let index = spaces.firstIndex { $0.lastActivity < space.lastActivity } ?? spaces.endIndex
        spaces.insert(space, at: index)
        cache.saveSpaces([space])
    }
}
