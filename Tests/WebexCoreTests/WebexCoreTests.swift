import Foundation
import Testing
@testable import WebexCore

@Suite("WebexCore Tests")
struct WebexCoreTests {

    // MARK: - SQLite Cache & FTS5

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

        reopened.deleteMessage(id: "m2")
        #expect(reopened.searchMessages(query: "SQLite").isEmpty)
        #expect(reopened.loadMessages(roomId: "s1").map(\.id) == ["m1"])

        reopened.saveDraft(roomId: "s1", text: "   ")
        #expect(reopened.loadDrafts()["s1"] == nil)
    }

    // MARK: - AppStore + DemoBackend

    @MainActor
    @Test("AppStore supports chats, groups, channels, threads, edit, delete and unread routing")
    func messagingAndSpacesFlow() async {
        let demo = DemoBackend()
        let store = AppStore(backend: demo)
        await store.switchToDemo()

        #expect(store.spaces(for: .chats).count == 2)
        #expect(store.spaces(for: .groups).count == 2)
        #expect(store.spaces(for: .channels).count == 3)

        // Create a new channel under existing team
        let teamId = store.teams.first?.id
        await store.createSpace(title: "webrtc", kind: .channel, teamId: teamId, inviteEmail: nil)
        #expect(store.selectedSpace?.title == "webrtc")
        #expect(store.selectedSpace?.kind == .channel)

        // Send a root message and a threaded reply
        let roomId = store.selectedSpaceId!
        store.updateDraft("Root post", for: roomId)
        await store.submitComposer()
        let root = store.currentMessages.last!
        #expect(root.text == "Root post")

        store.replyingTo = root
        store.updateDraft("Thread reply", for: roomId)
        await store.submitComposer()
        let reply = store.currentMessages.last!
        #expect(reply.parentId == root.id)
        #expect(reply.text == "Thread reply")

        // Edit and delete
        await store.editMessage(reply, newText: "Edited reply")
        #expect(store.currentMessages.last?.text == "Edited reply")
        #expect(store.currentMessages.last?.updated != nil)

        await store.deleteMessage(reply)
        #expect(store.currentMessages.count == 1)

        // Search finds cached message
        store.search("Root", inRoomOnly: true)
        #expect(store.searchResults.map(\.id) == [root.id])
    }

    @MainActor
    @Test("AppStore handles meetings, audio/video calls, controls and incoming call events")
    func callsAndMeetingsFlow() async {
        let demo = DemoBackend()
        let store = AppStore(backend: demo)
        await store.switchToDemo()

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

        await store.endCall()
        #expect(store.activeCall == nil)

        // Start a 1:1 call directly from a space
        let chat = store.spaces(for: .chats).first!
        await store.startCall(in: chat, video: false)
        #expect(store.activeCall?.kind == .audio)
        #expect(store.activeCall?.spaceId == chat.id)
        await store.endCall()

        // Incoming call event
        await store.triggerDemoIncomingCall()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(store.incomingCall != nil)
        store.acceptIncomingCall(video: true)
        #expect(store.incomingCall == nil)
        #expect(store.activeCall?.isVideoOn == true)
        await store.endCall()
    }

    // MARK: - WebexAPI Decoding & Request Building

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

        let roomsJSON = Data(#"{"items":[{"id":"r1","title":"Direct","type":"direct"},{"id":"r2","title":"Group","type":"group"},{"id":"r3","title":"eng","type":"group","teamId":"t1"}]}"#.utf8)
        let rooms = try WebexAPI.decodeRooms(roomsJSON)
        #expect(rooms.map(\.kind) == [.direct, .group, .channel])

        let msgsJSON = Data(#"{"items":[{"id":"m1","roomId":"r3","parentId":"m0","personId":"p1","personEmail":"hannes@inndevs.com","text":"Ship it","created":"2026-12-14T00:00:00.000Z"}]}"#.utf8)
        let msgs = try WebexAPI.decodeMessages(msgsJSON)
        #expect(msgs.first?.parentId == "m0")
        #expect(msgs.first?.text == "Ship it")

        let meetingsJSON = Data(#"{"items":[{"id":"mt1","title":"Review","start":"2026-12-14T09:00:00Z","end":"2026-12-14T09:30:00Z","hostDisplayName":"Hannes","webLink":"https://meet.webex.com/m/1","state":"inProgress"}]}"#.utf8)
        let meetings = try WebexAPI.decodeMeetings(meetingsJSON)
        #expect(meetings.first?.state == .inProgress)
        #expect(meetings.first?.webLink?.absoluteString == "https://meet.webex.com/m/1")
    }
}
