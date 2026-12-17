import Foundation

public enum CallTarget: Equatable, Sendable {
    /// Rings one person, by email address.
    case person(String)
    case space(String)
    /// The meeting page is the fallback when the meeting can’t be joined directly.
    case meeting(address: String, page: URL?)
    case incoming(URL)
}

enum CallSignal: Equatable, Sendable {
    case connected
    case changed(URL, elements: [JSON])
    case roap(RoapMessage, correlation: String)
}

enum CallUpdate: Sendable {
    case locus(Locus)
    case gone(URL)
    case roap(RoapMessage, correlation: String)
}

extension MercuryClient.Frame {
    /// Call events carry partial state, so they only tell which call to read again.
    var signal: CallSignal? {
        guard let data, let type = data.eventType, type.hasPrefix("locus.") else { return nil }
        if type == "locus.message.roap" {
            guard let message = data.message.flatMap(RoapMessage.init), let id = data.correlationId?.string else { return nil }
            return .roap(message, correlation: id)
        }
        let state = data.stateElementsMessage ?? .null
        guard let url = data.locusUrl?.url ?? data.locus?["url"].url ?? state.locusUrl.url else { return nil }
        return .changed(url, elements: state.locusStateElements.array)
    }
}

/// Signalling for calls: who is invited, who joined, and the media negotiation.
actor LocusClient {
    struct Leg: Sendable {
        let call: URL
        let correlation: String
        var mediaId = ""
        var audioMuted = false
        var videoMuted = false
    }

    struct Reply: Sendable {
        var locus: Locus?
        let mediaId: String?
        let roap: RoapMessage?

        init(_ json: JSON) {
            let locus = Locus(json.locus)
            self.locus = locus.isComplete ? locus : nil
            let media = json.mediaConnections.array.first ?? .null
            mediaId = media.mediaId.string
            let sdp = media.remoteSdp.string.flatMap { try? JSON(Data($0.utf8)) } ?? .null
            roap = RoapMessage(sdp.roapMessage)
        }
    }

    nonisolated let updates: AsyncStream<CallUpdate>
    private let output: AsyncStream<CallUpdate>.Continuation
    private let services: WebexServices
    private var latest: [URL: Locus] = [:]
    private var reading = Set<URL>()
    private var outdated = Set<URL>()
    private var routes: [String: String] = [:]
    private var mediaQueue: Task<Void, Never>?

    init(services: WebexServices) {
        self.services = services
        (updates, output) = AsyncStream.makeStream()
    }

    // MARK: Events

    func receive(_ signal: CallSignal) {
        switch signal {
        case .connected:
            Task { await scan() }
        case .changed(let url, let elements):
            if !elements.isEmpty, latest[url]?.revision == nil {
                latest[url] = Locus(url: url, elements: elements, over: latest[url])
            }
            refresh(url)
        case .roap(let message, let correlation):
            output.yield(.roap(message, correlation: correlation))
        }
    }

    func refresh(_ url: URL) {
        outdated.insert(url)
        guard WebexServices.trusts(url), reading.insert(url).inserted else { return }
        Task {
            var retried = false
            while outdated.remove(url) != nil {
                do {
                    publish(try await read(url), at: url)
                } catch let error as WebexServices.Failure where [403, 404, 410].contains(error.status) {
                    latest[url] = nil
                    output.yield(.gone(url))
                } catch let error as WebexServices.Failure where [429, 503].contains(error.status) && !retried {
                    retried = true
                    outdated.insert(url)
                    try? await Task.sleep(for: .seconds(2))
                } catch {}
            }
            reading.remove(url)
        }
    }

    private func read(_ url: URL) async throws -> Locus {
        let locus = Locus(try await send("GET", url).0)
        return locus.isComplete ? locus : latest[url] ?? locus
    }

    private func publish(_ locus: Locus, at url: URL) {
        guard locus.isComplete else { return }
        if let known = latest[url]?.revision, let revision = locus.revision, revision < known { return }
        latest[url] = locus.isActive ? locus : nil
        output.yield(.locus(locus))
    }

    /// Finds calls that started, changed or ended while no events arrived.
    private func scan() async {
        latest.keys.forEach(refresh)
        guard let base = try? await services.address(of: "locus"),
              let list = try? await send("GET", base.appending(path: "loci")).0 else { return }
        var calls = list.loci.array
        for cluster in list.remoteLocusClusterUrls.array.compactMap(\.url) {
            calls += (try? await send("GET", cluster).0.loci.array) ?? []
        }
        for call in calls.map(Locus.init) {
            guard let url = call.url else { continue }
            if call.isComplete { publish(call, at: url) } else { refresh(url) }
        }
        let known = Set(calls.compactMap { $0["url"].url })
        list.locusUrls.array.compactMap(\.url).filter { !known.contains($0) }.forEach(refresh)
    }

    // MARK: Calls

    func device() async throws -> URL { try await services.device().url }

    func join(_ target: CallTarget, correlation: String) async throws -> Reply {
        let device = try await device()
        var body = Self.joinBody(device: device, correlation: correlation, roap: .relayRequest)
        let url: URL
        switch target {
        case .person(let address), .meeting(let address, _):
            body["invitee"] = ["address": .string(address)]
            url = try await services.address(of: "locus").appending(path: "loci/call")
        case .space(let id):
            url = try await callAddress(space: id).appending(path: "participant")
        case .incoming(let call):
            url = call.appending(path: "participant")
        }
        let json = try await send("POST", url, query: ["alternateRedirect": "true"], body: body).0
        guard let address = json.locus["url"].url else { throw URLError(.badServerResponse) }
        var reply = Reply(json)
        if reply.locus == nil { reply.locus = try await read(address) }
        latest[address] = reply.locus
        return reply
    }

    private func callAddress(space id: String) async throws -> URL {
        let base = try await services.address(of: "conversation", cluster: id.webexCluster)
        let conversation = try await send("GET", base.appending(path: "conversations/\(id.webexResourceId)"),
                                          query: ["activitiesLimit": "0"]).0
        guard let url = conversation.locusUrl.url else { throw WebexError.invalidInput("Calls aren’t available in this space.") }
        return url
    }

    func alert(_ call: URL) async {
        guard let device = try? await device() else { return }
        _ = try? await update(call, "participant/alert", Self.alertBody(device: device))
    }

    func decline(_ call: URL) async {
        guard let device = try? await device() else { return }
        _ = try? await update(call, "participant/decline", Self.declineBody(device: device))
    }

    func leave(_ leg: Leg, as participant: String) async {
        guard let device = try? await device() else { return }
        let body = Self.leaveBody(device: device, correlation: leg.correlation)
        _ = try? await update(leg.call, "participant/\(participant)/leave", body)
        latest[leg.call] = nil
    }

    /// Lifts a mute that the host set.
    func liftHostMute(_ leg: Leg) async throws {
        guard let id = latest[leg.call]?.me.id.string else { return }
        try await send("PATCH", leg.call.appending(path: "participant/\(id)/controls"),
                       body: ["audio": ["muted": false]])
        refresh(leg.call)
    }

    func keepAlive(_ url: URL) async throws { try await send("GET", url) }

    /// Sends the mute state, and a negotiation message if there is one. Requests never overlap.
    func media(_ leg: Leg, roap: RoapMessage? = nil) async throws -> Reply {
        let previous = mediaQueue
        let task = Task {
            await previous?.value
            return try await sendMedia(leg, roap: roap)
        }
        mediaQueue = Task { _ = try? await task.value }
        return try await task.value
    }

    private func sendMedia(_ leg: Leg, roap: RoapMessage?) async throws -> Reply {
        let device = try await device()
        for attempt in 0... {
            guard let locus = latest[leg.call], let me = locus.me["url"].url else { break }
            let body = Self.mediaBody(leg, device: device, roap: roap, sequence: locus.json.sequence)
            do {
                let reply = Reply(try await send("PUT", me.appending(path: "media"), body: body).0)
                if let locus = reply.locus { publish(locus, at: leg.call) }
                return reply
            } catch let error as WebexServices.Failure where [403, 409].contains(error.status) && attempt < 2 {
                // The address of this participant can change during a call.
                let current = try await read(leg.call)
                guard let address = current.me["url"].url, address != me else { throw error }
                publish(current, at: leg.call)
            }
        }
        throw WebexError.invalidInput("The call has ended.")
    }

    func share(_ leg: Leg, granted: Bool) async throws {
        guard let locus = latest[leg.call], let me = locus.me["url"].url, let url = locus.content["url"].url else {
            throw WebexError.invalidInput("Screen sharing isn’t available in this call.")
        }
        try await send("PUT", url, body: Self.floorBody(granted: granted, me: me, device: device()))
        refresh(leg.call)
    }

    private func update(_ call: URL, _ path: String, _ body: JSON) async throws {
        var body = body
        if let sequence = latest[call]?.json.sequence, sequence != .null { body["sequence"] = sequence }
        try await send("PUT", call.appending(path: path), body: body)
    }

    @discardableResult
    private func send(_ method: String, _ url: URL, query: [String: String] = [:],
                      body: JSON? = nil) async throws -> (JSON, HTTPURLResponse) {
        let header = "X-Cisco-Part-Route-Token"
        let route = Self.callId(url).flatMap { routes[$0] }
        let reply = try await services.send(method, url, query: query, body: body, headers: route.map { [header: $0] } ?? [:])
        if let token = reply.1.value(forHTTPHeaderField: header), let id = Self.callId(reply.0.locus["url"].url ?? url) {
            routes[id] = token == "null" ? nil : token
        }
        return reply
    }

    static func callId(_ url: URL) -> String? {
        url.path.firstMatch(of: /\/locus\/api\/v1\/loci\/([0-9A-Fa-f-]{36})/).map { String($0.1) }
    }

    // MARK: Request bodies

    static func device(_ url: URL) -> JSON { ["deviceType": "DESKTOP", "url": .string(url.absoluteString)] }
    private static let preferences: JSON = ["ipver": 0, "preferTranscoding": true]

    /// The service expects the negotiation as JSON inside a string.
    private static func local(_ sdp: JSON) -> JSON {
        .string((try? sdp.data).map { String(decoding: $0, as: UTF8.self) } ?? "{}")
    }

    static func joinBody(device url: URL, correlation: String, roap: RoapMessage) -> JSON {
        [
            "device": device(url), "usingResource": nil, "moveMediaToResource": false,
            "correlationId": .string(correlation), "respOnlySdp": true, "allowMultiDevice": true,
            "ensureConversation": false, "supportsNativeLobby": 1, "supportsV2E2EEncryption": false,
            "clientMediaPreferences": preferences,
            "localMedias": [["localSdp": local(["roapMessage": roap.json])]],
        ]
    }

    static func mediaBody(_ leg: Leg, device url: URL, roap: RoapMessage?, sequence: JSON) -> JSON {
        var sdp: JSON = ["audioMuted": .bool(leg.audioMuted), "videoMuted": .bool(leg.videoMuted)]
        var body: JSON = ["device": device(url), "correlationId": .string(leg.correlation)]
        if let roap {
            sdp["roapMessage"] = roap.json
            body["clientMediaPreferences"] = preferences
        } else {
            body["respOnlySdp"] = true
            body["usingResource"] = nil
            if sequence != .null { body["sequence"] = sequence }
        }
        body["localMedias"] = [["mediaId": .string(leg.mediaId), "localSdp": local(sdp)]]
        return body
    }

    static func alertBody(device url: URL) -> JSON {
        ["device": device(url), "correlationId": .string(UUID().uuidString.lowercased())]
    }

    static func declineBody(device url: URL) -> JSON { ["device": device(url)] }

    static func leaveBody(device url: URL, correlation: String) -> JSON {
        ["device": device(url), "usingResource": nil, "correlationId": .string(correlation)]
    }

    static func floorBody(granted: Bool, me: URL, device url: URL) -> JSON {
        guard granted else { return ["floor": ["disposition": "RELEASED"]] }
        let person = JSON.string(me.absoluteString)
        return ["floor": [
            "disposition": "GRANTED", "requester": ["url": person],
            "beneficiary": ["url": person, "devices": [device(url)]],
            "shareInstanceId": .string(UUID().uuidString.lowercased()),
        ]]
    }
}
