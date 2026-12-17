import CryptoKit
import Foundation
import Testing
@testable import WebexCore

@Suite struct DetailsTests {
    private func event(_ activity: String) throws -> WebexEvent? {
        let frame = #"{"data":{"eventType":"conversation.activity","activity":\#(activity)}}"#
        return try MercuryClient.Frame(Data(frame.utf8)).event
    }

    @Test func reactionsAndReceiptsAreNotMessages() throws {
        for activity in [
            #"{"verb":"add","target":{"id":"r"},"object":{"objectType":"reaction2Summary"}}"#,
            #"{"verb":"delete","target":{"id":"r"},"object":{"id":"x","parent":{"type":"reaction","id":"m"}}}"#,
        ] {
            guard case .details("r") = try event(activity) else { Issue.record("Expected details"); return }
        }
        let seen = #"{"verb":"acknowledge","target":{"id":"r"},"actor":{"entryUUID":"p"},"published":"2026-12-17T08:00:00.000Z"}"#
        guard case .seen("r", let person, _) = try event(seen) else { Issue.record("Expected a receipt"); return }
        #expect(person == .webexPerson("p"))
        guard case .activity("r", nil, nil) = try event(#"{"id":"e","verb":"post","target":{"id":"r"},"parent":{"type":"edit","id":"m"}}"#)
        else { Issue.record("Expected a refresh of the room"); return }
        guard case .refresh = try event(#"{"verb":"add","target":{"id":"r"},"object":{"objectType":"person"}}"#)
        else { Issue.record("Expected a refresh"); return }
    }

    @MainActor
    @Test func imagesWithoutThumbnailsUseTheOriginal() async throws {
        let store = try await demoStore()
        let url = try #require(URL(string: "demo://files/Mobile%20layout.png"))
        let file = try #require(await store.attachmentInfo(url))
        #expect(file.preview == nil)
        #expect(file.isImage)
        let data = try #require(await store.previewData(url))
        #expect(data.starts(with: [137, 80, 78, 71]))
        #expect(await store.previewData(URL(fileURLWithPath: "/missing/preview.png")) == nil)
        #expect(store.errorBanner == nil)
    }

    @Test func imagesOpenOnlyWithTheirSecret() throws {
        let content = SymmetricKey(size: .bits256)
        let box = try AES.GCM.seal(Data("image".utf8), using: content, authenticating: Data("aad".utf8))
        let secret: JSON = [
            "enc": "A256GCM", "key": .string(content.bytes.base64URL), "iv": .string(Data(box.nonce).base64URL),
            "aad": "aad", "tag": .string(box.tag.base64URL),
        ]
        let key = KMSClient.Key(k: SymmetricKey(size: .bits256).bytes.base64URL, kid: "k", kty: "oct")
        let file: JSON = [
            "url": "https://files.wbx2.com/1", "width": 4, "height": 3,
            "scr": .string(try key.encrypt(String(decoding: secret.data, as: UTF8.self))),
        ]
        let image = try #require(EncryptedImage(file, key: key))
        #expect(try image.open(box.ciphertext) == Data("image".utf8))
        #expect(throws: (any Error).self) { try image.open(Data("other".utf8)) }
        let other = KMSClient.Key(k: SymmetricKey(size: .bits256).bytes.base64URL, kid: "k", kty: "oct")
        #expect(EncryptedImage(file, key: other) == nil)
    }

    @MainActor
    @Test func readersAppearUnderTheLastMessageTheyRead() async throws {
        let store = try await demoStore()
        let start = Date(timeIntervalSince1970: 1000)
        let messages = (0..<3).map {
            Message(id: "\($0)", roomId: "r", personId: "author", personName: "", personEmail: "", text: "",
                    created: start.addingTimeInterval(Double($0) * 10))
        }
        for id in ["a", "b", "early", "author"] { store.people[id] = Person(id: id, displayName: id, email: "") }
        store.seen["r"] = [
            "a": start.addingTimeInterval(10), "b": start.addingTimeInterval(99), "early": start.addingTimeInterval(-1),
            "author": start.addingTimeInterval(99), store.me.id: start.addingTimeInterval(99),
        ]
        #expect(store.readers(of: messages).mapValues { $0.map(\.id) } == ["1": ["a"], "2": ["b"]])
    }

    @MainActor
    @Test func reactionsToggle() async throws {
        let store = try await demoStore()
        let message = try #require(store.currentMessages.last)
        await store.toggleReaction("heart", on: message)
        #expect(store.details[message.id]?.reactions.contains { $0.name == "heart" && $0.isMine && $0.count == 1 } == true)
        store.merge([message.id: MessageDetails()])
        #expect(store.details[message.id]?.reactions.isEmpty == false)
        await store.toggleReaction("heart", on: message)
        #expect(store.details[message.id]?.reactions.contains { $0.name == "heart" } == false)
        // The server still counts me for a while.
        store.merge([message.id: MessageDetails(reactions: [Reaction(name: "heart", count: 1, people: [store.me.id])])])
        #expect(store.details[message.id]?.reactions.contains { $0.name == "heart" } == false)
        await store.toggleReaction("heart", on: message)
        store.merge([message.id: MessageDetails(reactions: [Reaction(name: "🚀", count: 1, people: ["u-elena"])])])
        #expect(store.details[message.id]?.reactions.map(\.name) == ["🚀", "heart"])
        let found = await DemoBackend().details(roomId: message.roomId, from: .distantPast)
        #expect(found["m-e6"]?.reactions.first?.emoji == "👍")
        #expect(Reaction.name(for: "👍") == "thumbsup")
        #expect(Reaction.name(for: "🚀") == "🚀")
    }

    @MainActor
    @Test func unchangedSpacesStayReadAfterRestart() throws {
        let store = try AppStore()
        for offset in 0..<500 {
            let date = Date(timeIntervalSinceReferenceDate: 787_000_000.123 + Double(offset) * 1234.567)
            store.spaces = [Space(id: "r", title: "Elena", kind: .direct, lastActivity: Date(timeIntervalSince1970: date.timeIntervalSince1970))]
            store.apply([Space(id: "r", title: "Elena", kind: .direct, lastActivity: date)])
            #expect(store.spaces.first?.unreadCount == 0)
        }
    }

    @MainActor
    @Test func departedPeopleKeepTheirConversationTitle() async throws {
        let store = try AppStore()
        store.spaces = [Space(id: "r", title: "Elena", kind: .direct)]
        store.apply([Space(id: "r", title: Space.untitled, kind: .direct)])
        #expect(store.spaces.first?.title == "Elena")
    }
}
