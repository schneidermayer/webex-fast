import CryptoKit
import Foundation

/// Fetches end-to-end encryption keys. Requests go over HTTP; replies arrive on the Mercury socket.
actor KMSClient {
    struct Key: Sendable {
        let k: String
        let kid: String
        let kty: String

        private var symmetric: SymmetricKey {
            get throws {
                guard let data = Data(base64URL: k), data.count == 32 else { throw JOSE.Failure.malformed }
                return SymmetricKey(data: data)
            }
        }

        func decrypt(_ token: String) throws -> String {
            String(decoding: try JOSE.open(token, key: symmetric), as: UTF8.self)
        }

        func encrypt(_ text: String) throws -> String {
            try JOSE.seal(Data(text.utf8), key: symmetric)
        }

        func reactionHMAC(parent: String, name: String) -> String {
            let source = #"{"k":"\#(k)","kid":"\#(kid)","kty":"\#(kty)"}"# + parent + name
            return HMAC<SHA256>.authenticationCode(for: Data(source.utf8), using: SymmetricKey(data: Data(parent.utf8)))
                .map { String(format: "%02x", $0) }.joined()
        }
    }

    private struct Server { let cluster: String; let kid: String; let key: SecKey }
    private struct Channel { let uri: String; let key: SymmetricKey; let expires: Date }

    private let services: WebexServices
    private let base: URL
    private let device: WebexServices.Device
    private var connected = false
    private var server: Server?
    private var channels: [String: Channel] = [:]
    private var handshake: Task<Channel, Error>?
    private var replies: [String: CheckedContinuation<JSON, Error>] = [:]
    private var keys: [String: Task<Key, Error>] = [:]

    init(services: WebexServices, base: URL, device: WebexServices.Device) {
        self.services = services
        self.base = base
        self.device = device
    }

    func key(_ uri: String) async throws -> Key {
        if let task = keys[uri] { return try await task.value }
        let task = Task {
            do { return try await retrieve(uri) } catch is TimeoutError {
                handshake = nil
                return try await retrieve(uri)
            }
        }
        keys[uri] = task
        do { return try await task.value } catch {
            // A refused key stays refused; anything else can be tried again.
            if (error as? WebexServices.Failure)?.isRefusal != true { keys[uri] = nil }
            throw error
        }
    }

    func socket(connected: Bool) {
        self.connected = connected
        guard !connected else { return }
        for reply in replies.values { reply.resume(throwing: Self.disconnected) }
        replies.removeAll()
    }

    func receive(_ messages: [String]) {
        for message in messages {
            guard let reply = try? open(message), let id = reply.requestId.string,
                  let waiting = replies.removeValue(forKey: id) else { continue }
            let status = reply.status.int ?? 200
            if status >= 400 {
                waiting.resume(throwing: WebexServices.Failure(status: status, code: reply.errorCode.int, message: reply.reason.string))
            } else {
                waiting.resume(returning: reply)
            }
        }
    }

    private func open(_ message: String) throws -> JSON {
        let header = try JOSE.header(of: message)
        if let server, header.kid == server.kid { return try JSON(JOSE.verify(message, key: server.key, kid: server.kid)) }
        guard let channel = header.kid.flatMap({ channels[$0] }) else { throw JOSE.Failure.unsupported(header.alg) }
        return try JSON(JOSE.open(message, key: channel.key))
    }

    private func retrieve(_ uri: String, redirected: Bool = false) async throws -> Key {
        let channel = try await channel()
        let reply = try await request("retrieve", uri) { try JOSE.seal($0, key: channel.key, kid: channel.uri) }
        if reply.errorCode.int == 301_002, !redirected, let next = reply.redirectUri.string {
            return try await retrieve(next, redirected: true)
        }
        let jwk = reply.key.jwk
        guard let k = jwk.k.string, let kty = jwk.kty.string else { throw JOSE.Failure.malformed }
        let thumbprint = Data(SHA256.hash(data: Data(#"{"k":"\#(k)","kty":"\#(kty)"}"#.utf8))).base64URL
        return Key(k: k, kid: jwk.kid.string ?? thumbprint, kty: kty)
    }

    private func channel() async throws -> Channel {
        if let handshake {
            let channel = try await handshake.value
            if channel.expires.timeIntervalSinceNow > 30 { return channel }
            if self.handshake == handshake { self.handshake = nil }
            return try await self.channel()
        }
        let task = Task { try await negotiate() }
        handshake = task
        do { return try await task.value } catch {
            if handshake == task { handshake = nil }
            throw error
        }
    }

    private func negotiate() async throws -> Channel {
        let server = try await identify()
        let secret = P256.KeyAgreement.PrivateKey()
        let point = secret.publicKey.rawRepresentation
        let jwk: JSON = [
            "kty": "EC", "crv": "P-256",
            "x": .string(Data(point.prefix(32)).base64URL), "y": .string(Data(point.suffix(32)).base64URL),
        ]
        let reply = try await request("create", server.cluster + "/ecdhe", extra: ["jwk": jwk]) {
            try JOSE.seal($0, to: server.key, kid: server.kid)
        }
        guard let uri = reply.key.uri.string,
              let x = reply.key.jwk.x.string.flatMap({ Data(base64URL: $0) }),
              let y = reply.key.jwk.y.string.flatMap({ Data(base64URL: $0) }) else { throw JOSE.Failure.malformed }
        let shared = try secret.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: x + y))
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data(), outputByteCount: 32)
        let channel = Channel(uri: uri, key: key, expires: reply.key.expirationDate.date ?? .now.addingTimeInterval(3000))
        channels = channels.filter { $0.value.expires > .now }
        channels[uri] = channel
        return channel
    }

    private func identify() async throws -> Server {
        if let server { return server }
        let (info, _) = try await services.send("GET", base.appending(path: "kms/\(device.userId)"))
        guard let cluster = info.kmsCluster.string, let raw = info.rsaPublicKey.string else { throw JOSE.Failure.malformed }
        let jwk = try JSON(Data(raw.utf8))
        guard let kid = jwk.kid.string, kid.hasPrefix("kms:"),
              let modulus = jwk.n.string.flatMap({ Data(base64URL: $0) }),
              let exponent = jwk.e.string.flatMap({ Data(base64URL: $0) }) else { throw JOSE.Failure.malformed }
        let found = Server(cluster: cluster, kid: kid, key: try JOSE.rsaKey(modulus: modulus, exponent: exponent))
        server = found
        return found
    }

    private func request(_ method: String, _ uri: String, extra: [String: JSON] = [:],
                         wrap: (Data) throws -> String) async throws -> JSON {
        for _ in 0..<40 where !connected { try await Task.sleep(for: .milliseconds(250)) }
        guard connected, let server else { throw Self.disconnected }
        let id = UUID().uuidString.lowercased()
        var body: [String: JSON] = [
            "method": .string(method), "uri": .string(uri), "requestId": .string(id),
            "client": ["clientId": .string(device.url.absoluteString), "credential": [
                "userId": .string(device.userId), "bearer": .string(try await services.access()),
            ]],
        ]
        body.merge(extra) { $1 }
        let envelope: JSON = ["destination": .string(server.cluster), "kmsMessages": [.string(try wrap(JSON.object(body).data))]]
        let url = base.appending(path: "kms/messages")
        return try await withCheckedThrowingContinuation { reply in
            replies[id] = reply
            Task {
                // The reply can arrive before this returns.
                do { try await services.send("POST", url, body: envelope) } catch { fail(id, error) }
                try? await Task.sleep(for: .seconds(12))
                fail(id, TimeoutError())
            }
        }
    }

    // Not a `URLError`, which would mark the whole app as offline.
    private static let disconnected = WebexError.invalidInput("The secure Webex connection isn’t ready. Try again in a moment.")

    private struct TimeoutError: LocalizedError {
        var errorDescription: String? { "Webex didn’t return an encryption key. Try again." }
    }

    private func fail(_ id: String, _ error: Error) {
        replies.removeValue(forKey: id)?.resume(throwing: error)
    }
}
