import Foundation
import Testing
@testable import WebexCore

@MainActor
struct ConversationTests {
    private let server: ConversationServer
    private let keys: KMSClient
    private let roomId = Data("ciscospark://eu/ROOM/r1".utf8).base64EncodedString()
    private let me = Person(id: .webexPerson("me"), displayName: "Me", email: "")

    init() async throws {
        server = try ConversationServer()
        keys = try await server.api.services.keys()
        await keys.socket(connected: true)
    }

    @Test func redirectedKeyIsSharedAndCached() async throws {
        async let first = keys.key("kms://redirect")
        async let second = keys.key("kms://redirect")
        let values = try await [first, second, keys.key("kms://redirect")]
        #expect(values.map(\.k) == Array(repeating: server.room.k, count: 3))
        #expect(server.requests == ["create", "kms://redirect", "kms://room"])
    }

    @Test func disconnectReleasesPendingRequestAndAllowsRetry() async throws {
        await #expect(throws: WebexError.self) { try await keys.key("kms://disconnect") }
        await keys.socket(connected: true)
        #expect(try await keys.key("kms://disconnect").k == server.room.k)
        #expect(server.requests == ["create", "kms://disconnect", "kms://disconnect"])
    }

    @Test func refusedKeyDoesNotHideOtherFilesOrReactions() async throws {
        let info = try await server.api.info(roomId: roomId, withTitle: true)
        #expect(info.title == "Studio")
        #expect(info.people == [me])
        #expect(info.seen[me.id] == WebexDate.parse("2026-01-02T03:04:05Z"))

        let details = try await server.api.details(roomId: roomId, from: .distantPast)
        #expect(details.count == 1)
        let item = try #require(details[roomId.webexMessageId("m1")])
        #expect(item.files.map(\.name) == ["Webex file", "Notes.txt"])
        #expect(item.files.map(\.size) == [12, 48])
        #expect(item.reactions == [Reaction(name: "heart", count: 2, people: [me.id], ownId: "heart-id")])
        #expect(server.requests == ["create", "kms://room", "kms://denied", "kms://parent"])
    }

    @Test func typingGoesToTheRoomsConversationService() async throws {
        try await server.api.typing(true, in: roomId)
        try await server.api.typing(false, in: roomId)
        #expect(server.posts.map(\.eventType) == ["status.start_typing", "status.stop_typing"])
        #expect(server.posts.map(\.conversationId) == ["r1", "r1"])
    }

    @Test func reactionUsesRoomKeyAndParentSignature() async throws {
        let message = Message(id: roomId.webexMessageId("m1"), roomId: roomId, personId: "p", personName: "",
                              personEmail: "", text: "Hello")
        let id = try await server.api.react(with: "heart", to: message, by: me)
        #expect(id == "heart-id")
        let add = try #require(server.posts.first)
        #expect(add.parent == ["type": "reaction", "id": "m1"])
        #expect(add.actor.id == "me")
        #expect(add.encryptionKeyUrl == "kms://room")
        #expect(add.target.kmsResourceObjectUrl == "kms://resource")
        #expect(try server.room.decrypt(#require(add.object.displayName.string)) == "heart")
        #expect(try server.room.decrypt(#require(add.object.modifier.string)) == "yellow")
        #expect(add.object.hmac.string == server.parent.reactionHMAC(parent: "m1", name: "heart"))
        #expect(add.object.modifierHmac.string == server.parent.reactionHMAC(parent: "m1", name: "heartyellow"))

        try await server.api.removeReaction(id, from: message, by: me)
        try await server.api.acknowledge(message, by: me)
        #expect(server.posts.map(\.verb) == ["add", "delete", "acknowledge"])
        #expect(server.posts.dropFirst().map(\.object.id) == ["heart-id", "m1"])
    }
}
