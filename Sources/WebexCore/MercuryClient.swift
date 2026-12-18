import Foundation

protocol MercurySocket: Sendable {
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func receive() async throws -> URLSessionWebSocketTask.Message
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
}

extension URLSessionWebSocketTask: MercurySocket {}

struct MercuryClient: Sendable {
    let services: WebexServices
    let session: URLSession
    let calls: LocusClient

    func run(
        open: (URLSession, URL) -> any MercurySocket = { session, url in
            let socket = session.webSocketTask(with: url)
            socket.maximumMessageSize = 16 << 20
            socket.resume()
            return socket
        },
        retryDelay: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onEvent: @Sendable (WebexEvent) -> Void
    ) async throws {
        let keys = try await services.keys()
        let device = try await services.device()
        let url = device.socket.appending(queryItems: [
            URLQueryItem(name: "outboundWireFormat", value: "text"), URLQueryItem(name: "bufferStates", value: "true"),
            URLQueryItem(name: "aliasHttpStatus", value: "true"),
        ])
        var failures = 0
        while !Task.isCancelled {
            let socket = open(session, url)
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
                try await retryDelay(.seconds(2 * failures))
                onEvent(.refresh)
            }
        }
    }

    private func listen(_ socket: any MercurySocket, keys: KMSClient, connected: inout Bool,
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
            guard let frame = try? Frame(data) else { continue }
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

    struct Frame {
        let id: String?
        let type: String?
        let data: JSON
        private var eventType: String { data.eventType.string ?? "" }

        init(_ message: Data) throws {
            let json = try JSON(message)
            id = json.id.string
            type = json.type.string
            data = json["data"]
        }

        var encryptionMessages: [String]? {
            eventType == "encryption.kms_message" ? data.encryption.kmsMessages.array.compactMap(\.string) : nil
        }

        // Mercury activity content can be encrypted. Fetch displayable messages from REST.
        var event: WebexEvent? {
            if eventType == "status.start_typing" || eventType == "status.stop_typing" {
                guard let room = data.conversationId.string, let person = data.actor.id.string else { return nil }
                return .typing(room: room, person: .webexPerson(person), active: eventType == "status.start_typing")
            }
            let activity = data.activity
            guard eventType.hasPrefix("conversation.activity"), let room = activity.target.id.string else { return nil }
            let object = activity.object
            let kind = activity["parent"]["type"].string ?? object["parent"]["type"].string
            switch activity.verb.string {
            case "add" where object.objectType.string?.hasPrefix("reaction2") == true: return .details(room: room)
            case "delete" where kind?.hasPrefix("reaction") == true: return .details(room: room)
            case "acknowledge":
                guard let person = activity.actor.entryUUID.string ?? activity.actor.id.string else { return nil }
                return .seen(room: room, person: .webexPerson(person), date: activity.published.date ?? .now)
            case "delete": return .activity(room: room, deleted: object.id.string)
            case "post", "share":
                guard kind == "edit" else { return .activity(room: room, message: activity.id.string) }
                guard let id = activity["parent"]["id"].string ?? object["parent"]["id"].string else { return .activity(room: room) }
                return .edited(room: room, message: id)
            case "update", "edit": return .activity(room: room)
            case "add", "leave", "remove", "assign", "unassign", "updateTitle": return .refresh
            default: return nil
            }
        }
    }
}

private extension MercurySocket {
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
