import Foundation
import Testing
@testable import WebexCore

@MainActor
struct ChatTests {
    private let elena = Person(id: "u-elena", displayName: "Elena Novak", email: "")
    private let anna = Person(id: "u-anna", displayName: "Anna", email: "")
    private let annaMaria = Person(id: "u-am", displayName: "Anna Maria", email: "")

    @Test func mentionsBecomeMarkupOnlyForKnownNames() {
        let people = [elena, anna, annaMaria]
        #expect("Hi @Elena Novak and @Anna Maria, @Anna!".mentioning(people)
            == "Hi <@personId:u-elena|Elena Novak> and <@personId:u-am|Anna Maria>, <@personId:u-anna|Anna>!")
        #expect("@All please read".mentioning(people) == "<@all> please read")
        #expect("mail anna@Anna.org, @Annabel, <@all>, @Bob".mentioning(people) == "mail anna@Anna.org, @Annabel, <@all>, @Bob")

        let message = Message(id: "m", roomId: "r", personId: "p", personName: "", personEmail: "",
                              text: "<@personId:u-elena|Elena Novak> and <@all>")
        #expect(message.displayText == "@Elena Novak and @all")
        #expect(message.mentionNames == ["@Elena Novak", "@all"])
        #expect(message.displayText.mentioning(people) == "<@personId:u-elena|Elena Novak> and <@all>")
        // Editing keeps mentions whose label no member matches.
        #expect("Hi @Anna S".mentioning(people, keeping: "Hi <@personEmail:a@b.c|Anna S>") == "Hi <@personEmail:a@b.c|Anna S>")
    }

    @Test func typingEventsNameTheRoomAndPerson() throws {
        func event(_ type: String) throws -> WebexEvent? {
            let frame = #"{"data":{"eventType":"\#(type)","conversationId":"r","actor":{"id":"p"}}}"#
            return try MercuryClient.Frame(Data(frame.utf8)).event
        }
        guard case .typing("r", let person, true) = try event("status.start_typing") else {
            Issue.record("Expected typing"); return
        }
        #expect(person == .webexPerson("p"))
        guard case .typing("r", _, false) = try event("status.stop_typing") else { Issue.record("Expected a stop"); return }
    }

    @Test func mentionsComposeEditAndHighlight() async throws {
        let store = try await demoStore()
        let space = try #require(store.spaces.first { $0.id == "grp-launch" })
        await store.selectSpace(space)
        store.updateDraft("@Elena Novak can you join? @All", for: space.id)
        await store.submitComposer()
        let sent = try #require(store.currentMessages.last)
        #expect(sent.text == "<@personId:u-elena|Elena Novak> can you join? <@all>")
        #expect(!sent.mentions(store.me))

        #expect(store.editLastOwnMessage())
        #expect(store.editText == "@Elena Novak can you join? @all")
        store.editText = "@Lukas Weber instead"
        await store.submitComposer()
        #expect(store.currentMessages.last?.text == "<@personId:u-lukas|Lukas Weber> instead")

        let incoming = Message(id: "x", roomId: space.id, personId: "u-elena", personName: "", personEmail: "",
                               text: "Thanks <@personId:\(store.me.id)|Hannes>")
        #expect(incoming.mentions(store.me))
    }

    @Test func filesGoOneMessageEachWithTextOnTheFirst() async throws {
        let store = try await demoStore()
        let id = try #require(store.selectedSpaceId)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try ["a.txt", "b.txt"].map { name in
            let file = folder.appending(path: name)
            try Data(name.utf8).write(to: file)
            return file
        }
        store.attach(files + [folder, files[0]], to: id)
        #expect(store.attachments[id] == files)
        #expect(store.errorBanner?.contains("up to 100 MB") == true)

        store.updateDraft("Two files", for: id)
        await store.submitComposer()
        let sent = store.currentMessages.suffix(2)
        #expect(sent.map(\.text) == ["Two files", ""])
        #expect(sent.map(\.files) == files.map { [$0] })
        #expect(store.attachments[id]?.isEmpty == true)
        #expect(store.drafts[id] == nil)
    }

    @Test func threadRepliesAreRevealed() async throws {
        let store = try await demoStore()
        let root = try #require(store.currentMessages.first)
        store.replyingTo = root
        store.updateDraft("In the thread", for: root.roomId)
        await store.submitComposer()
        let reply = try #require(store.currentMessages.last)
        #expect(reply.parentId == root.id)
        #expect(store.revealMessageId == reply.id)
    }

    @Test func unreadMessagesAreMarkedWhenTheSpaceOpens() async throws {
        let store = try await demoStore()
        let space = try #require(store.spaces.first { $0.id == "grp-launch" })
        #expect(space.unreadCount == 2)
        await store.selectSpace(space)
        #expect(store.selectedSpace?.unreadCount == 0)
        #expect(store.firstUnread(in: store.currentMessages) == "m-g1")

        await store.selectSpace(try #require(store.spaces.first { $0.id == "dm-lukas" }))
        #expect(store.firstUnread(in: store.currentMessages) == nil)
    }

    @Test func typingShowsUntilTheMessageArrives() async throws {
        let demo = DemoBackend()
        let store = try await demoStore(demo)
        let id = try #require(store.selectedSpaceId)
        await store.handle(.typing(room: id, person: "u-elena", active: true))
        await store.handle(.typing(room: id, person: store.me.id, active: true))
        #expect(store.typing[id]?.keys.sorted() == ["u-elena"])
        await demo.injectIncomingMessage(roomId: id)
        let deadline = ContinuousClock.now + .seconds(1)
        while store.typing[id]?["u-elena"] != nil && .now < deadline { await Task.yield() }
        #expect(store.typing[id]?["u-elena"] == nil)
    }

    @Test func remoteEditsReplaceOnlyThatMessage() async throws {
        let demo = DemoBackend()
        let store = try await demoStore(demo)
        let id = try #require(store.selectedSpaceId)
        let message = try #require(store.currentMessages.first)
        _ = try await demo.editMessage(id: message.id, roomId: id, text: "Changed elsewhere")
        await store.handle(.edited(room: id, message: message.id))
        #expect(store.currentMessages.first?.text == "Changed elsewhere")
        #expect(store.cache.loadMessages(roomId: id).first?.text == "Changed elsewhere")
    }

    @Test func readersSitOnTheLastMessageTheyRead() async throws {
        let store = try await demoStore()
        let start = Date(timeIntervalSince1970: 1000)
        let messages = [("m1", "a"), ("m2", "b"), ("m3", "a")].enumerated().map { index, item in
            Message(id: item.0, roomId: "r", personId: item.1, personName: "", personEmail: "", text: "",
                    created: start.addingTimeInterval(Double(index + 1)))
        }
        for id in ["b", "c", "d", "e"] { store.people[id] = Person(id: id, displayName: id, email: "") }
        store.seen["r"] = ["b": start + 2.5, "c": start + 1.5, "d": start + 5, "e": start, store.me.id: start + 5]
        let readers = store.readers(of: messages).mapValues { $0.map(\.id) }
        #expect(readers == ["m1": ["c"], "m3": ["d"]])
    }
}
