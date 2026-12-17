import Foundation
import UniformTypeIdentifiers

public struct Download: Sendable {
    public let name: String
    public let data: Data

    public func save(to destination: URL) async throws {
        try data.write(to: destination, options: .atomic)
    }
}

struct Upload {
    let boundary = UUID().uuidString
    let body = URL.temporaryDirectory.appending(path: UUID().uuidString)

    func write(_ file: URL, fields: [String: String]) throws {
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= 100_000_000 else {
            throw WebexError.invalidInput("Choose a file up to 100 MB.")
        }

        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        try Data().write(to: body, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: body)
        defer { try? output.close() }

        func write(_ line: String) throws {
            try output.write(contentsOf: Data((line + "\r\n").utf8))
        }

        for (key, value) in fields {
            try write("--\(boundary)")
            try write("Content-Disposition: form-data; name=\"\(key)\"\r\n")
            try write(value)
        }
        let name = file.lastPathComponent.filter { !$0.isNewline && $0 != "\"" && $0 != "\\" }
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        try write("--\(boundary)")
        try write("Content-Disposition: form-data; name=\"files\"; filename=\"\(name)\"")
        try write("Content-Type: \(type)\r\n")
        while let chunk = try source.read(upToCount: 256 * 1024) {
            try Task.checkCancellation()
            try output.write(contentsOf: chunk)
        }
        try write("\r\n--\(boundary)--")
    }
}
