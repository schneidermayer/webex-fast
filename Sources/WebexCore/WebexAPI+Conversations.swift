import Foundation

// Reactions, read receipts and previews are missing from the public API.
extension WebexAPI {
    private func conversation(_ roomId: String) async throws -> URL {
        try await services.address(of: "conversation", cluster: roomId.webexCluster)
            .appending(path: "conversations/\(roomId.webexResourceId)")
    }

    public func info(roomId: String, withTitle: Bool) async throws -> SpaceInfo {
        let (room, _) = try await services.send("GET", conversation(roomId), query: [
            "uuidEntryFormat": "true", "personRefresh": "true", "activitiesLimit": "0",
            "participantAckFilter": "all", "includeParticipants": "true",
        ])
        var info = SpaceInfo()
        for person in room.participants.items.array where person["type"] == "PERSON" {
            guard let uuid = (person.entryUUID.string ?? person.id.string) else { continue }
            let id = String.webexPerson(uuid)
            let email = person.emailAddress.string ?? ""
            info.people.append(Person(id: id, displayName: person.displayName.string ?? email, email: email))
            info.seen[id] = person.roomProperties.lastSeenActivityDate.date
        }
        if withTitle, let title = room.displayName.string {
            if let key = room.encryptionKeyUrl.string {
                info.title = try? await services.keys().key(key).decrypt(title)
            } else {
                info.title = title
            }
        }
        if let file = room.avatar.files.items.array.first,
           let uri = room.avatarEncryptionKeyUrl.string, let key = try? await services.keys().key(uri) {
            info.picture = EncryptedImage(file, key: key)
        }
        return info
    }

    /// Pages back to `from`. A future date reads only the newest page.
    public func details(roomId: String, from: Date) async throws -> [String: MessageDetails] {
        let url = try await conversation(roomId).appending(path: "activities")
        var result: [String: MessageDetails] = [:]
        var end: Date?
        for _ in 0..<5 {
            var query = ["limit": "200", "includeChildren": "true", "uuidEntryFormat": "true"]
            if let end { query["maxDate"] = String(Int(end.timeIntervalSince1970 * 1000) + 1) }
            let items = try await services.send("GET", url, query: query).0.items.array
            for activity in items where activity["parent"]["type"] != "edit" {
                guard ["post", "share"].contains(activity.verb), let id = activity.id.string else { continue }
                result[roomId.webexMessageId(id)] = try await details(of: activity)
            }
            guard items.count >= 200, let oldest = items.compactMap(\.published.date).min(), oldest > from,
                  oldest < end ?? .distantFuture else { break }
            end = oldest
        }
        return result
    }

    /// `nil` when Webex refuses this key, so one file or reaction can’t hide the rest.
    private func key(_ uri: String?) async throws -> KMSClient.Key? {
        guard let uri else { return nil }
        do { return try await services.keys().key(uri) } catch let error as WebexServices.Failure where error.isRefusal { return nil }
    }

    private func details(of activity: JSON) async throws -> MessageDetails {
        var details = MessageDetails()
        for file in activity.object.files.items.array {
            let key = try await key(file.encryptionKeyUrl.string ?? activity.encryptionKeyUrl.string)
            details.files.append(SharedFile(
                name: file.displayName.string.flatMap { try? key?.decrypt($0) } ?? "Webex file",
                size: file.fileSize.int, preview: key.flatMap { EncryptedImage(file.image, key: $0) },
                mimeType: file.mimeType.string
            ))
        }
        for (type, own) in [("reactionSummary", false), ("reactionSelfSummary", true)] {
            for child in activity.children.array where child["type"].string == type {
                guard let key = try await key(child.activity.encryptionKeyUrl.string) else { continue }
                for item in child.activity.object.reactions.array {
                    guard let name = item.displayName.string.flatMap({ try? key.decrypt($0) }) else { continue }
                    if !own {
                        let people = item.users.array.compactMap(\.id.string).map { String.webexPerson($0) }
                        details.reactions.append(Reaction(name: name, count: item.count.int ?? people.count, people: people))
                    } else if let index = details.reactions.firstIndex(where: { $0.name == name }) {
                        details.reactions[index].ownId = item.id.string
                    }
                }
            }
        }
        return details
    }

    public func react(with name: String, to message: Message, by person: Person) async throws -> String {
        let url = try await conversation(message.roomId)
        let parent = message.id.webexResourceId
        async let room = services.send("GET", url, query: ["activitiesLimit": "0", "includeParticipants": "false"]).0
        async let original = services.send("GET", url.appending(path: "activities/\(parent)")).0
        guard let uri = try await room.defaultActivityEncryptionKeyUrl.string,
              let parentURI = try await original.encryptionKeyUrl.string else {
            throw WebexError.invalidInput("Reactions aren’t available in this space.")
        }
        let keys = try await services.keys()
        let key = try await keys.key(uri)
        let signer = try await keys.key(parentURI)
        let modifier = "yellow"
        let reaction: JSON = [
            "objectType": "reaction2",
            "displayName": .string(try key.encrypt(name)),
            "hmac": .string(signer.reactionHMAC(parent: parent, name: name)),
            "modifier": .string(try key.encrypt(modifier)),
            "modifierHmac": .string(signer.reactionHMAC(parent: parent, name: name + modifier)),
        ]
        let reply = try await post("add", object: reaction, in: message.roomId, by: person, extra: [
            "parent": ["type": "reaction", "id": .string(parent)], "encryptionKeyUrl": .string(uri),
        ], target: [
            "defaultActivityEncryptionKeyUrl": .string(uri), "kmsResourceObjectUrl": try await room.kmsResourceObjectUrl,
        ])
        guard let id = reply.id.string else { throw URLError(.badServerResponse) }
        return id
    }

    public func removeReaction(_ id: String, from message: Message, by person: Person) async throws {
        try await post("delete", object: ["objectType": "activity", "id": .string(id)], in: message.roomId, by: person)
    }

    public func acknowledge(_ message: Message, by person: Person) async throws {
        let object: JSON = ["objectType": "activity", "id": .string(message.id.webexResourceId)]
        try await post("acknowledge", object: object, in: message.roomId, by: person)
    }

    @discardableResult
    private func post(_ verb: String, object: JSON, in roomId: String, by person: Person,
                      extra: [String: JSON] = [:], target: [String: JSON] = [:]) async throws -> JSON {
        let url = try await conversation(roomId)
        let room: [String: JSON] = [
            "objectType": "conversation", "id": .string(roomId.webexResourceId), "url": .string(url.absoluteString),
        ]
        let activity: [String: JSON] = [
            "objectType": "activity", "verb": .string(verb), "clientTempId": .string(UUID().uuidString.lowercased()),
            "actor": ["objectType": "person", "id": .string(person.id.webexResourceId)],
            "object": object, "target": .object(room.merging(target) { $1 }),
        ]
        return try await services.send("POST", url.appending(path: "activities"), query: ["personRefresh": "true"],
                                       body: .object(activity.merging(extra) { $1 })).0
    }

    func typing(_ active: Bool, in roomId: String) async throws {
        let url = try await services.address(of: "conversation", cluster: roomId.webexCluster).appending(path: "status/typing")
        try await services.send("POST", url, body: [
            "conversationId": .string(roomId.webexResourceId),
            "eventType": .string(active ? "status.start_typing" : "status.stop_typing"),
        ])
    }

    public func image(_ picture: EncryptedImage) async throws -> Data {
        try picture.open(await services.data(picture.url))
    }
}
