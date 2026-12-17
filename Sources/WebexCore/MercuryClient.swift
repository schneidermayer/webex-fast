import Foundation

struct MercuryClient: Sendable {
    let services: WebexServices
    let session: URLSession
    let calls: LocusClient

    func run(onEvent: @Sendable (WebexEvent) -> Void) async throws {
        let device = try await services.device()
        let keys = try await services.keys()
        let url = device.socket.appending(queryItems: [
            URLQueryItem(name: "outboundWireFormat", value: "text"), URLQueryItem(name: "bufferStates", value: "true"),
            URLQueryItem(name: "aliasHttpStatus", value: "true"),
        ])
        var failures = 0
        while !Task.isCancelled {
            let socket = session.webSocketTask(with: url)
            socket.maximumMessageSize = 16 << 20
            socket.resume()
            var connected = false
            do {
                try await listen(socket, keys: keys, connected: &connected, onEvent: onEvent)
            } catch {
                await keys.socket(connected: false)
                await calls.receive(.disconnected)
                try Task.checkCancellation()
                failures = connected ? 1 : failures + 1
                guard failures < 3 else { throw error }
                onEvent(.connection(.reconnecting))
                try await Task.sleep(for: .seconds(2 * failures))
                onEvent(.refresh)
            }
        }
    }

    private func listen(_ socket: URLSessionWebSocketTask, keys: KMSClient, connected: inout Bool,
                        onEvent: @Sendable (WebexEvent) -> Void) async throws {
        var heartbeat: Task<Void, Never>?
        defer {
            heartbeat?.cancel()
            socket.cancel(with: .goingAway, reason: nil)
        }
        try await socket.sendJSON([
            "id": UUID().uuidString, "type": "authorization", "data": ["token": "Bearer \(try await services.access())"],
        ])
        heartbeat = socket.pingAfterDelay()
        while !Task.isCancelled {
            let data: Data = switch try await socket.receive() {
            case .data(let data): data
            case .string(let text): Data(text.utf8)
            @unknown default: Data()
            }
            guard let frame = try? JSONDecoder().decode(Frame.self, from: data) else { continue }
            if let id = frame.id {
                if frame.type == "ping" {
                    try await socket.sendJSON(["type": "pong", "id": id])
                } else if frame.type != "pong" {
                    try await socket.sendJSON(["type": "ack", "messageId": id])
                }
            }
            if frame.type == "pong" {
                heartbeat?.cancel()
                heartbeat = socket.pingAfterDelay()
            }
            if !connected {
                connected = true
                await keys.socket(connected: true)
                onEvent(.connection(.connected))
                await calls.receive(.connected)
            }
            // Never wait for a key here: its reply arrives on this same socket.
            if let messages = frame.encryptionMessages { await keys.receive(messages) }
            if let signal = frame.signal { await calls.receive(signal) }
            if let event = frame.event { onEvent(event) }
        }
    }

    struct Frame: Decodable {
        let id: String?
        let type: String?
        let data: Payload?

        struct Payload: Decodable {
            let eventType: String?
            let activity: JSON?
            let encryption: JSON?
            let locusUrl, locus, stateElementsMessage, message, correlationId: JSON?
        }

        var encryptionMessages: [String]? {
            guard data?.eventType == "encryption.kms_message" else { return nil }
            return data?.encryption?.kmsMessages.array.compactMap(\.string)
        }

        // Mercury activity content can be encrypted. Fetch displayable messages from REST.
        var event: WebexEvent? {
            guard data?.eventType?.hasPrefix("conversation.activity") == true,
                  let activity = data?.activity, let room = activity.target.id.string else { return nil }
            let object = activity.object
            let kind = activity["parent"]["type"].string ?? object["parent"]["type"].string
            switch activity.verb.string {
            case "add" where object.objectType.string?.hasPrefix("reaction2") == true: return .details(room: room)
            case "delete" where kind?.hasPrefix("reaction") == true: return .details(room: room)
            case "acknowledge":
                guard let person = activity.actor.entryUUID.string ?? activity.actor.id.string else { return nil }
                return .seen(room: room, person: .webexPerson(person), date: activity.published.date ?? .now)
            case "delete": return .activity(room: room, deleted: object.id.string)
            case "post", "share": return .activity(room: room, message: kind == "edit" ? nil : activity.id.string)
            case "update", "edit": return .activity(room: room)
            case "add", "leave", "remove", "assign", "unassign", "updateTitle": return .refresh
            default: return nil
            }
        }
    }
}

private extension URLSessionWebSocketTask {
    func sendJSON(_ object: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try await send(.string(String(decoding: data, as: UTF8.self)))
    }

    func pingAfterDelay() -> Task<Void, Never> {
        Task {
            do {
                try await Task.sleep(for: .seconds(15))
                try await sendJSON(["type": "ping", "id": UUID().uuidString])
                try await Task.sleep(for: .seconds(14))
            } catch { if Task.isCancelled { return } }
            cancel(with: .goingAway, reason: nil)
        }
    }
}

extension String {
    /// Public ids are base64 of `ciscospark://<cluster>/<type>/<uuid>`. The cluster can contain colons,
    /// as in `urn:TEAM:eu-central-1_k`, which `URL` rejects.
    private var webexParts: [Substring]? {
        let padded = self + String(repeating: "=", count: (4 - utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), let decoded = String(data: data, encoding: .utf8),
              decoded.hasPrefix("ciscospark://") else { return nil }
        let parts = decoded.dropFirst("ciscospark://".count).split(separator: "/")
        return parts.count >= 3 ? parts : nil
    }

    var webexResourceId: String { webexParts.map { String($0[2]) } ?? self }
    var webexCluster: String? { webexParts.map { String($0[0]) } }

    func webexMessageId(_ id: String) -> String { webexId("MESSAGE", id) }

    func webexId(_ type: String, _ id: String) -> String {
        guard let cluster = webexCluster, id.webexParts == nil else { return id }
        return Self.webexId(cluster, type, id)
    }

    /// People always belong to the `us` cluster.
    static func webexPerson(_ id: String) -> String { webexId("us", "PEOPLE", id) }

    private static func webexId(_ cluster: String, _ type: String, _ id: String) -> String {
        Data("ciscospark://\(cluster)/\(type)/\(id)".utf8).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }
}
