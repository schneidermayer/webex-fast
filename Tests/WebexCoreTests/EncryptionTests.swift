import CryptoKit
import Foundation
import Security
import Testing
@testable import WebexCore

@Suite struct EncryptionTests {
    @Test func directTokensRoundTripAndRejectChanges() throws {
        let key = SymmetricKey(size: .bits256)
        let token = try JOSE.seal(Data("thumbsup".utf8), key: key)
        #expect(try JOSE.open(token, key: key) == Data("thumbsup".utf8))
        #expect(try JOSE.header(of: token).kid == nil)
        #expect(throws: (any Error).self) { try JOSE.open(token, key: SymmetricKey(size: .bits256)) }
        #expect(throws: (any Error).self) { try JOSE.open("a.b.c", key: key) }
    }

    @Test func serverKeyWrapsRequestsAndSignsReplies() throws {
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary
        let secret = try #require(SecKeyCreateRandomKey(attributes, nil))
        let der = try #require(SecKeyCopyPublicKey(secret).flatMap { SecKeyCopyExternalRepresentation($0, nil) } as Data?)
        // PKCS#1: sequence header (4), integer header (4), zero byte, 256-byte modulus, exponent.
        let key = try JOSE.rsaKey(modulus: der.dropFirst(9).prefix(256), exponent: Data([1, 0, 1]))

        let parts = try JOSE.seal(Data("{}".utf8), to: key, kid: "kms://test").split(separator: ".")
        let wrapped = try #require(Data(base64URL: parts[1]))
        let content = SecKeyCreateDecryptedData(secret, .rsaEncryptionOAEPSHA1, wrapped as CFData, nil) as Data?
        #expect(content?.count == 32)

        let signed = Data(#"{"alg":"PS256","kid":"kms://test"}"#.utf8).base64URL + "." + Data("reply".utf8).base64URL
        let signature = try #require(SecKeyCreateSignature(secret, .rsaSignatureMessagePSSSHA256, Data(signed.utf8) as CFData, nil))
        let token = signed + "." + (signature as Data).base64URL
        #expect(try JOSE.verify(token, key: key, kid: "kms://test") == Data("reply".utf8))
        #expect(throws: (any Error).self) { try JOSE.verify(token, key: key, kid: "kms://other") }
        #expect(throws: (any Error).self) { try JOSE.verify(token.replacing("cmVwbHk", with: "b3RoZXI"), key: key, kid: "kms://test") }
    }

    @Test func reactionSignatureKeepsFieldOrderAndSlashes() {
        let key = KMSClient.Key(k: "a", kid: "kms://host/keys/1", kty: "oct")
        let source = #"{"k":"a","kid":"kms://host/keys/1","kty":"oct"}parentheart"#
        let expected = HMAC<SHA256>.authenticationCode(for: Data(source.utf8), using: SymmetricKey(data: Data("parent".utf8)))
        #expect(key.reactionHMAC(parent: "parent", name: "heart") == expected.map { String(format: "%02x", $0) }.joined())
    }

    @Test func servicesOnlyReceiveTokensOnWebexHosts() throws {
        for (address, trusted) in [
            ("https://conv-k.wbx2.com/x", true), ("wss://mercury.webex.com/x", true), ("http://conv-k.wbx2.com/x", false),
            ("https://wbx2.com.example.org/x", false), ("https://user@conv-k.wbx2.com/x", false), ("https://evilwbx2.com", false),
        ] {
            #expect(WebexServices.trusts(try #require(URL(string: address))) == trusted)
        }
    }

    @Test func jsonKeepsIntegersAndBooleansApart() throws {
        let value = try JSON(Data(#"{"a":1,"b":true,"c":[1.5,null],"object":{"url":"https://x"}}"#.utf8))
        #expect(value.a == 1 && value.b == true && value.c == .array([.double(1.5), .null]))
        #expect(value.object["url"].url == URL(string: "https://x"))
        #expect(String(decoding: try value.data, as: UTF8.self) == #"{"a":1,"b":true,"c":[1.5,null],"object":{"url":"https://x"}}"#)
    }
}
