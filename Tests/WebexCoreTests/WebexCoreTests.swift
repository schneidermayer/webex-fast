import Foundation
import SQLite3
import Testing
@testable import WebexCore

@Suite("WebexCore Tests")
struct WebexCoreTests {
    @Test func historyPagesAndLiteralSearch() throws {
        let cache = try CacheStore()
        let time = Date(timeIntervalSince1970: 123)
        let messages = (0..<5).map {
            Message(id: "m\($0)", roomId: "room", personId: "p", personName: "Paul",
                    personEmail: "", text: "AND OR NOT near \($0)", created: time)
        }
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
            .appendingPathComponent("webex-lite-test-\(UUID().uuidString).sqlite").path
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
        var message = try #require(cache.searchMessages(query: "original").first)
        message.text = "Revised text"
        cache.saveMessages([message])

        let reopened = try CacheStore(path: path)
        #expect(reopened.searchMessages(query: "original").isEmpty)
        #expect(reopened.searchMessages(query: "revised") == [message])
    }

    @Test("Space changes preserve other rooms until a full refresh")
    func incrementalSpaceUpdates() throws {
        let cache = try CacheStore()
        let (spaces, _) = DemoBackend.makeBenchmarkFixture(spaceCount: 2, messagesPerSpace: 0)
        cache.saveSpaces(spaces)
        var updated = spaces[0]
        updated.unreadCount = 1
        cache.saveSpaces([updated], replacingAll: false)
        #expect(cache.loadSpaces().map(\.unreadCount) == [1, 0])
        cache.saveSpaces([])
        #expect(cache.loadSpaces().isEmpty)
    }

    @MainActor
    @Test("AppStore supports chats, groups, channels, threads, edits, deletes and demo reset")
    func messagingAndSpacesFlow() async throws {
        let store = AppStore()
        await store.bootstrap(forceDemo: true)

        #expect(store.spaces(for: .chats).count == 2)
        #expect(store.spaces(for: .groups).count == 2)
        #expect(store.spaces(for: .channels).count == 3)

        let teamId = store.teams.first?.id
        await store.createSpace(title: "webrtc", kind: .channel, teamId: teamId, inviteEmail: nil)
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

        store.search("Root", inRoomOnly: true)
        #expect(store.searchResults.map(\.id) == [root.id])

        store.replyingTo = root
        store.updateDraft("Unsent", for: roomId)
        await store.switchToDemo()
        #expect(store.replyingTo == nil)
        #expect(store.messagesBySpace[roomId] == nil)
        #expect(store.drafts.isEmpty)
        #expect(store.searchResults.isEmpty)
    }

    @MainActor
    @Test("AppStore handles meetings, audio/video calls, controls, unread counts and incoming events")
    func callsAndMeetingsFlow() async throws {
        let store = AppStore()
        await store.bootstrap(forceDemo: true)

        let initialMeetings = store.meetings.count
        await store.createMeeting(title: "Sprint Sync", start: .now, durationMinutes: 30, joinImmediately: true)
        #expect(store.meetings.count == initialMeetings + 1)
        #expect(store.activeCall?.title == "Sprint Sync")
        #expect(store.activeCall?.isVideoOn == true)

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

        await store.endCall()
        #expect(store.activeCall == nil)

        let chat = try #require(store.spaces(for: .chats).first)
        await store.startCall(in: chat, video: false)
        #expect(store.activeCall?.kind == .audio)
        #expect(store.activeCall?.spaceId == chat.id)
        await store.endCall()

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
        await store.endCall()
    }

    @Test("WebexAPI builds authenticated requests and decodes Cisco Webex JSON payloads")
    func webexAPIRequestsAndDecoding() throws {
        let api = WebexAPI(token: "test-token-123")
        let req = try api.makeRequest("GET", path: "messages", query: ["roomId": "r1", "max": "50"])
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-token-123")
        #expect(req.url?.absoluteString == "https://webexapis.com/v1/messages?max=50&roomId=r1")

        let personJSON = Data(#"{"id":"p1","displayName":"Hannes Schneidermayer","emails":["hannes@inndevs.com"],"status":"active"}"#.utf8)
        let person = try WebexAPI.decodePerson(personJSON)
        #expect(person.displayName == "Hannes Schneidermayer")
        #expect(person.email == "hannes@inndevs.com")
        #expect(person.initials == "HS")

        let roomsJSON = Data(#"{"items":[{"id":"r1","title":"Direct","type":"direct"},{"id":"r2","title":"Group","type":"group"},{"id":"r3","title":"eng","type":"group","teamId":"t1"}]}"#.utf8)
        let rooms = try WebexAPI.decodeRooms(roomsJSON)
        #expect(rooms.map(\.kind) == [.direct, .group, .channel])

        let msgsJSON = Data(#"{"items":[{"id":"m1","roomId":"r3","parentId":"m0","personId":"p1","personEmail":"hannes@inndevs.com","text":"Ship it","created":"2026-12-14T00:00:00.000Z"}]}"#.utf8)
        let msgs = try WebexAPI.decodeMessages(msgsJSON)
        #expect(msgs.first?.parentId == "m0")
        #expect(msgs.first?.text == "Ship it")
        #expect(msgs.first?.created.ISO8601Format() == "2026-12-14T00:00:00Z")

        let meetingsJSON = Data(#"{"items":[{"id":"mt1","title":"Review","start":"2026-12-14T09:00:00Z","end":"2026-12-14T09:30:00Z","hostDisplayName":"Hannes","webLink":"https://meet.webex.com/m/1","state":"inProgress"}]}"#.utf8)
        let meetings = try WebexAPI.decodeMeetings(meetingsJSON)
        #expect(meetings.first?.state == .inProgress)
        #expect(meetings.first?.start.ISO8601Format() == "2026-12-14T09:00:00Z")
        #expect(meetings.first?.webLink?.absoluteString == "https://meet.webex.com/m/1")
    }
}
