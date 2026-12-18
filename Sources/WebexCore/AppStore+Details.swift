import Foundation

extension AppStore {
    /// The person with the latest known name, photo and status.
    public func profile(_ person: Person) -> Person {
        if person.id == me.id { return me }
        guard let known = people[person.id] else { return person }
        var person = person
        person.displayName = known.displayName
        person.avatar = known.avatar
        if known.status != .unknown { person.status = known.status }
        return person
    }

    public func author(of message: Message) -> Person {
        profile(Person(id: message.personId, displayName: message.personName, email: message.personEmail))
    }

    public func peer(of space: Space) -> Person? {
        space.peer(for: me).map(profile)
    }

    /// A team’s first space has the team’s name in the API and “General” in the Webex apps.
    public func title(of space: Space) -> String {
        space.kind == .channel && teams.first { $0.id == space.teamId }?.name == space.title ? "General" : space.title
    }

    /// Groups readers by the last of the chronological `messages` they read.
    public func readers(of messages: [Message]) -> [String: [Person]] {
        guard let room = messages.first?.roomId, let seen = seen[room] else { return [:] }
        var readers: [String: [Person]] = [:]
        var unread = 0
        for (id, date) in seen.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) where id != me.id {
            while unread < messages.count, !messages[unread].created.isAfter(date) { unread += 1 }
            guard unread > 0, messages[unread - 1].personId != id, let person = people[id] else { continue }
            readers[messages[unread - 1].id, default: []].append(person)
        }
        return readers
    }

    func resolve(_ ids: some Sequence<String>) async {
        let fresh = Date.now.addingTimeInterval(-240)
        let wanted = Set(ids).filter { $0 != me.id && !$0.isEmail && resolved[$0] ?? .distantPast < fresh }
        guard !wanted.isEmpty else { return }
        for id in wanted { resolved[id] = .now }
        guard let found = await quietly({ try await $0.people(ids: wanted.sorted()) }) else {
            for id in wanted { resolved[id] = nil }
            return
        }
        remember(found)
    }

    private func remember(_ found: [Person]) {
        let changed = found.filter { people[$0.id] != $0 }
        guard !changed.isEmpty else { return }
        people.merge(changed.map { ($0.id, $0) }) { $1 }
        cache.savePeople(changed)
    }

    func refreshPeople() async {
        await resolve(Array(spaces.prefix(40).compactMap { $0.peer(for: me)?.id }) + currentMessages.map(\.personId))
    }

    func watchSpaces() {
        spacesTask?.cancel()
        spacesTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.loadSpaceInfo()
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }

    func refreshReaders() {
        readersTask?.cancel()
        readersTask = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            if let id = selectedSpaceId { await resolveReaders(id) }
        }
    }

    private func resolveReaders(_ roomId: String) async {
        await resolve((seen[roomId] ?? [:]).sorted { $0.value > $1.value }.prefix(60).map(\.key))
    }

    public func resumeReading(_ roomId: String) async {
        viewingMessages = true
        markRead(roomId)
        await sendReceipt()
    }

    /// Finds the people, title and picture of recent spaces, which the room list leaves out.
    func loadSpaceInfo() async {
        await refreshPeople()
        for space in spaces.prefix(40) {
            guard !Task.isCancelled else { return }
            if !informed.contains(space.id) { await loadInfo(space.id) }
        }
        await refreshPeople()
    }

    private func loadInfo(_ roomId: String) async {
        let untitled = spaces.first { $0.id == roomId }?.title == Space.untitled
        guard let info = await quietly({ try await $0.info(roomId: roomId, withTitle: untitled) }),
              var space = spaces.first(where: { $0.id == roomId }) else { return }
        informed.insert(roomId)
        let read = (seen[roomId] ?? [:]).merging(info.seen, uniquingKeysWith: max)
        if seen[roomId] != read { seen[roomId] = read }
        if pictures[roomId] != info.picture { pictures[roomId] = info.picture }
        remember(info.people.filter { $0.id != me.id && people[$0.id] == nil })
        // Only the public API includes moderators and membership IDs.
        let joined = Set(space.members.map(\.id)) != Set(info.people.map(\.id))
        let reload = joined && loadedMembers.contains(roomId)
        if joined && !reload { space.members = info.people }
        if untitled, let title = info.title, !title.isEmpty { space.title = title }
        upsertSpace(space)
        // Honor reads on other devices.
        if let read = info.seen[me.id], !space.lastActivity.isAfter(read), !keptUnread.contains(roomId) { markRead(roomId) }
        if reload {
            loadedMembers.remove(roomId)
            await loadMembers(of: roomId)
        }
    }

    /// How much `refreshDetails` reads. Each scope includes the ones before it.
    enum DetailsScope: Comparable {
        /// The newest activities, enough for new reactions and files.
        case latest
        /// Every loaded message.
        case history
        /// Every loaded message, the space and its readers.
        case full
    }

    func refreshDetails(_ scope: DetailsScope = .full) {
        guard let roomId = selectedSpaceId else { return }
        detailsTask?.cancel()
        // Don't lose what a cancelled refresh would have read.
        let scope = max(scope, detailsScope)
        detailsScope = scope
        detailsTask = Task {
            // Several events often arrive together.
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            let messages = currentMessages
            guard let first = messages.first, selectedSpaceId == roomId else {
                detailsScope = .latest
                return
            }
            if scope > .latest {
                async let people: Void = resolve(messages.map(\.personId))
                if scope == .full { await loadInfo(roomId) }
                await people
                await resolveReaders(roomId)
            }
            guard !Task.isCancelled, let found = await quietly({
                try await $0.details(roomId: roomId, from: scope == .latest ? .distantFuture : first.created)
            }), !Task.isCancelled else { return }
            detailsScope = .latest
            merge(found)
            // Retry while Webex catches up with local reactions.
            guard !reacted.isEmpty else { return }
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            refreshDetails(.latest)
        }
    }

    func merge(_ found: [String: MessageDetails]) {
        var found = found
        for (id, changes) in reacted {
            let pending = changes.filter { name, change in
                guard change.date.timeIntervalSinceNow > -120 else { return false }
                guard let reactions = found[id]?.reactions else { return true }
                let reaction = reactions.first { $0.name == name }
                let counted = reaction?.people.contains(me.id) == true
                return change.ownId == nil ? reaction?.isMine == true || counted : reaction?.isMine != true || !counted
            }
            reacted[id] = pending.isEmpty ? nil : pending
            for (name, change) in pending { found[id]?.reactions.set(name, by: me.id, ownId: change.ownId) }
        }
        let changed = found.filter { details[$0.key] != $0.value }
        if !changed.isEmpty { details.merge(changed) { $1 } }
    }

    public func toggleReaction(_ name: String, on message: Message) async {
        let own = details[message.id]?.reactions.first { $0.name == name }?.ownId
        guard own != "" else { return }
        let person = me
        let session = cache
        // Empty until Webex returns the id.
        setReaction(name, on: message.id, ownId: own == nil ? "" : nil)
        let id: String? = await perform {
            if let own {
                try await $0.removeReaction(own, from: message, by: person)
                return own
            }
            return try await $0.react(with: name, to: message, by: person)
        }
        guard session === cache else { return }
        if let id {
            if own == nil { setReaction(name, on: message.id, ownId: id) }
            refreshDetails(.latest)
        } else {
            setReaction(name, on: message.id, ownId: own)
            reacted[message.id]?[name] = nil
        }
    }

    private func setReaction(_ name: String, on messageId: String, ownId: String?) {
        details[messageId, default: MessageDetails()].reactions.set(name, by: me.id, ownId: ownId)
        reacted[messageId, default: [:]][name] = (ownId, .now)
    }

    public func image(_ picture: EncryptedImage) async -> Data? {
        await quietly { try await $0.image(picture) }
    }

    public func sendReceipt() async {
        guard sendsReceipts, let id = selectedSpaceId, isReading(id),
              let last = currentMessages.last(where: { $0.personId != me.id }), acknowledged[id] != last.id,
              last.created.isAfter(seen[id]?[me.id] ?? .distantPast) else { return }
        acknowledged[id] = last.id
        let person = me
        if await quietly({ try await $0.acknowledge(last, by: person) }) == nil, acknowledged[id] == last.id {
            acknowledged[id] = nil
        }
    }
}
