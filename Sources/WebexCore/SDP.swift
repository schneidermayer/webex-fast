import Foundation

/// Rewrites session descriptions for the Webex media servers. WebKit keeps its own, unchanged copy.
enum SDP {
    struct Invalid: LocalizedError, Equatable {
        let reason: String
        var errorDescription: String? { "The media connection couldn’t be prepared: \(reason)." }
    }

    private static let maxFrameSize = 8192
    /// Largest H.264 frame size, in macroblocks, for each level.
    private static let frameSizes = [
        10: 99, 11: 396, 12: 396, 13: 396, 20: 396, 21: 792, 22: 1620, 30: 1620, 31: 3600, 32: 5120, 40: 8192,
        41: 8192, 42: 8704, 50: 22080, 51: 36864, 52: 36864, 60: 139_264, 61: 139_264, 62: 139_264,
    ]

    static func outgoing(_ sdp: String) throws -> String {
        var sections = split(sdp)
        let session = sections[0]
        guard sections.count > 1 else { throw Invalid(reason: "no media") }
        var videos = 0
        for index in sections.indices.dropFirst() {
            var lines = sections[index].filter { !$0.hasPrefix("a=extmap:") }
            let video = lines[0].hasPrefix("m=video")
            try check(lines, video: video, session: session)
            if video || lines[0].hasPrefix("m=audio") {
                let attributes = lines.firstIndex { $0.hasPrefix("a=") } ?? lines.endIndex
                lines.insert("b=TIAS:\(video ? 4_000_000 : 64_000)", at: attributes)
            }
            if video {
                videos += 1
                lines = limitFrameSize(lines)
                lines.append("a=periodic-keyframes:20")
                if videos == 2 { lines.append("a=content:slides") }
            }
            sections[index] = lines
        }
        return join(sections)
    }

    static func incoming(_ sdp: String) -> String {
        join(split(sdp).map { lines in
            lines.filter { line in
                if line.hasPrefix("a=extmap:") { return false }
                guard line.hasPrefix("a=candidate:") else { return true }
                return line.split(separator: " ").dropFirst(2).first?.lowercased() != "xtls"
            }
        })
    }

    private static func check(_ lines: [String], video: Bool, session: [String]) throws {
        guard lines[0].split(separator: " ").dropFirst().first != "0" else { throw Invalid(reason: "a media port is closed") }
        guard lines.contains(where: { $0.hasPrefix("a=candidate:") }) else {
            throw Invalid(reason: "no network address was found")
        }
        for field in ["a=ice-ufrag:", "a=ice-pwd:"] where !(lines + session).contains(where: { $0.hasPrefix(field) }) {
            throw Invalid(reason: "connection credentials are missing")
        }
        guard !video || !h264(lines).isEmpty else { throw Invalid(reason: "H.264 video is unavailable") }
    }

    private static func h264(_ lines: [String]) -> [Substring] {
        lines.compactMap { $0.wholeMatch(of: /a=rtpmap:(\d+) H264\/.*/.ignoresCase())?.1 }
    }

    private static func limitFrameSize(_ lines: [String]) -> [String] {
        let formats = h264(lines).map { "a=fmtp:\($0) " }
        return lines.map { line in
            guard let prefix = formats.first(where: line.hasPrefix) else { return line }
            var fields = line.dropFirst(prefix.count).split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            func set(_ name: String, _ value: String) {
                fields.removeAll { $0.hasPrefix("\(name)=") }
                fields.append("\(name)=\(value)")
            }
            guard let id = fields.first(where: { $0.hasPrefix("profile-level-id=") })?.split(separator: "=").last,
                  id.count == 6, let level = Int(id.suffix(2), radix: 16), let size = frameSizes[level],
                  size != maxFrameSize else { return line }
            if size < maxFrameSize {
                set("max-fs", String(maxFrameSize))
            } else {
                set("profile-level-id", id.prefix(4).lowercased() + String(41, radix: 16))
            }
            set("max-mbps", String(maxFrameSize * 30))
            return prefix + fields.joined(separator: ";")
        }
    }

    /// The session part, followed by one part for each media line.
    private static func split(_ sdp: String) -> [[String]] {
        sdp.split(whereSeparator: \.isNewline).map(String.init).reduce(into: [[]]) { sections, line in
            if line.hasPrefix("m=") { sections.append([]) }
            sections[sections.count - 1].append(line)
        }
    }

    private static func join(_ sections: [[String]]) -> String {
        sections.joined().map { $0 + "\r\n" }.joined()
    }
}
