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
        if muted.contains(roomId) { onRead?(roomId) }
    }

    func apply(_ rooms: [Space]) {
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
                received(in: &space)
            }
            return space
        }
        if spaces != refreshed {
            spaces = refreshed
            cache.saveSpaces(spaces)
        }
        if selectedSpace == nil { openRoom(spaces.first?.id) }
        if let id = selectedSpaceId, isReading(id) { markRead(id) }
    }

    private func isReading(_ id: String) -> Bool {
        let chat = section == .messaging || section == .teams && selectedSpace?.kind == .channel
        return viewingMessages && chat && selectedSpaceId == id && (activeCall == nil || isCallMinimized)
    }

    func received(in space: inout Space) {
        guard !isReading(space.id) else { return }
        space.unreadCount += 1
        if connectionStatus != .connecting && !muted.contains(space.id) { onUnread?(space) }
    }

    public func markRead(_ id: String, unread: Bool = false) {
        guard let index = spaces.firstIndex(where: { $0.id == id }), (spaces[index].unreadCount > 0) != unread else { return }
        spaces[index].unreadCount = unread ? 1 : 0
        if !unread { onRead?(id) }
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
        if selectedSpaceId != room.id { openRoom(room.id) }
        if tab != .all && (tab == .direct) != (room.kind == .direct) { tab = .all }
        markRead(room.id)
        if !loaded.contains(room.id) { await loadMessages(for: room.id) }
    }

    func openRoom(_ id: String?) {
        selectedSpaceId = id
        beginEditing(nil)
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

    public func createSpace(title: String, teamId: String? = nil, inviteEmail: String = "") async -> Bool {
        let email = inviteEmail.trimmed
        guard !title.trimmed.isEmpty, email.isEmpty || email.isEmail,
              let space = await perform({ try await $0.createSpace(title: title.trimmed, teamId: teamId) })
        else { return false }
        let session = cache
        upsertSpace(space)
        loaded.insert(space.id)
        await selectSpace(space)
        if session === cache && !email.isEmpty { await invite(email, to: space.id) }
        return true
    }

    public func people(matching query: String) async -> [Person] {
        guard !query.trimmed.isEmpty, connectionStatus != .offline else { return [] }
        let people = await perform { try await $0.people(matching: query.trimmed) } ?? []
        return people.filter { $0.id != me.id }
    }

    public func loadMembers(of roomId: String) async {
        guard connectionStatus != .offline, loadedMembers.insert(roomId).inserted else { return }
        guard var members = await perform({ try await $0.members(roomId: roomId) }) else {
            loadedMembers.remove(roomId)
            return
        }
        let session = cache
        if mode == .live, spaces.first(where: { $0.id == roomId })?.kind == .direct,
           let peer = members.firstIndex(where: { $0.id != me.id }), !members[peer].email.isEmpty,
           let profile = await people(matching: members[peer].email).first(where: { $0.id == members[peer].id }) {
            members[peer] = profile
        }
        guard session === cache, var room = spaces.first(where: { $0.id == roomId }) else { return }
        room.members = members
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

    func upsertSpace(_ space: Space) {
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
