// Regenerate Jade from the installed Webex icon with swift scripts/icon.swift.
import AppKit

func convert(_ arguments: [String]) throws {
    let process = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: arguments)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
}

func jade(_ url: URL) throws -> Data {
    guard let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let size = image.width
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    let bytes = context.data!.assumingMemoryBound(to: UInt8.self)

    // Shift the ribbon toward jade while preserving brightness and saturation.
    for offset in stride(from: 0, to: size * size * 4, by: 4) {
        let pixel = bytes + offset
        let (r, g, b) = (Double(pixel[0]), Double(pixel[1]), Double(pixel[2]))
        let value = max(r, g, b)
        let chroma = value - min(r, g, b)
        guard chroma >= 2 else { continue }
        let sector: Double
        switch value {
        case r: sector = (g - b) / chroma
        case g: sector = 2 + (b - r) / chroma
        default: sector = 4 + (r - g) / chroma
        }
        let hue = (147 + (60 * sector - 210) * 0.82) / 60
        for (channel, phase) in [12.0, 16.0, 14.0].enumerated() {
            let k = (hue + phase).truncatingRemainder(dividingBy: 6)
            pixel[channel] = UInt8((value - chroma * max(0, min(k - 1, 5 - k, 1))).rounded())
        }
    }
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let source = "/Applications/Webex.app/Contents/Resources/app_publishing_logo.icns"
let iconset = FileManager.default.temporaryDirectory.appending(path: "AppIcon-\(UUID().uuidString).iconset")
try convert(["-c", "iconset", source, "-o", iconset.path])
defer { try? FileManager.default.removeItem(at: iconset) }

var images = [Int: Data]()
for size in [16, 32, 128, 256, 512] {
    for factor in 1...2 {
        let file = iconset.appending(path: "icon_\(size)x\(size)\(factor == 2 ? "@2x" : "").png")
        let pixels = size * factor
        let png = try images[pixels] ?? jade(file)
        images[pixels] = png
        try png.write(to: file)
    }
}
try convert(["-c", "icns", iconset.path, "-o", root.appending(path: "Sources/WebexLite/AppIcon.icns").path])
