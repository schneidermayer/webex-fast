import CryptoKit
import Foundation
import Security
import Testing
@testable import WebexCore

/// Only the Webex endpoints are simulated. The client negotiates a fresh channel,
/// sends encrypted requests over HTTP and receives replies through KMSClient.receive.
@MainActor
final class ConversationServer {
    private final class Fixture: URLProtocol, @unchecked Sendable {
        // Each parallel test has its own token and channel.
        @MainActor static let servers = NSMapTable<NSString, ConversationServer>.strongToWeakObjects()

        @MainActor private static func server(for request: URLRequest) -> ConversationServer? {
            guard let token = request.value(forHTTPHeaderField: "Authorization") else { return nil }
            return servers.object(forKey: token as NSString)
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            Task { @Sendable in
                do {
                    guard let server = await Self.server(for: request), let url = request.url else { throw URLError(.badURL) }
                    let data = try await server.reply(to: request, url: url).data
                    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: data)
                    client?.urlProtocolDidFinishLoading(self)
                } catch { client?.urlProtocol(self, didFailWithError: error) }
            }
        }
    }

    let api: WebexAPI
    let room = KMSClient.Key(k: SymmetricKey(size: .bits256).bytes.base64URL, kid: "kms://room", kty: "oct")
    let parent = KMSClient.Key(k: SymmetricKey(size: .bits256).bytes.base64URL, kid: "kms://parent", kty: "oct")
    private static let signingKey = SecKeyCreateRandomKey(
        [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil
    )
    private let rsa: SecKey
    private var channel: SymmetricKey?
    private(set) var requests: [String] = []
    private(set) var posts: [JSON] = []

    init() throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        let token = UUID().uuidString
        api = WebexAPI(token: token, session: URLSession(configuration: config))
        rsa = try #require(Self.signingKey)
        Fixture.servers.setObject(self, forKey: "Bearer \(token)" as NSString)
    }

    private func reply(to request: URLRequest, url: URL) async throws -> JSON {
        if url.path.hasPrefix("/conversations/"), url.host != "eu.wbx2.com" { throw URLError(.badURL) }
        switch (request.httpMethod, url.path) {
        case ("GET", "/u2c/api/v1/catalog"):
            return [
                "serviceLinks": ["wdm": "https://wdm.wbx2.com", "encryption": "https://kms.wbx2.com",
                                 "conversation": "https://us.wbx2.com"],
                "hostCatalog": ["eu": [["id": "eu:conversation", "host": "eu.wbx2.com", "priority": 1]]],
            ]
        case (_, let path) where path.contains("/devices"):
            return ["url": "https://wdm.wbx2.com/devices/me", "webSocketUrl": "wss://mercury.wbx2.com", "userId": "me"]
        case ("GET", "/kms/me"):
            let der = try #require(SecKeyCopyPublicKey(rsa).flatMap { SecKeyCopyExternalRepresentation($0, nil) } as Data?)
            // PKCS#1 public key with a 2048-bit modulus and exponent 65537.
            let modulus = der.dropFirst(9).prefix(256).base64URL
            let jwk = #"{"kid":"kms://server","n":"\#(modulus)","e":"AQAB"}"#
            return ["kmsCluster": "kms://test", "rsaPublicKey": .string(jwk)]
        case ("POST", "/kms/messages"):
            let envelope = try JSON(request.bodyData)
            guard envelope.destination == "kms://test" else { throw URLError(.badURL) }
            let token = try #require(envelope.kmsMessages.array.first?.string)
            let keys = try await api.services.keys()
            try await answer(token, on: keys)
            return [:]
        case ("GET", "/conversations/r1"):
            return [
                "displayName": .string(try room.encrypt("Studio")), "encryptionKeyUrl": "kms://room",
                "defaultActivityEncryptionKeyUrl": "kms://room", "kmsResourceObjectUrl": "kms://resource",
                "participants": ["items": [["type": "PERSON", "entryUUID": "me", "displayName": "Me",
                                            "roomProperties": ["lastSeenActivityDate": "2026-01-02T03:04:05Z"]]]],
            ]
        case ("GET", "/conversations/r1/activities/m1"):
            return ["encryptionKeyUrl": "kms://parent"]
        case ("GET", "/conversations/r1/activities"):
            let reaction: JSON = ["id": "heart-id", "displayName": .string(try room.encrypt("heart")),
                                  "count": 2, "users": [["id": "me"]]]
            let summary: JSON = ["encryptionKeyUrl": "kms://room", "object": ["reactions": [reaction]]]
            return ["items": [
                ["id": "edited", "verb": "post", "parent": ["type": "edit"]],
                ["id": "m1", "verb": "share", "encryptionKeyUrl": "kms://parent",
                 "object": ["files": ["items": [
                    ["encryptionKeyUrl": "kms://denied", "fileSize": 12],
                    ["displayName": .string(try parent.encrypt("Notes.txt")), "fileSize": 48],
                 ]]],
                 "children": [["type": "reactionSelfSummary", "activity": summary],
                              ["type": "reactionSummary", "activity": ["encryptionKeyUrl": "kms://denied"]],
                              ["type": "reactionSummary", "activity": summary]]],
            ]]
        case ("POST", "/status/typing") where url.host == "eu.wbx2.com":
            posts.append(try JSON(request.bodyData))
            return [:]
        case ("POST", "/conversations/r1/activities"):
            posts.append(try JSON(request.bodyData))
            return ["id": "heart-id"]
        default: throw URLError(.unsupportedURL)
        }
    }

    private func answer(_ token: String, on keys: KMSClient) async throws {
        let kid = try JOSE.header(of: token).kid
        if kid == "kms://server" {
            await keys.receive([try handshake(token)])
            return
        }
        guard kid == "kms://channel", let channel else { throw JOSE.Failure.malformed }
        let request = try JSON(JOSE.open(token, key: channel))
        let uri = try #require(request.uri.string)
        guard request.method == "retrieve", request.client.credential.userId == "me",
              request.client.credential.bearer.string == api.token else { throw URLError(.userAuthenticationRequired) }
        let first = !requests.contains(uri)
        requests.append(uri)
        var reply: JSON = ["requestId": request.requestId]
        switch uri {
        case "kms://disconnect" where first:
            await keys.socket(connected: false)
            return
        case "kms://denied":
            reply["status"] = 403
        case "kms://redirect":
            reply["errorCode"] = 301_002
            reply["redirectUri"] = "kms://room"
        case room.kid, parent.kid, "kms://disconnect":
            let key = uri == parent.kid ? parent : room
            reply["key"] = ["jwk": ["k": .string(key.k), "kid": .string(key.kid), "kty": "oct"]]
        default: throw URLError(.unsupportedURL)
        }
        let response = try JOSE.seal(reply.data, key: channel, kid: "kms://channel")
        await keys.receive(["malformed", response])
    }

    /// Unwrap the client's ECDH offer, derive the channel secret and sign the server's reply.
    private func handshake(_ token: String) throws -> String {
        let parts = token.split(separator: ".")
        guard parts.count == 5, let wrapped = Data(base64URL: parts[1]),
              let content = SecKeyCreateDecryptedData(rsa, .rsaEncryptionOAEPSHA1, wrapped as CFData, nil) else {
            throw JOSE.Failure.malformed
        }
        let box = try AES.GCM.SealedBox(combined: parts.dropFirst(2).reduce(into: Data()) { data, part in
            data += try #require(Data(base64URL: part))
        })
        let plain = try AES.GCM.open(box, using: SymmetricKey(data: content as Data), authenticating: Data(parts[0].utf8))
        let request = try JSON(plain)
        guard request.method == "create", request.uri == "kms://test/ecdhe",
              let x = request.jwk.x.string.flatMap({ Data(base64URL: $0) }),
              let y = request.jwk.y.string.flatMap({ Data(base64URL: $0) }) else { throw JOSE.Failure.malformed }
        let secret = P256.KeyAgreement.PrivateKey()
        let shared = try secret.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: x + y))
        channel = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data(), outputByteCount: 32)
        requests.append("create")
        let point = secret.publicKey.rawRepresentation
        let jwk: JSON = ["x": .string(point.prefix(32).base64URL), "y": .string(point.suffix(32).base64URL)]
        let reply: JSON = ["requestId": request.requestId, "key": ["uri": "kms://channel", "jwk": jwk]]
        let header = Data(#"{"alg":"PS256","kid":"kms://server"}"#.utf8).base64URL
        let signed = try header + "." + reply.data.base64URL
        let signature = try #require(SecKeyCreateSignature(rsa, .rsaSignatureMessagePSSSHA256, Data(signed.utf8) as CFData, nil))
        return signed + "." + (signature as Data).base64URL
    }
}
