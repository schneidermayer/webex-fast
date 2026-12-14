import Foundation

struct MercuryClient: Sendable {
    let token: String
    let tokens: SessionTokens?
    let session: URLSession

    func run(onEvent: @Sendable (WebexEvent) -> Void) async throws {
        let url = try await registerDevice()
        var failures = 0
        while !Task.isCancelled {
            let socket = session.webSocketTask(with: url)
            socket.resume()
            var connected = false
            do {
                try await listen(socket, connected: &connected, onEvent: onEvent)
            } catch {
                try Task.checkCancellation()
                failures = connected ? 1 : failures + 1
                guard failures < 3 else { throw error }
                onEvent(.connection(.reconnecting))
                try await Task.sleep(for: .seconds(2 * failures))
                onEvent(.refresh)
            }
        }
    }

    private func registerDevice() async throws -> URL {
        struct Device: Decodable { let webSocketUrl: URL }
        var request = URLRequest(url: URL(string: "https://wdm-a.wbx2.com/wdm/api/v1/devices")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(try await tokens?.access() ?? token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode([
            "deviceName": "webex-lite", "deviceType": "DESKTOP", "model": "macOS",
            "localizedModel": "macOS", "systemName": "macOS",
            "systemVersion": ProcessInfo.processInfo.operatingSystemVersionString,
        ])
        let (data, _) = try await session.data(for: request)
        let url = try JSONDecoder().decode(Device.self, from: data).webSocketUrl
        guard url.scheme == "wss", let host = url.host,
              host.hasSuffix(".wbx2.com") || host.hasSuffix(".webex.com")
        else { throw URLError(.badServerResponse) }
        return url
    }

    private func listen(_ socket: URLSessionWebSocketTask, connected: inout Bool, onEvent: @Sendable (WebexEvent) -> Void) async throws {
        var heartbeat: Task<Void, Never>?
        defer {
            heartbeat?.cancel()
            socket.cancel(with: .goingAway, reason: nil)
        }
        try await socket.sendJSON([
            "id": UUID().uuidString, "type": "authorization", "data": ["token": "Bearer \(try await tokens?.access() ?? token)"],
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
                } else {
                    try await socket.sendJSON(["type": "ack", "messageId": id])
                }
            }
            if frame.type == "pong" {
                heartbeat?.cancel()
                heartbeat = socket.pingAfterDelay()
            }
            if !connected {
                connected = true
                onEvent(.connection(.connected))
            }
            if let event = frame.event { onEvent(event) }
        }
    }

    struct Frame: Decodable {
        let id: String?
        let type: String?
        let data: Payload?

        struct Payload: Decodable {
            let eventType: String?
            let activity: Activity?
        }

        struct Activity: Decodable {
            struct Reference: Decodable { let id: String? }
            let id: String?
            let verb: String
            let target: Reference?
            let object: Reference?
        }

        // Mercury activity content can be encrypted. Fetch displayable messages from REST.
        var event: WebexEvent? {
            guard data?.eventType?.hasPrefix("conversation.activity") == true,
                  let activity = data?.activity, let room = activity.target?.id else { return nil }
            switch activity.verb {
            case "delete": return .activity(room: room, deleted: activity.object?.id)
            case "post", "share": return .activity(room: room, message: activity.id)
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
    private var webexURI: URL? {
        let padded = self + String(repeating: "=", count: (4 - utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), let decoded = String(data: data, encoding: .utf8),
              let uri = URL(string: decoded), uri.scheme == "ciscospark" else { return nil }
        return uri
    }

    var webexResourceId: String { webexURI?.lastPathComponent ?? self }

    func webexMessageId(_ id: String) -> String {
        guard let cluster = webexURI?.host, id.webexURI == nil else { return id }
        return Data("ciscospark://\(cluster)/MESSAGE/\(id)".utf8).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }
}
