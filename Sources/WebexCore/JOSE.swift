import CryptoKit
import Foundation
import Security

enum JOSE {
    enum Failure: Error { case malformed, unsupported(String), badSignature }

    struct Header: Codable {
        var enc: String?
        var alg: String
        var kid: String?
        var zip: String?
        var crit: [String]?
    }

    static func header(of token: String) throws -> Header {
        guard let part = token.split(separator: ".").first, let data = Data(base64URL: part) else { throw Failure.malformed }
        return try JSONDecoder().decode(Header.self, from: data)
    }

    /// Compact JWE, `dir` + A256GCM.
    static func seal(_ plain: Data, key: SymmetricKey, kid: String? = nil) throws -> String {
        try seal(plain, header: Header(enc: "A256GCM", alg: "dir", kid: kid), key: key, wrapped: "")
    }

    /// Compact JWE, RSA-OAEP (SHA-1, as the JOSE name requires) + A256GCM.
    static func seal(_ plain: Data, to rsa: SecKey, kid: String) throws -> String {
        let key = SymmetricKey(size: .bits256)
        var error: Unmanaged<CFError>?
        guard let wrapped = SecKeyCreateEncryptedData(rsa, .rsaEncryptionOAEPSHA1, key.bytes as CFData, &error) else {
            throw error!.takeRetainedValue()
        }
        return try seal(plain, header: Header(enc: "A256GCM", alg: "RSA-OAEP", kid: kid), key: key,
                        wrapped: (wrapped as Data).base64URL)
    }

    private static func seal(_ plain: Data, header: Header, key: SymmetricKey, wrapped: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let protected = try encoder.encode(header).base64URL
        let box = try AES.GCM.seal(plain, using: key, authenticating: Data(protected.utf8))
        return [protected, wrapped, Data(box.nonce).base64URL, box.ciphertext.base64URL, box.tag.base64URL]
            .joined(separator: ".")
    }

    static func open(_ token: String, key: SymmetricKey) throws -> Data {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[1].isEmpty, let nonce = Data(base64URL: parts[2]),
              let body = Data(base64URL: parts[3]), let tag = Data(base64URL: parts[4]) else { throw Failure.malformed }
        let header = try header(of: token)
        guard header.alg == "dir", header.enc == "A256GCM", header.zip == nil, header.crit == nil else {
            throw Failure.unsupported(header.alg)
        }
        let box = try AES.GCM.SealedBox(nonce: .init(data: nonce), ciphertext: body, tag: tag)
        return try AES.GCM.open(box, using: key, authenticating: Data(parts[0].utf8))
    }

    static func verify(_ token: String, key: SecKey, kid: String) throws -> Data {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let body = Data(base64URL: parts[1]), let signature = Data(base64URL: parts[2]) else {
            throw Failure.malformed
        }
        let header = try header(of: token)
        let algorithms: [String: SecKeyAlgorithm] = [
            "RS256": .rsaSignatureMessagePKCS1v15SHA256, "RS384": .rsaSignatureMessagePKCS1v15SHA384,
            "RS512": .rsaSignatureMessagePKCS1v15SHA512, "PS256": .rsaSignatureMessagePSSSHA256,
            "PS384": .rsaSignatureMessagePSSSHA384, "PS512": .rsaSignatureMessagePSSSHA512,
        ]
        guard header.kid == kid, header.crit == nil, let algorithm = algorithms[header.alg] else {
            throw Failure.unsupported(header.alg)
        }
        guard SecKeyVerifySignature(key, algorithm, Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil)
        else { throw Failure.badSignature }
        return body
    }

    static func rsaKey(modulus: Data, exponent: Data) throws -> SecKey {
        func field(_ tag: UInt8, _ body: Data) -> Data {
            var length = Data()
            if body.count < 128 {
                length.append(UInt8(body.count))
            } else {
                let bytes = withUnsafeBytes(of: body.count.bigEndian) { Data($0.drop { $0 == 0 }) }
                length.append(0x80 | UInt8(bytes.count))
                length.append(bytes)
            }
            return Data([tag]) + length + body
        }
        func integer(_ value: Data) -> Data {
            let value = Data(value.drop { $0 == 0 })
            return field(2, (value.first ?? 0) & 0x80 != 0 ? Data([0]) + value : value)
        }
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        var error: Unmanaged<CFError>?
        let der = field(0x30, integer(modulus) + integer(exponent))
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else {
            throw error!.takeRetainedValue()
        }
        return key
    }
}

extension SymmetricKey {
    var bytes: Data { withUnsafeBytes { Data($0) } }
}

extension Data {
    init?(base64URL value: some StringProtocol) {
        let text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: text + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4))
    }

    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
