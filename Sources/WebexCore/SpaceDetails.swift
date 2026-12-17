import CryptoKit
import Foundation
import UniformTypeIdentifiers

public struct Reaction: Identifiable, Hashable, Sendable {
    /// A classic Webex name such as `thumbsup`, or an emoji.
    public let name: String
    public var count: Int
    public var people: [String]
    /// The activity to delete when removing my own reaction.
    public var ownId: String?
    public var id: String { name }
    public var isMine: Bool { ownId != nil }

    private static let classic = [
        "thumbsup": "👍", "heart": "❤️", "celebrate": "🎉", "haha": "😂", "smiley": "😊",
        "sad": "😢", "confused": "😕", "thankyou": "🙏",
    ]
    public static let choices = [
        "👍", "❤️", "🎉", "😂", "😊", "🙏", "😢", "😕", "💪", "🚀", "🔥", "👏",
        "👀", "🤔", "😎", "🥳", "😍", "🤣", "😮", "🙈", "✅", "💯", "👋", "☕️",
    ]

    public var emoji: String { Self.classic[name] ?? name }

    public static func name(for emoji: String) -> String {
        classic.first { $0.value == emoji }?.key ?? emoji
    }

    public init(name: String, count: Int, people: [String], ownId: String? = nil) {
        self.name = name
        self.count = count
        self.people = people
        self.ownId = ownId
    }
}

extension [Reaction] {
    /// Pass `nil` for `ownId` to remove the reaction.
    mutating func set(_ name: String, by person: String, ownId: String?) {
        let index = firstIndex { $0.name == name }
        if let ownId {
            let index = index ?? endIndex
            if index == endIndex { append(Reaction(name: name, count: 0, people: [])) }
            if !self[index].people.contains(person) {
                self[index].count += 1
                self[index].people.append(person)
            }
            self[index].ownId = ownId
        } else if let index, self[index].isMine || self[index].people.contains(person) {
            self[index].count -= 1
            self[index].people.removeAll { $0 == person }
            self[index].ownId = nil
            if self[index].count < 1 { remove(at: index) }
        }
    }
}

/// An image stored encrypted, with the secret from its message or space.
public struct EncryptedImage: Hashable, Sendable {
    public let url: URL
    public let width: Int
    public let height: Int
    private let secret: JSON

    init?(_ file: JSON, key: KMSClient.Key) {
        guard let url = file["url"].url, let wrapped = file.scr.string, let plain = try? key.decrypt(wrapped),
              let secret = try? JSON(Data(plain.utf8)) else { return nil }
        self.init(url: url, width: file.width.int ?? 0, height: file.height.int ?? 0, secret: secret)
    }

    init(url: URL, width: Int, height: Int, secret: JSON = nil) {
        self.url = url
        self.width = width
        self.height = height
        self.secret = secret
    }

    func open(_ data: Data) throws -> Data {
        guard secret.enc == "A256GCM", let key = secret.key.string.flatMap({ Data(base64URL: $0) }),
              let nonce = secret.iv.string.flatMap({ Data(base64URL: $0) }),
              let tag = secret.tag.string.flatMap({ Data(base64URL: $0) }), let aad = secret.aad.string
        else { throw JOSE.Failure.malformed }
        let box = try AES.GCM.SealedBox(nonce: .init(data: nonce), ciphertext: data, tag: tag)
        return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data(aad.utf8))
    }

    public static func == (left: Self, right: Self) -> Bool { left.url == right.url }
    public func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

public struct SharedFile: Hashable, Sendable {
    public let name: String
    public let size: Int?
    public let preview: EncryptedImage?
    var mimeType: String?

    public var isImage: Bool {
        if let mimeType = mimeType?.lowercased(), mimeType != "application/octet-stream" { return mimeType.hasPrefix("image/") }
        return UTType(filenameExtension: URL(filePath: name).pathExtension)?.conforms(to: .image) == true
    }
}

public struct MessageDetails: Equatable, Sendable {
    public var reactions: [Reaction] = []
    public var files: [SharedFile] = []
}

public struct SpaceInfo: Sendable {
    public var title: String?
    public var people: [Person] = []
    /// When each person last read the space.
    public var seen: [String: Date] = [:]
    public var picture: EncryptedImage?
}
