import Foundation

final class MercuryClient: @unchecked Sendable {
    private static let wdmURL = URL(string: "https://wdm-a.wbx2.com/wdm/api/v1/devices")!

    private let token: String
    private let session: URLSession

    init(token: String, session: URLSession = .shared) {
        self.token = token
        self.session = session
    }

    func run(onEvent: @escaping @Sendable (WebexEvent) -> Void) async throws {
        let wsURL = try await registerDevice()
        var backoff: UInt64 = 2

        while !Task.isCancelled {
            let ws = session.webSocketTask(with: wsURL)
            ws.resume()
            do {
                try await authenticate(ws)
                backoff = 2
                onEvent(.connected)
                try await receiveLoop(ws, onEvent: onEvent)
            } catch {
                ws.cancel(with: .goingAway, reason: nil)
                if Task.isCancelled { return }
                onEvent(.disconnected("Reconnecting in \(backoff)s"))
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 30)
            }
        }
    }

    private func registerDevice() async throws -> URL {
        var req = URLRequest(url: Self.wdmURL)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "deviceName": "webex-lite",
            "deviceType": "DESKTOP",
            "model": "macOS",
            "localizedModel": "macOS",
            "systemName": "macOS",
            "systemVersion": "14.0",
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawURL = json["webSocketUrl"] as? String,
              let url = URL(string: rawURL)
        else {
            throw WebexError.httpStatus(code, "WDM device registration failed")
        }
        return url
    }

    private func authenticate(_ ws: URLSessionWebSocketTask) async throws {
        let auth: [String: Any] = [
            "id": UUID().uuidString,
            "type": "authorization",
            "data": ["token": "Bearer \(token)"],
        ]
        let data = try JSONSerialization.data(withJSONObject: auth)
        try await ws.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func receiveLoop(
        _ ws: URLSessionWebSocketTask,
        onEvent: @escaping @Sendable (WebexEvent) -> Void
    ) async throws {
        while !Task.isCancelled {
            let msg = try await ws.receive()
            let data: Data = switch msg {
            case .data(let d): d
            case .string(let s): Data(s.utf8)
            @unknown default: Data()
            }
            guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            if let id = frame["id"] as? String, frame["type"] as? String == "ping" {
                let pong = try JSONSerialization.data(withJSONObject: ["id": id, "type": "pong"])
                try? await ws.send(.string(String(decoding: pong, as: UTF8.self)))
                continue
            }

            if let body = frame["data"] as? [String: Any],
               let eventType = body["eventType"] as? String,
               eventType.hasPrefix("conversation.activity"),
               let activity = body["activity"] as? [String: Any],
               let verb = activity["verb"] as? String,
               let target = activity["target"] as? [String: Any],
               let roomId = target["id"] as? String
            {
                let obj = activity["object"] as? [String: Any]
                let actor = activity["actor"] as? [String: Any]
                let id = (activity["id"] as? String) ?? UUID().uuidString

                if verb == "delete" {
                    onEvent(.messageDeleted(id: id, roomId: roomId))
                } else if let text = obj?["displayName"] as? String ?? obj?["content"] as? String {
                    let message = Message(
                        id: id,
                        roomId: roomId,
                        parentId: (activity["parent"] as? [String: Any])?["id"] as? String,
                        personId: (actor?["id"] as? String) ?? "unknown",
                        personName: (actor?["displayName"] as? String) ?? "Webex User",
                        personEmail: (actor?["emailAddress"] as? String) ?? "",
                        text: text,
                        created: .now
                    )
                    onEvent(.messageReceived(message))
                }
            }
        }
    }
}
