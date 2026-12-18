import Foundation
import Testing
@testable import WebexCore

private final class Fixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let scope = request.value(forHTTPHeaderField: "Test-Scope")
        if scope == "offline" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        guard let url = request.url, url.host == "webexapis.com" || scope == "presence",
              ["Bearer test-token", "Bearer new-token"].contains(request.value(forHTTPHeaderField: "Authorization"))
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
            return
        }
        let member = #"{"id":"membership-2","personId":"p2","personEmail":"elena@example.org","personDisplayName":"Elena"}"#
        var headers = [String: String]()
        var status = 200
        let json: String
        switch (request.httpMethod, url.path) {
        case ("GET", "/u2c/api/v1/catalog") where scope == "presence":
            json = #"{"serviceLinks":{"wdm":"https://wdm.wbx2.com","apheleia":"https://presence.wbx2.com"}}"#
        case (_, let path) where scope == "presence" && path.contains("/devices"):
            json = #"{"url":"https://wdm.wbx2.com/devices/mine","webSocketUrl":"wss://mercury.wbx2.com","userId":"mine"}"#
        case ("POST", "/events"):
            let event = try? JSON(request.bodyData)
            #expect(event == ["subject": "mine", "eventType": "active", "label": "mine", "ttl": 600])
            #expect(request.value(forHTTPHeaderField: "Cisco-Device-Url") == "https://wdm.wbx2.com/devices/mine")
            json = #"{"subject":"mine","eventType":"active"}"#
        case ("GET", "/compositions") where url.query == "userId=mine":
            json = #"{"subject":"mine","status":"dnd"}"#
        case ("GET", "/v1/people") where ["displayName=Elena&max=20", "id=p2"].contains(url.query):
            json = """
                {"items":[{"id":"p2","displayName":"Elena","emails":["elena@example.org"],
                "status":"DoNotDisturb","avatar":"https://avatar.example.org/elena.png"}]}
                """
        case ("GET", "/v1/people/me") where scope == "rejected":
            status = 401
            json = "{}"
        case ("GET", "/v1/people/me"):
            json = #"{"id":"p1","displayName":"Hannes Schneidermayer","emails":["hannes@inndevs.com"],"status":"active"}"#
        case ("GET", "/v1/rooms") where url.query == "max=100&orgPublicSpaces=true":
            json = #"{"items":[{"id":"open","title":"Artists","isPublic":true,"description":"Share your work"}]}"#
        case ("POST", "/v1/rooms"):
            let body = try? JSONSerialization.jsonObject(with: request.bodyData) as? [String: Any]
            if body?["isPublic"] as? Bool == true, body?["description"] as? String == "Share your work",
               body?["title"] as? String == "Artists", body?["teamId"] == nil {
                json = #"{"id":"open","title":"Artists","isPublic":true,"description":"Share your work"}"#
            } else {
                status = 400
                json = "{}"
            }
        case ("PUT", "/v1/rooms/open"):
            let body = try? JSONSerialization.jsonObject(with: request.bodyData) as? [String: Any]
            if body?["title"] as? String == "Studio", body?["isPublic"] as? Bool == false {
                json = #"{"id":"open","title":"Studio","isPublic":false}"#
            } else {
                status = 400
                json = "{}"
            }
        case ("DELETE", "/v1/memberships/membership-2"):
            status = 204
            json = ""
        case ("GET", "/v1/rooms") where url.query == "page=2":
            headers["Link"] = #"<https://other.example/v1/rooms>; rel="next""#
            json = #"{"items":[{"id":"r3","title":"eng","type":"group","teamId":"t1","isLocked":true,"isAnnouncementOnly":true}]}"#
        case ("GET", "/v1/rooms"):
            headers["Link"] = #"<https://webexapis.com/v1/rooms?page=2>; rel="next""#
            json = #"{"items":[{"id":"r1","type":"direct"},{"id":"r2","type":"group"}]}"#
        case ("GET", "/v1/memberships"):
            json = "{\"items\":[\(member)]}"
        case ("POST", "/v1/memberships"):
            json = member
        case ("GET", "/v1/messages/new"):
            json = #"{"id":"new","roomId":"r2","personId":"p2","text":"Incoming","created":"2026-12-14T18:15:00Z","mentionedPeople":["p1"]}"#
        case ("GET", "/v1/messages"):
            let room = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "roomId" }
            json = """
                {"items":[{"id":"m1","roomId":"\(room?.value ?? "")","parentId":"m0","personId":"p1",
                "personEmail":"hannes@inndevs.com","text":"Ship it","created":"2026-12-14T00:00:00.000Z"}]}
                """
        case ("POST", "/v1/messages") where request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true:
            json = #"{"id":"sent","roomId":"r1","text":"Notes","files":["https://webexapis.com/v1/contents/test"]}"#
        case ("HEAD", "/v1/contents/photo"):
            headers["Content-Type"] = "image/png"
            headers["Content-Length"] = "4096"
            json = ""
        case ("HEAD", "/v1/contents/screenshot"):
            headers["Content-Type"] = "application/octet-stream"
            headers["Content-Disposition"] = #"attachment; filename="Screen.PNG""#
            json = ""
        case ("HEAD", "/v1/contents/test"), ("GET", "/v1/contents/test"):
            headers["Content-Type"] = "text/plain"
            headers["Content-Disposition"] = #"attachment; filename="Review.txt""#
            json = request.httpMethod == "HEAD" ? "" : "Example notes"
        case ("POST", "/v1/messages"):
            let body = try? JSONDecoder().decode([String: String].self, from: request.bodyData)
            if body == ["toPersonEmail": "elena@example.org", "markdown": "Ready?"] {
                json = #"{"id":"sent","roomId":"r1","text":"Ready?"}"#
            } else {
                status = 400
                json = #"{"message":"Unexpected message"}"#
            }
        case ("POST", "/v1/meetings"):
            let body = try? JSONSerialization.jsonObject(with: request.bodyData) as? [String: Any]
            let guests = body?["invitees"] as? [[String: String]]
            if guests == [["email": "elena@example.org"]], body?["end"] as? String == "2026-12-14T10:30:00Z" {
                json = #"{"id":"invite","title":"Review","start":"2026-12-14T10:00:00Z","end":"2026-12-14T10:30:00Z"}"#
            } else if body?["roomId"] as? String == "r2", body?["adhoc"] == nil, guests == nil {
                json = #"{"id":"space","title":"Space meeting","roomId":"r2"}"#
            } else {
                status = 400
                json = #"{"message":"Unexpected meeting"}"#
            }
        case ("PATCH", "/v1/meetings/invite"):
            let body = try? JSONDecoder().decode([String: String].self, from: request.bodyData)
            if request.value(forHTTPHeaderField: "Content-Type") == "application/json-patch+json",
               body == ["title": "New title", "start": "2026-12-14T10:00:00Z", "end": "2026-12-14T10:30:00Z"] {
                json = #"{"id":"invite","title":"New title","start":"2026-12-14T10:00:00Z","end":"2026-12-14T10:30:00Z","state":"active"}"#
            } else {
                status = 400
                json = "{}"
            }
        case ("POST", "/v1/meetings/join"):
            let body = try? JSONSerialization.jsonObject(with: request.bodyData) as? [String: Any]
            if body?["meetingNumber"] as? String == "123456789", body?["password"] as? String == "secret",
               body?["joinDirectly"] as? Bool == false {
                json = #"{"joinLink":"https://example.webex.com/meeting?join=temporary"}"#
            } else if body?["meetingId"] as? String == "invite" {
                json = #"{"startLink":"https://example.webex.com/start","joinLink":"https://example.webex.com/join"}"#
            } else {
                json = #"{"joinLink":"https://example.org/meeting"}"#
            }
        case ("GET", "/v1/meetings") where scope == "messages":
            status = 403
            json = #"{"message":"Meeting scope missing"}"#
        case ("GET", "/v1/teams"):
            json = #"{"items":[{"id":"t1","name":"Dev"}]}"#
        case ("GET", "/v1/meetings") where isSchedule(url):
            json = """
                {"items":[{"id":"mt1","title":"Review","start":"2026-12-14T09:00:00Z","end":"2026-12-14T09:30:00Z",
                "hostDisplayName":"Hannes","webLink":"https://meet.webex.com/m/1","state":"inProgress"}]}
                """
        default:
            status = 401
            json = "{}"
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func isSchedule(_ url: URL) -> Bool {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let start = WebexDate.parse(value("from")), let end = WebexDate.parse(value("to")) else { return false }
        return value("meetingType") == "scheduledMeeting" && value("max") == "100"
            && Calendar.current.isDateInToday(start) && end.timeIntervalSince(start) == 30 * 86400
    }
}

struct WebexAPITests {
    private static func client(scope: String = "", token: String = "test-token") -> WebexAPI {
        WebexAPI(token: token, session: session(scope: scope))
    }

    private static func session(scope: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        config.httpAdditionalHeaders = ["Test-Scope": scope]
        return URLSession(configuration: config)
    }

    private let api = client()

    @Test func presenceUsesTheComposedStatusRatherThanTheActivityEcho() async throws {
        let services = Self.client(scope: "presence").services
        #expect(try await services.presence(reportActivity: true) == .doNotDisturb)
    }

    @Test func emailAliasesKeepTheirPlusSign() throws {
        let request = try api.makeRequest("GET", path: "people", query: ["email": "sara+dev@example.org"])
        #expect(request.url?.query == "email=sara%2Bdev@example.org")
    }

    @MainActor
    @Test func announcementsRequireAModeratorEvenAfterReopening() async throws {
        let store = try AppStore(backend: api)
        await store.syncAll()
        var space = try #require(store.cache.loadSpaces().first { $0.id == "r3" })
        #expect(space.isAnnouncementOnly)
        await store.selectSpace(space)
        store.updateDraft("News", for: space.id)
        await store.submitComposer()
        #expect(store.errorBanner == nil)
        #expect(store.drafts[space.id] == "News")
        #expect(!space.canPost(as: store.me))
        var moderator = store.me
        moderator.isModerator = true
        space.members = [moderator]
        #expect(space.canPost(as: store.me))
        space.isReadOnly = true
        #expect(!space.canPost(as: store.me))
    }

    @MainActor
    @Test func unavailableAccountStorageKeepsTheOpenSession() async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = try AppStore(directory: file)
        await store.bootstrap(forceDemo: true)
        let id = try #require(store.selectedSpaceId)
        store.updateDraft("Still here", for: id)
        #expect(await !store.connect(api, persistToken: false))
        #expect(store.mode == .demo)
        #expect(store.errorBanner != nil)
        #expect(store.drafts[id] == "Still here")
    }

    @MainActor
    @Test func offlineRestartUsesOnlyTheVerifiedAccount() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let online = try AppStore(directory: directory)
        try #require(await online.connect(api, persistToken: false))
        let room = try #require(online.selectedSpaceId)
        online.updateDraft("Unsent", for: room)
        online.favorite(room)
        let file = directory.appending(path: "account.json")
        let data = try String(contentsOf: file, encoding: .utf8)
        #expect(!data.contains("test-token"))

        let offline = try AppStore(directory: directory)
        try #require(await offline.connect(Self.client(scope: "offline"), persistToken: false))
        #expect(offline.connectionStatus == .offline)
        #expect(offline.mode == .live)
        #expect(offline.me.id == online.me.id)
        #expect(offline.drafts[room] == "Unsent")
        #expect(offline.favorites.contains(room))
        offline.search("Ship")
        let message = try #require(offline.searchResults.first)
        await offline.reveal(message)
        #expect(offline.currentMessages.first == message)
        #expect(offline.revealMessageId == message.id)
        #expect(offline.errorBanner == nil)

        // A late rejection must preserve the new sign-in.
        let returning = try AppStore(directory: directory)
        let rejection = RequestGate()
        let stale = WebexAPI(token: api.token, cacheKey: api.cacheKey, session: Self.session(scope: "rejected")) {
            await rejection.pause()
            return "test-token"
        }
        async let rejected = returning.connect(stale, persistToken: false)
        await rejection.waitForRequest()
        #expect(returning.drafts[room] == "Unsent")
        let accepted = await returning.connect(Self.client(token: "new-token"), persistToken: false)
        rejection.resume()
        #expect(await !rejected)
        #expect(accepted)
        #expect(returning.mode == .live)
        try? FileManager.default.removeItem(at: file)
        try data.write(to: file, atomically: true, encoding: .utf8)

        let other = try AppStore(directory: directory)
        let wrong = Self.client(scope: "offline", token: "other")
        #expect(await !other.connect(wrong, persistToken: false))
        #expect(await !other.connect(Self.client(scope: "rejected"), persistToken: false))
        #expect(other.errorBanner?.contains("401") == true)
        #expect(other.spaces.isEmpty)
        #expect(other.drafts.isEmpty)
        await offline.signOut()
        #expect(offline.mode == .demo)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor
    @Test func limitedPermissionsStillLoadChats() async throws {
        let store = try AppStore(backend: Self.client(scope: "messages"))
        await store.syncAll()
        #expect(store.meetings.isEmpty)
        #expect(store.errorBanner?.contains("Meeting scope missing") == true)
        #expect(store.teams.first?.name == "Dev")
        #expect(store.selectedSpaceId == "r1")
        #expect(store.currentMessages.first?.text == "Ship it")
    }

    @MainActor
    @Test func singleMessageDeliveryAndDeletionOutsideTheCurrentSpace() async throws {
        let store = try AppStore(backend: api)
        await store.syncAll()
        let original = try #require(store.spaces.first { $0.id == "r2" })
        var mentions: [String] = []
        store.onUnread = { _, message in mentions.append(message.text) }
        store.mute(original.id)
        let activity = WebexEvent.activity(room: original.id, message: "new")
        await store.handle(activity)
        await store.handle(activity)
        #expect(mentions == ["Incoming"])
        store.search("Incoming")
        let incoming = try #require(store.searchResults.first)
        #expect(incoming.id == "new")
        #expect(store.spaces.first { $0.id == original.id }?.unreadCount == 1)
        store.pin(incoming)
        await store.handle(.activity(room: original.id, deleted: "new"))
        #expect(store.pins(in: original.id).isEmpty)
        #expect(store.searchResults.isEmpty)
        store.search("Incoming")
        #expect(store.searchResults.isEmpty)
    }

    @MainActor
    @Test func lookupAndDirectProfile() async throws {
        let store = try AppStore(backend: api)
        await store.syncAll()
        let people = await store.people(matching: " Elena ")
        let person = try #require(people.first)
        #expect(person.status == .doNotDisturb)
        #expect(person.avatar?.host == "avatar.example.org")
        await store.loadMembers(of: "r1")
        let peer = try #require(store.selectedSpace.flatMap(store.peer(of:)))
        #expect(peer.avatar == person.avatar && peer.status == person.status)
        #expect(peer.membershipId == "membership-2")
    }

    @Test func authenticatedRequestsAndPagination() async throws {
        let request = try api.makeRequest("GET", path: "messages", query: ["roomId": "r1", "max": "50"])
        #expect(request.url?.absoluteString == "https://webexapis.com/v1/messages?max=50&roomId=r1")
        let person = try await api.me()
        #expect(person.displayName == "Hannes Schneidermayer")
        #expect(person.email == "hannes@inndevs.com")
        #expect(person.displayName.initials == "HS")
        let rooms = try await api.listSpaces()
        #expect(rooms.map(\.kind) == [.direct, .group, .channel])
        let meetings = try await api.listMeetings()
        #expect(meetings.first?.state == .inProgress)
        #expect(meetings.first?.start.ISO8601Format() == "2026-12-14T09:00:00Z")
        #expect(meetings.first?.webLink?.absoluteString == "https://meet.webex.com/m/1")
        await #expect(throws: WebexError.self) { try await api.space(id: "forbidden") }
    }

    @Test func spaceCallsAndMeetingPlans() async throws {
        let room = Space(id: "r1", title: "Test", kind: .direct)
        let call = try await api.startCall(space: room, video: false)
        #expect(call.kind == .audio)
        #expect(call.spaceId == room.id)
        #expect(call.meetingId == nil)
        #expect(call.transport == .native(.person("elena@example.org")))
        #expect(call.phase == .connecting)
        #expect(call.connectedAt == nil)
        let group = try await api.startCall(space: Space(id: "r2", title: "Group", kind: .group), video: true)
        #expect(group.transport == .native(.space("r2")))
        let start = try Date("2026-12-14T10:00:00Z", strategy: .iso8601)
        let plan = MeetingPlan(title: "Review", start: start, durationMinutes: 30, invitees: ["elena@example.org"])
        let meeting = try await api.createMeeting(plan)
        #expect(meeting.id == "invite")
        #expect(meeting.end == plan.end)
        let host = try await api.joinMeeting(meeting, video: true)
        #expect(host.webLink?.path == "/start")
        var direct = meeting
        direct.sipAddress = "1234@example.webex.com"
        let native = try await api.joinMeeting(direct, video: true)
        #expect(native.webLink == nil)
        #expect(native.meetingPage?.path == "/start")
        var changes = meeting
        changes.title = "New title"
        let updated = try await api.updateMeeting(changes)
        #expect(updated.title == "New title")
        #expect(updated.state == .scheduled)
        let linked = try await api.createMeeting(MeetingPlan(title: "Space meeting", start: start, durationMinutes: 30, roomId: "r2"))
        let cache = try CacheStore()
        cache.saveMeetings([linked])
        #expect(cache.loadMeetings().first?.roomId == "r2")
        let missing = Meeting(id: "no-link", title: "No link", start: start, end: plan.end, hostName: "Host")
        await #expect(throws: WebexError.self) { try await api.joinMeeting(missing, video: true) }
    }

    @MainActor
    @Test func joinByNumberDoesNotPersistTheJoinToken() async throws {
        let cache = try CacheStore()
        let store = try AppStore(backend: api, cache: cache)
        await store.joinMeeting(number: "123 456-789", password: "secret")
        let call = try #require(store.activeCall)
        #expect(call.webLink?.host == "example.webex.com")
        store.endCall()
        let record = try #require(cache.recentCalls().first)
        let data = try JSONEncoder().encode(record)
        let saved = String(decoding: data, as: UTF8.self)
        #expect(!saved.contains("temporary"))
        #expect(!saved.contains("secret"))
        await store.joinMeeting(number: "000")
        #expect(store.activeCall == nil)
        #expect(store.errorBanner?.contains("valid Webex join link") == true)
    }

    @Test func attachmentInfoUsesHeadersWithoutDownloading() async throws {
        let contents = try #require(URL(string: "https://webexapis.com/v1/contents/"))
        let photo = try await api.attachmentInfo(contents.appending(path: "photo"))
        #expect(photo.isImage)
        #expect(photo.size == 4096)

        let screenshot = try await api.attachmentInfo(contents.appending(path: "screenshot"))
        #expect(screenshot.name == "Screen.PNG")
        #expect(screenshot.isImage)
        #expect(screenshot.size == nil)

        let notes = try await api.attachmentInfo(contents.appending(path: "test"))
        #expect(notes.name == "Review.txt")
        #expect(!notes.isImage)
    }

    @Test func attachmentTransferAndCache() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "Review.txt")
        try Data("Example notes".utf8).write(to: file)
        let upload = Upload()
        defer { try? FileManager.default.removeItem(at: upload.body) }
        try upload.write(file, fields: ["roomId": "r1"])
        let body = try String(contentsOf: upload.body, encoding: .utf8)
        #expect(body.contains("name=\"roomId\"\r\n\r\nr1\r\n"))
        #expect(body.contains("name=\"files\"; filename=\"Review.txt\"\r\nContent-Type: text/plain"))
        #expect(body.hasSuffix("Example notes\r\n--\(upload.boundary)--\r\n"))

        let message = try await api.sendMessage(to: .space("r1"), text: "Notes", parentId: nil, file: file)
        let url = try #require(message.files.first)
        let cache = try CacheStore()
        cache.saveSpaces([Space(id: "r1", title: "Files", kind: .group)])
        cache.saveMessages([message])
        #expect(cache.loadMessages(roomId: "r1").first?.files == [url])
        #expect(cache.searchMessages(query: "notes").first?.files == [url])

        let download = try await api.download(url)
        #expect(download.name == "Review.txt")
        #expect(try Data(contentsOf: download.file) == Data("Example notes".utf8))
        let external = try #require(URL(string: "https://example.org/v1/contents/test"))
        await #expect(throws: WebexError.self) { try await api.attachmentInfo(external) }
        await #expect(throws: WebexError.self) { try await api.download(external) }
    }

    @Test func publicSpaceLifecycle() async throws {
        let open = try await api.createSpace(title: "Artists", teamId: nil, publicDescription: "Share your work")
        #expect(open.isPublic)
        let publicRooms = try await api.publicSpaces()
        #expect(publicRooms == [open])
        let updated = try await api.updateSpace(id: open.id, title: "Studio", makePrivate: true)
        #expect(updated.title == "Studio")
        #expect(!updated.isPublic)
        let member = try #require(try await api.members(roomId: open.id).first)
        try await api.remove(member, roomId: open.id)
    }

    @Test func messageAndMembershipRequests() async throws {
        let messages = try await api.listMessages(roomId: "r3")
        #expect(messages.first?.parentId == "m0")
        #expect(messages.first?.text == "Ship it")
        #expect(messages.first?.created.ISO8601Format() == "2026-12-14T00:00:00Z")
        let sent = try await api.sendMessage(to: .email("elena@example.org"), text: "Ready?", parentId: nil)
        #expect(sent.roomId == "r1")
        let person = try await api.invite(email: "elena@example.org", roomId: "r3")
        let members = try await api.members(roomId: "r3")
        #expect(members == [person])
        #expect(person.displayName == "Elena")
    }
}
