import Foundation
import Testing
@testable import WebexCore

private final class Fixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "webexapis.com",
              request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token"
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
            return
        }
        let member = #"{"personId":"p2","personEmail":"elena@example.org","personDisplayName":"Elena"}"#
        var headers = [String: String]()
        var status = 200
        let json: String
        switch (request.httpMethod, url.path) {
        case ("GET", "/v1/people/me"):
            json = #"{"id":"p1","displayName":"Hannes Schneidermayer","emails":["hannes@inndevs.com"],"status":"active"}"#
        case ("GET", "/v1/rooms") where url.query == "page=2":
            headers["Link"] = #"<https://other.example/v1/rooms>; rel="next""#
            json = #"{"items":[{"id":"r3","title":"eng","type":"group","teamId":"t1"}]}"#
        case ("GET", "/v1/rooms"):
            headers["Link"] = #"<https://webexapis.com/v1/rooms?page=2>; rel="next""#
            json = #"{"items":[{"id":"r1","type":"direct"},{"id":"r2","type":"group"}]}"#
        case ("GET", "/v1/memberships"):
            json = "{\"items\":[\(member)]}"
        case ("POST", "/v1/memberships"):
            json = member
        case ("GET", "/v1/messages"):
            json = """
                {"items":[{"id":"m1","roomId":"r3","parentId":"m0","personId":"p1",
                "personEmail":"hannes@inndevs.com","text":"Ship it","created":"2026-12-14T00:00:00.000Z"}]}
                """
        case ("POST", "/v1/messages"):
            let body = try? JSONDecoder().decode([String: String].self, from: bodyData)
            if body == ["toPersonEmail": "elena@example.org", "markdown": "Ready?"] {
                json = #"{"id":"sent","roomId":"r1","text":"Ready?"}"#
            } else {
                status = 400
                json = #"{"message":"Unexpected message"}"#
            }
        case ("GET", "/v1/meetings") where request.value(forHTTPHeaderField: "Test-Scope") == "messages":
            status = 403
            json = #"{"message":"Meeting scope missing"}"#
        case ("GET", "/v1/teams"):
            json = #"{"items":[{"id":"t1","name":"Dev"}]}"#
        case ("GET", "/v1/meetings"):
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

    private var bodyData: Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 4096)
        var data = Data()
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { break }
            data.append(bytes, count: count)
        }
        return data
    }
}

struct WebexAPITests {
    let api: WebexAPI

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        api = WebexAPI(token: "test-token", session: URLSession(configuration: config))
    }

    @MainActor
    @Test func limitedPermissionsStillLoadChats() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        config.httpAdditionalHeaders = ["Test-Scope": "messages"]
        let api = WebexAPI(token: "test-token", session: URLSession(configuration: config))
        let store = AppStore(backend: api)
        await store.syncAll()
        #expect(store.meetings.isEmpty)
        #expect(store.errorBanner?.contains("Meeting scope missing") == true)
        #expect(store.teams.first?.name == "Dev")
        #expect(store.selectedSpaceId == "r1")
        #expect(store.currentMessages.first?.text == "Ship it")
    }

    @Test func authenticatedRequestsAndPagination() async throws {
        let request = try api.makeRequest("GET", path: "messages", query: ["roomId": "r1", "max": "50"])
        #expect(request.url?.absoluteString == "https://webexapis.com/v1/messages?max=50&roomId=r1")
        let person = try await api.me()
        #expect(person.displayName == "Hannes Schneidermayer")
        #expect(person.email == "hannes@inndevs.com")
        #expect(person.initials == "HS")
        let rooms = try await api.listSpaces()
        #expect(rooms.map(\.kind) == [.direct, .group, .channel])
        let meetings = try await api.listMeetings()
        #expect(meetings.first?.state == .inProgress)
        #expect(meetings.first?.start.ISO8601Format() == "2026-12-14T09:00:00Z")
        #expect(meetings.first?.webLink?.absoluteString == "https://meet.webex.com/m/1")
        await #expect(throws: WebexError.self) { try await api.space(id: "forbidden") }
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
