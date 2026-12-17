import Foundation
@testable import WebexCore

/// A stand-in for the Webex call service with one call in it.
final class CallServer: URLProtocol, @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: JSON
        /// The negotiation message or mute state inside a media request.
        var local: JSON {
            body.localMedias.array.first?.localSdp.string.flatMap { try? JSON(Data($0.utf8)) } ?? .null
        }
    }

    struct State: Sendable {
        var locus = CallServer.locus()
        var requests: [Request] = []
        var relayOverSocket = false
        var rejectsJoin = false
        var hangs = false
        /// The join works, but its reply never arrives.
        var losesJoin = false
        var joinReply: JSON?
        /// The state of the call once it is joined.
        var joined: JSON?
        var failingReads = 0
        var slowRegistration = false
        var otherCalls: [String: JSON] = [:]
        var revision = 10
        var answer: @Sendable (String) async throws -> String = { _ in CallServer.sdp }
    }

    static let host = "https://locus-k.wbx2.com/locus/api/v1"
    static let call = URL(string: "\(host)/loci/11111111-2222-3333-4444-555555555555")!
    static let device = URL(string: "https://wdm-k.wbx2.com/wdm/api/v1/devices/mine")!
    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    static func reset() { change { $0 = State() } }

    @discardableResult
    static func change<T>(_ body: (inout State) -> T) -> T { lock.withLock { body(&state) } }

    static func update(_ body: (inout JSON) -> Void) {
        change { state in
            body(&state.locus)
            state.revision += 1
            state.locus["sequence"] = ["entries": [.int(state.revision)]]
        }
    }

    static var requests: [Request] { change { $0.requests } }
    static var roap: [String] { requests.compactMap { $0.local.roapMessage.messageType.string } }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CallServer.self]
        return URLSession(configuration: config)
    }

    static func locus(me: String = "JOINED", peer: String? = "NOTIFIED", type: String = "CALL", alert: String? = "NONE",
                      creator: Bool = true, state: String = "ACTIVE", started: String = "2026-12-17T10:00:00Z") -> JSON {
        func person(_ id: String, _ name: String, _ state: String, creator: Bool) -> JSON {
            ["id": .string(id), "identity": .string("\(id)-identity"), "url": .string("\(call)/participant/\(id)"),
             "state": .string(state), "type": "USER", "isCreator": .bool(creator),
             "person": ["id": .string("\(id)-identity"), "name": .string(name)],
             "status": ["audioStatus": "SENDRECV", "videoStatus": "RECVONLY"],
             "controls": ["audio": ["muted": false], "video": ["muted": false]]]
        }
        var own = person("me", "Hannes", me, creator: creator)
        if let alert { own["alertType"] = ["action": .string(alert)] }
        own["devices"] = [["url": .string(device.absoluteString), "state": .string(me)]]
        return [
            "url": .string(call.absoluteString), "conversationUrl": "https://conv-k.wbx2.com/conversation/api/v1/conversations/r1",
            "fullState": ["active": .bool(state == "ACTIVE"), "state": .string(state), "type": .string(type), "lastActive": .string(started)],
            "self": own, "participants": .array([own] + (peer.map { [person("peer", "Elena", $0, creator: !creator)] } ?? [])),
            "mediaShares": [["name": "content", "url": .string("\(call)/mediashares/content")]],
            "sequence": ["entries": [10]],
        ]
    }

    static let sdp = [
        "v=0", "o=- 1 1 IN IP4 127.0.0.1", "s=-", "t=0 0",
        "m=audio 5000 UDP/TLS/RTP/SAVPF 111", "c=IN IP4 192.0.2.1", "a=ice-ufrag:u", "a=ice-pwd:p", "a=mid:0",
        "a=extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level", "a=rtpmap:111 opus/48000/2",
        "a=candidate:1 1 UDP 1 192.0.2.1 5000 typ host",
        "m=video 5001 UDP/TLS/RTP/SAVPF 96 97", "c=IN IP4 192.0.2.1", "a=ice-ufrag:u", "a=ice-pwd:p", "a=mid:1",
        "a=rtpmap:96 H264/90000", "a=fmtp:96 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f",
        "a=rtpmap:97 rtx/90000", "a=fmtp:97 apt=96", "a=candidate:1 1 UDP 1 192.0.2.1 5001 typ host",
        "m=video 5002 UDP/TLS/RTP/SAVPF 96", "c=IN IP4 192.0.2.1", "a=ice-ufrag:u", "a=ice-pwd:p", "a=mid:2",
        "a=rtpmap:96 H264/90000", "a=fmtp:96 packetization-mode=1;profile-level-id=640c34",
        "a=candidate:1 1 UDP 1 192.0.2.1 5002 typ host", "a=candidate:2 1 xTLS 1 192.0.2.1 443 typ host",
    ].map { $0 + "\r\n" }.joined()

    // MARK: URLProtocol

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Task { @Sendable in
            guard let (status, body, headers) = await reply() else {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: (try? body.data) ?? Data())
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private func reply() async -> (Int, JSON, [String: String])? {
        let url = request.url!
        let body = (try? JSON(request.bodyData)) ?? .null
        let entry = Request(method: request.httpMethod ?? "", path: url.path, headers: request.allHTTPHeaderFields ?? [:], body: body)
        let state = Self.change { state in
            if !entry.path.contains("/devices") { state.requests.append(entry) }
            return state
        }
        func answer(_ roap: JSON) -> JSON {
            let state = Self.change { $0 }
            let sdp = String(decoding: (try? JSON.object(["roapMessage": roap]).data) ?? Data(), as: UTF8.self)
            return ["locus": state.locus, "mediaConnections": [["mediaId": "media", "type": "SDP", "remoteSdp": .string(sdp)]]]
        }
        let relay: JSON = ["messageType": "TURN_DISCOVERY_RESPONSE", "version": "2", "seq": 0, "headers": [
            "noOkInTransaction", "x-cisco-turn-username=user", "x-cisco-turn-password=secret",
            "x-cisco-turn-url=", "x-cisco-turn-url=turns:turn.example.org:443?transport=tcp",
        ]]
        switch (entry.method, url.path) {
        case (_, let path) where path.hasSuffix("/catalog"):
            return (200, ["serviceLinks": ["locus": .string(Self.host), "wdm": "https://wdm-k.wbx2.com/wdm/api/v1", "identity": "https://identity.webex.com",
                                           "conversation": "https://conv-k.wbx2.com/conversation/api/v1"]], [:])
        case (_, let path) where path.contains("/devices"):
            if state.slowRegistration { try? await Task.sleep(for: .milliseconds(300)) }
            return (200, ["url": .string(Self.device.absoluteString), "webSocketUrl": "wss://mercury-k.wbx2.com/v1", "userId": "me"], [:])
        case ("GET", let path) where path.hasSuffix("/conversations/r1"):
            return (200, ["url": .string(url.absoluteString), "participants": ["items": [["emailAddress": "me@example.org", "entryUUID": "me"]]]], [:])
        case ("GET", let path) where path.hasSuffix("/Users/me"):
            return (200, ["trainSiteNames": ["example.webex.com"]], [:])
        case ("POST", let path) where path.hasSuffix("/spaceInstant"):
            return (200, ["meetingJoinUrl": "https://example.webex.com/join", "permissionToken": "permission"], [:])
        case ("POST", let path) where path.hasSuffix("/meetingInfo"):
            return (200, ["permissionToken": "permission"], [:])
        case ("GET", let path) where path.hasSuffix("/loci"):
            return (200, ["loci": [state.locus], "locusUrls": []], [:])
        case ("POST", _):
            if state.hangs { try? await Task.sleep(for: .milliseconds(300)) }
            if state.losesJoin {
                Self.update {
                    $0.updateSelf(["devices": [["url": .string(Self.device.absoluteString), "correlationId": body.correlationId]]])
                }
                return nil
            }
            if let joined = state.joined { Self.change { $0.locus = joined } }
            if let reply = state.joinReply { return (200, reply, [:]) }
            if state.rejectsJoin { return (423, ["errorCode": 2_423_005, "message": "Password required"], [:]) }
            return (200, state.relayOverSocket ? ["locus": state.locus] : answer(relay), ["X-Cisco-Part-Route-Token": "route"])
        case ("PUT", let path) where path.hasSuffix("/media"):
            let roap = entry.local.roapMessage
            if roap.messageType == "TURN_DISCOVERY_REQUEST" { return (200, answer(relay), [:]) }
            guard ["OFFER", "OFFER_RESPONSE"].contains(roap.messageType.string) else { return (200, ["locus": state.locus], [:]) }
            guard let sdp = try? await state.answer(roap.sdps.array.first?.string ?? "") else { return (500, .null, [:]) }
            return (200, answer(["messageType": "ANSWER", "version": "2", "seq": roap.seq, "sdps": [.string(sdp)],
                                 "headers": ["noOkInTransaction"]]), [:])
        case ("PUT", let path) where path.hasSuffix("/mediashares/content"):
            let floor = body.floor
            Self.update { locus in
                var share = locus.mediaShares.array[0]
                share["floor"] = floor.disposition == "GRANTED"
                    ? ["disposition": "GRANTED", "beneficiary": ["id": "me"]] : ["disposition": "RELEASED"]
                locus["mediaShares"] = [share]
            }
            return (200, .null, [:])
        case ("GET", let path) where state.otherCalls[path] != nil:
            return (200, state.otherCalls[path]!, [:])
        case ("GET", Self.call.path):
            if state.failingReads > 0 {
                Self.change { $0.failingReads -= 1 }
                return (500, .null, [:])
            }
            return (200, state.locus, [:])
        default:
            return (200, .null, [:])
        }
    }
}

extension JSON {
    mutating func updateSelf(_ changes: [String: JSON]) {
        var own = self["self"]
        for (key, value) in changes { own[key] = value }
        self["self"] = own
    }
}

extension URLRequest {
    /// URLSession hands the body to a URLProtocol as a stream.
    var bodyData: Data {
        guard let stream = httpBodyStream else { return httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 65_536)
        var data = Data()
        while case let count = stream.read(&bytes, maxLength: bytes.count), count > 0 { data.append(bytes, count: count) }
        return data
    }
}
