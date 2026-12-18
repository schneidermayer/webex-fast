import Foundation
import SQLite3
import Testing
@testable import WebexCore

@MainActor
func demoStore(_ demo: DemoBackend = DemoBackend(), cache: CacheStore? = nil) async throws -> AppStore {
    let store = try AppStore(backend: demo, cache: cache)
    await store.bootstrap(forceDemo: true)
    return store
}

@Suite("WebexCore Tests")
struct WebexCoreTests {
    @Test func historyPagesAndLiteralSearch() throws {
        let cache = try CacheStore()
        let time = Date(timeIntervalSince1970: 123)
        let messages = (0..<5).map {
            Message(id: "m\($0)", roomId: "room", personId: "p", personName: "Paul",
                    personEmail: "", text: "AND OR NOT near \($0)", created: time)
        }
        cache.saveSpaces([Space(id: "room", title: "Test", kind: .group)])
        cache.saveMessages(messages.reversed())
        let latest = cache.loadMessages(roomId: "room", limit: 2)
        #expect(latest == Array(messages.suffix(2)))
        let older = cache.loadMessages(roomId: "room", before: latest.first, limit: 2)
        #expect(older.map(\.id) == ["m1", "m2"])
        #expect(cache.loadMessages(roomId: "room", before: older.first) == [messages[0]])
        #expect(cache.searchMessages(query: "AND OR NOT NEAR 3") == [messages[3]])
        #expect(cache.searchMessages(query: "…()").isEmpty)
    }

    @Test("CacheStore persists spaces, messages, FTS5 search, edits, deletes and drafts")
    func cacheStorePersistenceAndSearch() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("webex-fast-test-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: tmp) }

        let store = try CacheStore(path: tmp)
        let team = Team(id: "t1", name: "Engineering")
        let space = Space(id: "s1", title: "perf", kind: .channel, teamId: "t1")
        let m1 = Message(id: "m1", roomId: "s1", personId: "u1", personName: "Elena", personEmail: "elena@x.com", text: "Footprint target is under 50 MB")
        let m2 = Message(id: "m2", roomId: "s1", parentId: "m1", personId: "u2", personName: "Lukas", personEmail: "lukas@x.com", text: "SQLite FTS5 indexing is instant")

        store.saveTeams([team])
        store.saveSpaces([space])
        store.saveMessages([m1, m2])
        store.saveDraft(roomId: "s1", text: "Draft reply")

        let reopened = try CacheStore(path: tmp)
        #expect(reopened.loadTeams() == [team])
        #expect(reopened.loadSpaces().map(\.id) == ["s1"])
        #expect(reopened.loadMessages(roomId: "s1").count == 2)
        #expect(reopened.loadDrafts()["s1"] == "Draft reply")

        let hits = reopened.searchMessages(query: "SQLite instant")
        #expect(hits.map(\.id) == ["m2"])
        #expect(reopened.searchMessages(query: "SQLite", roomId: "other").isEmpty)

        var edited = m2
        edited.text = "SQLite changes"
        reopened.saveMessages([edited, edited])
        #expect(reopened.searchMessages(query: "instant").isEmpty)
        #expect(reopened.searchMessages(query: "changes", roomId: "s1").map(\.id) == ["m2"])

        reopened.deleteMessage(id: "m2")
        #expect(reopened.searchMessages(query: "SQLite").isEmpty)
        #expect(reopened.loadMessages(roomId: "s1").map(\.id) == ["m1"])

        reopened.saveDraft(roomId: "s1", text: "   ")
        #expect(reopened.loadDrafts()["s1"] == nil)
    }

    @Test("An existing message cache is reindexed once and remains searchable after edits")
    func migrateSearchIndex() throws {
        let path = URL.temporaryDirectory.appending(path: UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: path) }
        var db: OpaquePointer?
        try #require(sqlite3_open(path, &db) == SQLITE_OK)
        let sql = """
            CREATE TABLE messages (id TEXT PRIMARY KEY, room_id, parent_id, person_id, person_name, person_email, text, created, updated);
            INSERT INTO messages VALUES ('m1', 's1', NULL, 'u1', 'Elena', 'elena@x.com', 'Original text', 123, NULL);
            CREATE VIRTUAL TABLE messages_fts USING fts5(id UNINDEXED, room_id UNINDEXED, person_name, text);
            """
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        sqlite3_close(db)
        try #require(result == SQLITE_OK)

        let cache = try CacheStore(path: path)
        cache.saveSpaces([Space(id: "s1", title: "Test", kind: .group)])
        var message = try #require(cache.searchMessages(query: "original").first)
        message.text = "Revised text"
        cache.saveMessages([message])

        let reopened = try CacheStore(path: path)
        #expect(reopened.searchMessages(query: "original").isEmpty)
        #expect(reopened.searchMessages(query: "revised") == [message])
    }

    @Test("Spaces are saved and deleted one at a time")
    func incrementalSpaceUpdates() throws {
        let cache = try CacheStore()
        cache.saveSpaces([Space(id: "a", title: "A", kind: .group), Space(id: "b", title: "B", kind: .group, lastActivity: .distantPast)])
        var updated = cache.loadSpaces()[0]
        updated.unreadCount = 1
        cache.saveSpaces([updated])
        #expect(cache.loadSpaces().map(\.unreadCount) == [1, 0])
        cache.setUnreadCount(0, roomId: updated.id)
        #expect(cache.loadSpaces().map(\.unreadCount) == [0, 0])
        cache.deleteSpace(id: "a")
        #expect(cache.loadSpaces().map(\.id) == ["b"])
    }

    @Test("Migrates legacy webex-lite directory to webex-fast")
    func migratesLegacyWebexLiteDirectory() throws {
        let tmp = URL.temporaryDirectory.appending(path: "webex-migrate-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let legacy = tmp.appending(path: "webex-lite", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: legacy.appending(path: "account.json"))

        let resolved = CacheStore.resolveDirectory(in: tmp)
        #expect(resolved.lastPathComponent == "webex-fast")
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(FileManager.default.fileExists(atPath: resolved.appending(path: "account.json").path))
    }

    @MainActor
    @Test("AppStore supports chats, groups, channels, threads, edits, deletes and demo reset")
    func messagingAndSpacesFlow() async throws {
        let store = try await demoStore()

        #expect(store.spaces.count { $0.kind == .direct } == 2)
        #expect(store.spaces.count { $0.kind == .group } == 2)
        #expect(store.spaces.count { $0.kind == .channel } == 3)

        let teamId = store.teams.first?.id
        let created = await store.createSpace(title: "webrtc", teamId: teamId)
        #expect(created)
        #expect(store.selectedSpace?.title == "webrtc")
        #expect(store.selectedSpace?.kind == .channel)

        let roomId = try #require(store.selectedSpaceId)
        store.updateDraft("Root post", for: roomId)
        await store.submitComposer()
        let root = try #require(store.currentMessages.last)
        #expect(root.text == "Root post")

        store.replyingTo = root
        store.updateDraft("Thread reply", for: roomId)
        await store.submitComposer()
        let reply = try #require(store.currentMessages.last)
        #expect(reply.parentId == root.id)
        #expect(reply.text == "Thread reply")

        await store.editMessage(reply, newText: "Edited reply")
        #expect(store.currentMessages.last?.text == "Edited reply")
        #expect(store.currentMessages.last?.updated != nil)

        await store.deleteMessage(reply)
        #expect(store.currentMessages.count == 1)

        store.search("Root", in: roomId)
        #expect(store.searchResults.map(\.id) == [root.id])

        store.replyingTo = root
        store.updateDraft("Unsent", for: roomId)
        await store.switchToDemo()
        #expect(store.replyingTo == nil)
        #expect(store.selectedSpaceId != roomId)
        #expect(!store.currentMessages.contains { $0.roomId == roomId })
        #expect(store.drafts.isEmpty)
        #expect(store.searchResults.isEmpty)
    }

    @MainActor
    @Test("AppStore handles meetings, audio/video calls, controls, unread counts and incoming events")
    func callsAndMeetingsFlow() async throws {
        let store = try await demoStore()

        let initialMeetings = store.meetings.count
        await store.createMeeting(MeetingPlan(title: "Sprint Sync", start: .now, durationMinutes: 30), joinImmediately: true)
        #expect(store.meetings.count == initialMeetings + 1)
        #expect(store.activeCall?.title == "Sprint Sync")
        #expect(store.activeCall?.isVideoOn == true)

        let initialCall = store.activeCall
        let liveSpace = try #require(store.selectedSpace)
        await store.startCall(in: liveSpace, video: false)
        #expect(store.activeCall == initialCall)
        store.toggleMute()
        store.toggleVideo()
        store.toggleScreenShare()
        store.toggleHandRaise()
        #expect(store.activeCall?.isMuted == true)
        #expect(store.activeCall?.isVideoOn == false)
        #expect(store.activeCall?.isScreenSharing == true)
        #expect(store.activeCall?.isHandRaised == true)
        let local = store.activeCall?.participants.first(where: \.isSelf)
        let participant = try #require(local)
        #expect(participant.isMuted)
        #expect(!participant.isVideoOn)
        #expect(participant.isScreenSharing)

        store.endCall()
        #expect(store.activeCall == nil)

        let created = try #require(store.meetings.first { $0.title == "Sprint Sync" })
        await store.deleteMeeting(created)
        #expect(store.meetings.count == initialMeetings)
        let chat = try #require(store.spaces.first { $0.kind == .direct })
        await store.startCall(in: chat, video: false)
        #expect(store.activeCall?.kind == .audio)
        #expect(store.activeCall?.spaceId == chat.id)
        store.endCall()

        let other = try #require(store.spaces.first { $0.id != store.selectedSpaceId })
        await store.triggerDemoIncomingMessage()
        await store.triggerDemoIncomingCall()
        let deadline = ContinuousClock.now + .seconds(1)
        while store.incomingCall == nil && .now < deadline { await Task.yield() }
        #expect(store.incomingCall != nil)
        #expect(store.spaces.first?.id == other.id)
        #expect(store.spaces.first?.unreadCount == other.unreadCount + 1)
        await store.selectSpace(other)
        #expect(store.selectedSpace?.unreadCount == 0)
        store.acceptIncomingCall(video: true)
        #expect(store.incomingCall == nil)
        #expect(store.activeCall?.isVideoOn == true)
        store.endCall()
    }

    @MainActor
    @Test func eventsRefreshRESTMessagesAndKeepUnreadCounts() async throws {
        let demo = DemoBackend()
        let store = try await demoStore(demo)
        let other = try #require(store.spaces.first { $0.id != store.selectedSpaceId })
        await demo.injectIncomingMessage(roomId: other.id, text: "Hello")
        let deadline = ContinuousClock.now + .seconds(1)
        while store.spaces.first?.id != other.id && .now < deadline { await Task.yield() }
        await store.handle(.refresh)
        #expect(store.spaces.first?.unreadCount == other.unreadCount + 1)
        await store.selectSpace(other)
        let message = try #require(store.currentMessages.last)
        #expect(message.text == "Hello")
        _ = try await demo.editMessage(id: message.id, roomId: other.id, text: "Updated")
        await store.handle(.activity(room: other.id, deleted: nil))
        #expect(store.currentMessages.last?.text == "Updated")
        await store.handle(.activity(room: other.id, deleted: message.id))
        #expect(!store.currentMessages.contains { $0.id == message.id })
        store.search("Updated")
        #expect(store.searchResults.isEmpty)
    }

    @MainActor
    @Test func localMarksAreScopedToTheCache() async throws {
        let cache = try CacheStore()
        let store = try await demoStore(cache: cache)
        let message = try #require(store.currentMessages.first { $0.personId == store.me.id })
        store.favorite(message.roomId)
        store.mute(message.roomId)
        store.pin(message)
        #expect(store.pins(in: message.roomId).map(\.id) == [message.id])
        #expect(store.pins(in: "other").isEmpty)
        let reopened = try await demoStore(cache: cache)
        #expect(reopened.favorites.contains(message.roomId))
        #expect(reopened.muted.contains(message.roomId))
        #expect(reopened.pinned.contains(message.id))
        await reopened.deleteMessage(message)
        #expect(reopened.pinned.isEmpty)
        await reopened.switchToDemo()
        #expect(reopened.favorites.isEmpty)
        #expect(reopened.muted.isEmpty)
    }

    @MainActor
    @Test func cacheBackedSpaceSwitchAndRefresh() async throws {
        let demo = DemoBackend()
        let store = try await demoStore(demo)
        let first = try #require(store.selectedSpace)
        let other = try #require(store.spaces.first { $0.id != first.id })
        let text = try #require(await demo.listMessages(roomId: other.id).first?.text)
        store.search(text)
        #expect(store.searchResults.first?.roomId == other.id)
        let message = try #require(store.currentMessages.first)
        store.pin(message)
        await store.selectSpace(other)
        #expect(store.currentMessages.allSatisfy { $0.roomId == other.id })
        await demo.deleteMessage(id: message.id, roomId: first.id)
        await store.selectSpace(first)
        #expect(store.currentMessages.first?.id == message.id)
        await store.loadMessages(for: first.id)
        #expect(!store.currentMessages.contains { $0.id == message.id })
        #expect(store.pins(in: first.id).isEmpty)
        store.search(message.text)
        #expect(!store.searchResults.contains { $0.id == message.id })
    }

    @MainActor
    @Test func contentIncludesOlderPagesAndDeduplicatesLinks() async throws {
        let store = try await demoStore()
        let id = try #require(store.selectedSpaceId)
        let original = await store.sharedContent(in: id)
        #expect(original.files.count == 1)
        let link = try #require(original.links.first)
        let item = Message(id: "old", roomId: id, personId: "person", personName: "Sender", personEmail: "",
                           text: "See \(link) and [docs](https://example.org/docs) or mailto:hello@example.org",
                           files: [URL(filePath: "/tmp/example.txt")], created: .distantPast)
        store.cache.saveMessages([item])
        let content = await store.sharedContent(in: id)
        #expect(content.files == original.files + [item])
        #expect(content.links.map(\.absoluteString) == [link.absoluteString, "https://example.org/docs"])
        #expect(!store.currentMessages.contains(item))
    }

    @MainActor
    @Test func demoAttachmentOpensAndSaves() async throws {
        let store = try await demoStore()
        let url = try #require(store.currentMessages.flatMap(\.files).first)
        let download = try #require(await store.download(url))
        #expect(download.name == "Review agenda.txt")
        let destination = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        try download.save(to: destination)
        #expect(!FileManager.default.fileExists(atPath: download.file.path))
        let agenda = try String(contentsOf: destination, encoding: .utf8)
        #expect(agenda.contains("Design review"))
    }

    @MainActor
    @Test func unreadNotificationsRespectVisibilityMuteAndSender() async throws {
        let store = try await demoStore()
        let id = try #require(store.selectedSpaceId)
        var alerts = [String]()
        store.onUnread = { space, _ in alerts.append(space.id) }
        let count = store.unreadCount
        func incoming(_ n: Int) async {
            let post = Message(id: "post-\(n)", roomId: id, personId: "other", personName: "Elena",
                               personEmail: "elena@example.org", text: "Hello")
            await store.handle(.messageReceived(post))
        }
        await incoming(1)
        #expect(alerts.isEmpty)
        store.viewingMessages = false
        await incoming(2)
        #expect(store.unreadCount == count + 1)
        store.updateDraft("Hello", for: id)
        await store.submitComposer()
        #expect(alerts == [id])
        store.mute(id)
        await incoming(3)
        #expect(alerts == [id])
        #expect(store.unreadCount == count)
        #expect(store.selectedSpace?.unreadCount == 2)
        store.markRead(id)
        store.viewingMessages = true
        store.mute(id)
        let room = try #require(store.selectedSpace)
        await store.startCall(in: room, video: false)
        await incoming(4)
        #expect(alerts == [id, id])
        store.isCallMinimized = true
        await incoming(5)
        #expect(alerts == [id, id])
    }

    @MainActor
    @Test func refreshesNotifyOnlyForNewMessagesFromOthers() async throws {
        let demo = DemoBackend()
        let store = try AppStore(backend: demo)
        await store.syncAll()
        let id = "grp-design"
        var alerts = [String]()
        store.onUnread = { space, message in alerts.append("\(space.title): \(message.quoteText)") }
        func unread() -> Int? { store.spaces.first { $0.id == id }?.unreadCount }
        let count = unread()
        _ = await demo.sendMessage(to: .space(id), text: "From my phone", parentId: nil)
        await store.handle(.refresh)
        #expect(alerts.isEmpty)
        #expect(unread() == count)
        #expect(store.spaces.first?.id == id)
        // Nobody listens to events, so only refreshes see these.
        await demo.injectIncomingMessage(roomId: id, text: "Missed while away")
        await store.handle(.refresh)
        await store.handle(.refresh)
        #expect(alerts == ["Design studio: Missed while away"])
        #expect(unread() == (count ?? 0) + 1)
        store.mute(id)
        await demo.injectIncomingMessage(roomId: id, text: "Muted")
        await demo.injectIncomingMessage(roomId: id, text: "<@personId:u-hannes|Hannes> please check")
        await store.handle(.refresh)
        #expect(alerts.last == "Design studio: @Hannes please check")
        await demo.injectIncomingMessage(roomId: id, text: "Muted again")
        await store.handle(.refresh)
        #expect(alerts.count == 2)
    }

    @MainActor
    @Test func messagesInTheOpenSpaceStayUnreadWhileAnotherAppIsFrontmost() async throws {
        let store = try await demoStore()
        let id = try #require(store.selectedSpaceId)
        var alerts = [String]()
        store.onUnread = { _, message in alerts.append(message.text) }
        store.isFrontmost = false
        await store.handle(.messageReceived(Message(id: "away", roomId: id, personId: "u-elena", personName: "Elena",
                                                    personEmail: "elena@inndevs.com", text: "Still there?")))
        #expect(alerts == ["Still there?"])
        #expect(store.selectedSpace?.unreadCount == 1)
        store.isFrontmost = true
        #expect(store.selectedSpace?.unreadCount == 0)
        #expect(await store.send("Yes", to: "dm-lukas") != nil)
        #expect(store.spaces.first?.id == "dm-lukas")
    }

    @Test func quickJoinAppearsTenMinutesBeforeAndExpiresAtTheEnd() {
        let start = Date.now
        var meeting = Meeting(id: "m", title: "Test", start: start, end: start.addingTimeInterval(1800), hostName: "Owner")
        #expect(!meeting.showQuickJoin(at: start.addingTimeInterval(-601)))
        #expect(meeting.showQuickJoin(at: start.addingTimeInterval(-600)))
        #expect(meeting.showQuickJoin(at: start))
        #expect(!meeting.showQuickJoin(at: meeting.end))
        meeting.state = .ended
        #expect(!meeting.showQuickJoin(at: start))
    }

    @MainActor
    @Test func rescheduleAndJoinDemoMeeting() async throws {
        let store = try await demoStore()
        let original = try #require(store.meetings.last)
        let plan = MeetingPlan(title: "Earlier", start: .now.addingTimeInterval(1200), durationMinutes: 45)
        #expect(await store.reschedule(original, to: plan))
        let updated = try #require(store.meetings.first { $0.id == original.id })
        #expect(updated.start == plan.start)
        #expect(updated.roomId == original.roomId)
        await store.joinMeeting(number: original.meetingNumber ?? "")
        #expect(store.activeCall?.title == plan.title)
    }

    @MainActor
    @Test func publicSpacesAndMemberships() async throws {
        let cache = try CacheStore()
        let store = try await demoStore(cache: cache)
        store.tab = .publicSpaces
        #expect(store.matchingSpaces.count == 1)
        let rooms = await store.discoverSpaces()
        let room = try #require(rooms.first { space in !store.spaces.contains { $0.id == space.id } })
        #expect(await store.join(room))
        #expect(store.selectedSpaceId == room.id)
        #expect(store.matchingSpaces.count == 2)
        #expect(cache.loadSpaces().first { $0.id == room.id }?.publicDescription == room.publicDescription)
        #expect(await !store.join(room))
        let me = try #require(store.selectedSpace?.members.first { $0.id == store.me.id })
        store.updateDraft("Watermelon", for: room.id)
        await store.submitComposer()
        await store.remove(me, from: room.id)
        #expect(store.selectedSpaceId != room.id)
        #expect(!cache.loadSpaces().contains { $0.id == room.id })
        store.search("Watermelon")
        #expect(store.searchResults.isEmpty)
        #expect(await !store.createSpace(title: "Empty", publicDescription: "  "))
        #expect(await !store.createSpace(title: "Team", teamId: "t-eng", publicDescription: "Public"))
        #expect(await store.createSpace(title: "Open", inviteEmail: "sara@inndevs.com", publicDescription: "Meet up"))
        let created = try #require(store.selectedSpace)
        let sara = try #require(created.members.first { $0.email == "sara@inndevs.com" })
        await store.remove(sara, from: created.id)
        #expect(store.selectedSpace?.members == [store.me])
        await store.updateSpace(created, title: "Studio", makePrivate: true)
        #expect(store.selectedSpace?.title == "Studio")
        #expect(store.selectedSpace?.isPublic == false)
    }

    @MainActor
    @Test func navigationAndFiltering() async throws {
        let store = try await demoStore()
        let first = store.selectedSpaceId
        store.tab = .direct
        #expect(store.matchingSpaces.allSatisfy { $0.kind == .direct })
        store.tab = .spaces
        let group = try #require(store.matchingSpaces.first)
        store.favorite(group.id)
        store.filter = .favorites
        #expect(store.matchingSpaces == [group])
        store.filter = .drafts
        store.updateDraft("Unsent", for: group.id)
        #expect(store.matchingSpaces == [group])
        store.filter = .all
        await store.selectSpace(group)
        await store.navigate(.meetings)
        await store.stepBack()
        #expect(store.section == .messaging)
        #expect(store.selectedSpaceId == group.id)
        await store.stepBack()
        #expect(store.selectedSpaceId == first)
        #expect(store.tab == .all)
        await store.stepForward()
        #expect(store.selectedSpaceId == group.id)
        await store.navigate(.teams)
        #expect(!store.canGoForward)
    }

    @MainActor
    @Test func conversationKeyboardNavigation() async throws {
        let store = try await demoStore()
        let ids = store.sidebarSpaces.map(\.id)
        #expect(ids == store.matchingSpaces.map(\.id))
        await store.selectSpace(offset: 1)
        #expect(store.selectedSpaceId == ids[1])
        await store.selectSpace(offset: -5)
        #expect(store.selectedSpaceId == ids[0])
        store.favorite(ids[3])
        #expect(store.sidebarSpaces.first?.id == ids[3])
        await store.selectSpace(offset: -1)
        #expect(store.selectedSpaceId == ids[3])

        for id in ids { store.markRead(id) }
        store.markRead(ids[1], unread: true)
        store.markRead(ids[2], unread: true)
        store.mute(ids[1])
        await store.selectNextUnread()
        #expect(store.selectedSpaceId == ids[2])
        await store.selectNextUnread()
        #expect(store.selectedSpaceId == ids[2])

        await store.navigate(.teams)
        #expect(store.sidebarSpaces.map(\.id) == ["ch-general", "ch-perf", "ch-releases"])
        await store.selectSpace(offset: 1)
        #expect(store.section == .teams)
    }

    @MainActor
    @Test func joinOnlyWebexLinksAndKeepActiveCall() throws {
        let store = try AppStore()
        for link in ["http://meet.webex.com/m", "https://webex.com.example.org", "https://user@webex.com",
                     "file:///tmp/meeting", "https://notwebex.com", "https://meet.webex.com:8080"] {
            let url = try #require(URL(string: link))
            store.joinLink(url)
            #expect(store.activeCall == nil)
        }
        let link = try #require(URL(string: "https://meet.webex.com/meet/name"))
        store.joinLink(link)
        store.joinLink(try #require(URL(string: "https://example.webex.com/meet/other")))
        #expect(store.activeCall?.webLink == link)
        #expect(store.activeCall?.isVideoOn == true)
    }

    @MainActor
    @Test func callHistoryAndMinimizedNavigation() async throws {
        let cache = try CacheStore()
        let store = try await demoStore(cache: cache)
        let space = try #require(store.selectedSpace)
        await store.startCall(in: space, video: false)
        let original = try #require(store.activeCall)
        await store.navigate(.calling)
        #expect(store.isCallMinimized)
        #expect(store.activeCall == original)
        store.endCall()
        store.incomingCall = CallSession(title: "Answered", kind: .audio)
        #expect(!store.canStartCall)
        await store.startCall(in: space, video: false)
        #expect(store.activeCall == nil)
        store.acceptIncomingCall(video: true)
        store.endCall()
        store.incomingCall = CallSession(title: "Missed", kind: .audio)
        store.declineIncomingCall()
        #expect(store.recentCalls.map(\.direction) == [.declined, .incoming, .outgoing])
        let reopened = try await demoStore(cache: cache)
        #expect(reopened.recentCalls.map(\.title) == ["Missed", "Answered", original.title])
        reopened.clearCallHistory()
        #expect(cache.recentCalls().isEmpty)
    }

    @Test func mercuryUsesOnlyActivityReferences() throws {
        let data = Data("""
            {"id":"event","data":{"eventType":"conversation.activity","activity":{
              "id":"activity","verb":"delete","target":{"id":"r1"},"object":{"id":"m1","content":"ciphertext"}
            }}}
            """.utf8)
        let frame = try MercuryClient.Frame(data)
        guard case .activity(let room, _, let deleted) = frame.event else {
            Issue.record("Missing activity")
            return
        }
        #expect(room == "r1")
        #expect(deleted == "m1")
        let encoded = Data("ciscospark://us/ROOM/r1".utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        #expect(encoded.webexResourceId == room)
        #expect(encoded.webexMessageId("m1").webexResourceId == "m1")
        let regional = Data("ciscospark://urn:TEAM:eu-central-1_k/ROOM/r1".utf8).base64EncodedString()
        #expect(regional.webexResourceId == "r1")
        #expect(regional.webexCluster == "urn:TEAM:eu-central-1_k")
        #expect(regional.webexMessageId("m1").webexCluster == "urn:TEAM:eu-central-1_k")
        let post = Data(#"{"data":{"eventType":"conversation.activity","activity":{"id":"m2","verb":"post","target":{"id":"r1"}}}}"#.utf8)
        let created = try MercuryClient.Frame(post)
        guard case .activity("r1", "m2", nil) = created.event else {
            Issue.record("Missing message reference")
            return
        }
    }

    @Test func messagesInARowShareAnAuthor() {
        let noon = Calendar.current.startOfDay(for: .now).addingTimeInterval(43_200)
        func message(_ person: String = "a", after seconds: Double, parent: String? = nil, edited: Date? = nil) -> Message {
            Message(id: UUID().uuidString, roomId: "room", parentId: parent, personId: person, personName: person,
                    personEmail: "", text: "Hi", created: noon.addingTimeInterval(seconds), updated: edited)
        }
        let first = message(after: 0)
        #expect(message(after: 299).continues(first))
        #expect(!message(after: 300).continues(first))
        #expect(!message("b", after: 10).continues(first))
        #expect(!message(after: 10, parent: "root").continues(first))
        #expect(!message(after: 10, edited: noon).continues(first))
        #expect(!message(after: -43_190).continues(message(after: -43_210)))
    }

    @MainActor
    @Test func olderMessagesAndOrphanedReplies() async throws {
        let demo = DemoBackend()
        let room = "dm-elena"
        let root = await demo.sendMessage(to: .space(room), text: "Root", parentId: nil)
        for i in 1...100 {
            _ = await demo.sendMessage(to: .space(room), text: "\(i)", parentId: root.id)
        }
        let store = try await demoStore(demo)
        #expect(store.currentMessages.count == 100)
        #expect(store.canLoadEarlier)
        #expect(MessageThread.group(store.currentMessages).count == 100)

        await store.loadMessages(for: room, earlier: true)
        #expect(!store.canLoadEarlier)
        let threads = MessageThread.group(store.currentMessages)
        #expect(threads.last?.root == root)
        #expect(threads.last?.replies.count == 100)
        await store.deleteMessage(root)
        #expect(MessageThread.group(store.currentMessages).last?.root.text == "100")
    }

    @MainActor
    @Test func remoteSearchHitsShowContiguousCachedHistory() async throws {
        let demo = DemoBackend()
        for i in 1...245 {
            _ = await demo.sendMessage(to: .space("dm-elena"), text: "Note \(i)", parentId: nil)
        }
        let store = try await demoStore(demo)
        await store.loadMessages(for: "dm-elena", earlier: true)
        await store.loadMessages(for: "dm-elena", earlier: true)
        let hit = try #require(store.currentMessages.first { $0.text == "Note 50" })
        let cache = try CacheStore()
        cache.saveMessages(store.currentMessages)
        let reopened = try await demoStore(demo, cache: cache)
        #expect(reopened.currentMessages.count == 100)
        await reopened.reveal(hit)
        #expect(reopened.history?.messages.map(\.text) == (25...75).map { "Note \($0)" })
        reopened.browse(around: reopened.history?.messages.last)
        #expect(reopened.history?.messages.map(\.text) == (50...100).map { "Note \($0)" })
        reopened.browse(around: nil)
        #expect(reopened.history == nil)
        #expect(reopened.currentMessages.last?.text == "Note 245")
        reopened.pin(hit)
        await reopened.handle(.activity(room: hit.roomId, deleted: hit.id))
        #expect(reopened.pins(in: hit.roomId).isEmpty)
        #expect(!reopened.pinned.contains(hit.id))
    }

    @MainActor
    @Test func quoteKeepsTheDraftAndDoesNotRepeatMentions() async throws {
        let store = try await demoStore()
        var source = try #require(store.currentMessages.first)
        source.text = "<@personId:person|Sara> asked\n<@all> ready?"
        store.updateDraft("Ready", for: source.roomId)
        store.quotedMessage = source
        store.quotedMessage = nil
        #expect(store.drafts[source.roomId] == "Ready")
        store.quotedMessage = source
        await store.submitComposer()
        let sent = try #require(store.currentMessages.last)
        #expect(sent.text == "> **\(source.personName)**\n> @Sara asked\n> @all ready?\n\nReady")
        #expect(sent.parentId == nil)
        #expect(store.quotedMessage == nil)
    }

    @MainActor
    @Test func threadDraftSurvivesNavigationEditingAndReopening() async throws {
        let cache = try CacheStore()
        let store = try await demoStore(cache: cache)
        let room = try #require(store.selectedSpace)
        let root = try #require(store.currentMessages.first)
        let other = try #require(store.spaces.first { $0.id != room.id })
        store.updateDraft("In the thread", for: room.id)
        store.replyingTo = root
        store.beginEditing(store.currentMessages.last)
        store.beginEditing(nil)
        #expect(store.replyingTo == root)
        await store.selectSpace(other)
        #expect(store.replyingTo == nil)
        await store.selectSpace(room)
        #expect(store.replyingTo == root)

        let reopened = try await demoStore(cache: cache)
        #expect(reopened.replyingTo?.id == root.id)
        await reopened.submitComposer()
        #expect(reopened.currentMessages.last?.parentId == root.id)
        #expect(reopened.replyingTo == nil)
        #expect(cache.loadDrafts().isEmpty)
    }

    @MainActor
    @Test func editingPreservesDraftAndFailuresKeepText() async throws {
        let store = try await demoStore()
        let own = try #require(store.currentMessages.first { $0.personId == store.me.id })
        #expect(store.editLastOwnMessage())
        #expect(store.editingMessage == store.currentMessages.last { $0.personId == store.me.id && $0.files.isEmpty })
        store.beginEditing(nil)
        store.updateDraft("Unsent draft", for: own.roomId)
        store.beginEditing(own)
        store.editText = "Corrected"
        await store.submitComposer()
        #expect(store.currentMessages.first { $0.id == own.id }?.text == "Corrected")
        #expect(store.drafts[own.roomId] == "Unsent draft")
        #expect(store.editingMessage == nil)
        await store.deleteMessage(own)
        store.beginEditing(own)
        store.editText = "Keep this"
        await store.submitComposer()
        #expect(store.errorBanner != nil)
        #expect(store.editText == "Keep this")
        #expect(store.editingMessage == own)
        store.beginEditing(nil)
        #expect(store.drafts[own.roomId] == "Unsent draft")
    }

    @MainActor
    @Test func directMessageAndMembership() async throws {
        let store = try await demoStore()
        let initialCount = store.spaces.count
        let sent = await store.sendDirect(to: " elena@inndevs.com ", text: "Ready?")
        #expect(sent)
        #expect(store.selectedSpaceId == "dm-elena")
        #expect(store.spaces.count == initialCount)
        #expect(store.currentMessages.last?.text == "Ready?")
        let empty = await store.sendDirect(to: "other@example.com", text: "  ")
        #expect(!empty)
        #expect(store.spaces.count == initialCount)
        let made = await store.createSpace(title: "Design", inviteEmail: "sara@inndevs.com")
        #expect(made)
        let id = try #require(store.selectedSpaceId)
        await store.invite("someone@example.com", to: id)
        await store.loadMembers(of: id)
        #expect(store.selectedSpace?.members.map(\.email) == [store.me.email, "sara@inndevs.com", "someone@example.com"])
    }
}
