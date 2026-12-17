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

    /// People whose last read message is this one.
    public func readers(of messages: [Message]) -> [String: [Person]] {
        guard let room = messages.first?.roomId, let seen = seen[room] else { return [:] }
        let messages = messages.sorted { $0.created < $1.created }
        var readers: [String: [Person]] = [:]
        for (id, date) in seen.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) where id != me.id {
            guard let message = messages.last(where: { !$0.created.isAfter(date) }), message.personId != id,
                  let person = people[id] else { continue }
            readers[message.id, default: []].append(person)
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

    /// Finds the people, title and picture of recent spaces, which the room list leaves out.
    func loadSpaceInfo() async {
        await refreshPeople()
        for space in spaces.prefix(40) {
            guard !Task.isCancelled else { return }
            if seen[space.id] == nil { await loadInfo(space.id) }
        }
        await refreshPeople()
    }

    private func loadInfo(_ roomId: String) async {
        guard let info = await quietly({ try await $0.info(roomId: roomId) }),
              var space = spaces.first(where: { $0.id == roomId }) else { return }
        seen[roomId] = (seen[roomId] ?? [:]).merging(info.seen, uniquingKeysWith: max)
        if pictures[roomId] != info.picture { pictures[roomId] = info.picture }
        remember(info.people.filter { $0.id != me.id && people[$0.id] == nil })
        if Set(space.members.map(\.id)) != Set(info.people.map(\.id)) { space.members = info.people }
        if space.title == Space.untitled, let title = info.title, !title.isEmpty { space.title = title }
        upsertSpace(space)
        // Read elsewhere, for example on the phone.
        if let read = info.seen[me.id], !space.lastActivity.isAfter(read) { markRead(roomId) }
    }

    func refreshDetails(earlier: Bool = false) {
        guard let roomId = selectedSpaceId else { return }
        detailsTask?.cancel()
        detailsTask = Task {
            // Several events often arrive together.
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            let messages = currentMessages
            guard let first = messages.first, selectedSpaceId == roomId else { return }
            async let people: Void = resolve(messages.map(\.personId))
            if !earlier { await loadInfo(roomId) }
            await people
            await resolve((seen[roomId] ?? [:]).sorted { $0.value > $1.value }.prefix(60).map(\.key))
            guard !Task.isCancelled, let found = await quietly({
                try await $0.details(roomId: roomId, from: first.created)
            }), !Task.isCancelled else { return }
            merge(found)
        }
    }

    func merge(_ found: [String: MessageDetails]) {
        var found = found
        for (id, changes) in reacted {
            guard let reactions = found[id]?.reactions else { continue }
            let pending = changes.filter { name, change in
                let reaction = reactions.first { $0.name == name }
                let signs = [reaction?.isMine == true, reaction?.people.contains(me.id) == true]
                return signs != [change.added, change.added] && change.date.timeIntervalSinceNow > -120
            }
            reacted[id] = pending.isEmpty ? nil : pending
            if !pending.isEmpty { found[id]?.reactions = details[id]?.reactions ?? [] }
        }
        let changed = found.filter { details[$0.key] != $0.value }
        if !changed.isEmpty { details.merge(changed) { $1 } }
    }

    public func toggleReaction(_ name: String, on message: Message) async {
        var reactions = details[message.id]?.reactions ?? []
        let previous = details[message.id]
        let index = reactions.firstIndex { $0.name == name }
        let own = index.flatMap { reactions[$0].ownId }
        guard own != "" else { return }
        if let index, own != nil {
            reactions[index].count -= 1
            reactions[index].ownId = nil
            reactions[index].people.removeAll { $0 == me.id }
            if reactions[index].count < 1 { reactions.remove(at: index) }
        } else if let index {
            reactions[index].count += 1
            reactions[index].ownId = ""
            reactions[index].people.append(me.id)
        } else {
            reactions.append(Reaction(name: name, count: 1, people: [me.id], ownId: ""))
        }
        details[message.id, default: MessageDetails()].reactions = reactions
        reacted[message.id, default: [:]][name] = (own == nil, .now)
        let person = me
        let id: String? = await perform {
            if let own {
                try await $0.removeReaction(own, from: message, by: person)
                return own
            }
            return try await $0.react(with: name, to: message, by: person)
        }
        guard let id else {
            details[message.id] = previous
            reacted[message.id]?[name] = nil
            return
        }
        guard own == nil, let index = details[message.id]?.reactions.firstIndex(where: { $0.name == name }) else { return }
        details[message.id]?.reactions[index].ownId = id
    }

    public func image(_ picture: EncryptedImage) async -> Data? {
        await quietly { try await $0.image(picture) }
    }

    func sendReceipt() async {
        guard sendsReceipts, let id = selectedSpaceId, isReading(id),
              let last = currentMessages.last(where: { $0.personId != me.id }), acknowledged[id] != last.id,
              last.created.isAfter(seen[id]?[me.id] ?? .distantPast) else { return }
        acknowledged[id] = last.id
        let person = me
        _ = await quietly { try await $0.acknowledge(last, by: person) }
    }
}
