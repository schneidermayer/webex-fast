import Foundation
import os
import Testing
@testable import WebexCore

private final class Registration: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let json = url.path.hasSuffix("/catalog")
            ? #"{"serviceLinks":{"wdm":"https://wdm.wbx2.com","encryption":"https://kms.wbx2.com"}}"#
            : #"{"url":"https://wdm.wbx2.com/devices/mine","webSocketUrl":"wss://mercury.wbx2.com/v1","userId":"mine"}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private actor Socket: MercurySocket {
    typealias Message = URLSessionWebSocketTask.Message
    private var frames: ArraySlice<Message>
    private(set) var sent: [JSON] = []
    nonisolated let closed = OSAllocatedUnfairLock(initialState: false)

    init(_ frames: Message...) { self.frames = frames[...] }

    func receive() throws -> Message {
        guard let frame = frames.popFirst() else { throw URLError(.networkConnectionLost) }
        return frame
    }

    func send(_ message: Message) throws {
        guard case .string(let text) = message else { throw URLError(.badServerResponse) }
        sent.append(try JSON(Data(text.utf8)))
    }

    nonisolated func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        closed.withLock { $0 = closeCode == .goingAway }
    }
}

struct MercuryTests {
    private let client: MercuryClient
    private let events = OSAllocatedUnfairLock(initialState: [String]())

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Registration.self]
        let session = URLSession(configuration: config)
        let services = WebexServices(session: session) { "test-token" }
        client = MercuryClient(services: services, session: session, calls: LocusClient(services: services))
    }

    private func record(_ event: WebexEvent) {
        let name = switch event {
        case .connection(.connected): "connected"
        case .connection(.reconnecting): "reconnecting"
        case .refresh: "refresh"
        case .activity(let room, let message?, nil): "\(room)/\(message)"
        case .details(let room): "details/\(room)"
        default: "unexpected"
        }
        events.withLock { $0.append(name) }
    }

    @Test func acknowledgesFramesAndRoutesMessagesAndCalls() async throws {
        let socket = Socket(
            .string("not JSON"),
            .string(#"{"type":"ping","id":"p"}"#),
            .string(#"{"type":"pong","id":"q"}"#),
            .data(Data("""
                {"id":"a","data":{"eventType":"conversation.activity","activity":{
                  "id":"m","verb":"post","target":{"id":"r"}}}}
                """.utf8)),
            .string("""
                {"id":"c","data":{"eventType":"locus.message.roap","correlationId":"leg",
                  "message":{"messageType":"OK","seq":3}}}
                """)
        )
        await #expect(throws: CancellationError.self) {
            try await client.run(open: { _, url in
                #expect(url.host == "mercury.wbx2.com" && url.path == "/v1")
                #expect(url.query == "outboundWireFormat=text&bufferStates=true&aliasHttpStatus=true")
                return socket
            }, retryDelay: { _ in throw CancellationError() }, onEvent: record)
        }
        #expect(events.withLock { $0 } == ["connected", "r/m", "reconnecting"])
        let sent = await socket.sent
        let auth = try #require(sent.first)
        #expect(auth.type == "authorization" && auth["data"].token == "Bearer test-token")
        #expect(auth.id.string.flatMap(UUID.init(uuidString:)) != nil)
        #expect(Array(sent.dropFirst()) == [
            ["type": "pong", "id": "p"], ["type": "ack", "messageId": "a"], ["type": "ack", "messageId": "c"],
        ])
        #expect(socket.closed.withLock { $0 })

        // A sentinel keeps this assertion bounded if the real event is lost.
        await client.calls.receive(.roap(.relayRequest, correlation: "end"))
        var updates = client.calls.updates.makeAsyncIterator()
        guard case .roap(let message, "leg") = await updates.next() else { Issue.record("Missing call update"); return }
        #expect(message == RoapMessage(.ok, seq: 3))
    }

    @Test func reconnectResetsBackoffAndGivesUpAfterThreeConsecutiveFailures() async throws {
        let update = Socket(.string("""
            {"data":{"eventType":"conversation.activity","activity":{
              "verb":"add","target":{"id":"r"},"object":{"objectType":"reaction2Summary"}}}}
            """))
        let sockets = [Socket(), Socket(), update, Socket(), Socket()]
        var attempts = 0
        var waits: [Duration] = []
        do {
            try await client.run(open: { _, _ in
                defer { attempts += 1 }
                return sockets.indices.contains(attempts) ? sockets[attempts] : Socket()
            }, retryDelay: { duration in
                waits.append(duration)
                if waits.count >= sockets.count { throw CancellationError() }
            }, onEvent: record)
            Issue.record("Expected a connection failure")
        } catch let error as URLError {
            #expect(error.code == .networkConnectionLost)
        }
        #expect(attempts == sockets.count)
        #expect(waits == [.seconds(2), .seconds(4), .seconds(2), .seconds(4)])
        #expect(events.withLock { $0 } == [
            "reconnecting", "refresh", "reconnecting", "refresh", "connected", "details/r",
            "reconnecting", "refresh", "reconnecting", "refresh",
        ])
        for socket in sockets {
            #expect(socket.closed.withLock { $0 })
            #expect(await socket.sent.first?.type == "authorization")
        }
    }

    @Test func cancellationClosesTheSocketWithoutAcknowledgingLaterFrames() async throws {
        let socket = Socket(.string(#"{"type":"pong"}"#), .string(#"{"id":"late"}"#))
        let listener = Task {
            try await client.run(open: { _, _ in socket }, retryDelay: { _ in throw CancellationError() }) { event in
                record(event)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { try await listener.value } catch is CancellationError {}
        #expect(events.withLock { $0 } == ["connected"])
        #expect(await socket.sent.map(\.type) == ["authorization"])
        #expect(socket.closed.withLock { $0 })
    }
}
