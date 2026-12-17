// Draws the app icon: swift scripts/icon.swift
import AppKit

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func gradient(_ context: CGContext, _ colors: [CGColor], from start: CGPoint, to end: CGPoint) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

/// Draws on Apple’s 1024-point grid, with the origin at the bottom left.
func draw(_ context: CGContext) {
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x001030, 0.35))
    context.addPath(tile)
    context.setFillColor(color(0x0A5BE0))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tile)
    context.clip()
    gradient(context, [color(0x19C9B5), color(0x0B84EA), color(0x1546D8)], from: CGPoint(x: 860, y: 924), to: CGPoint(x: 220, y: 100))
    context.restoreGState()

    let bubble = CGMutablePath()
    bubble.addRoundedRect(in: CGRect(x: 208, y: 304, width: 608, height: 480), cornerWidth: 190, cornerHeight: 190)
    let tail = CGMutablePath()
    tail.move(to: CGPoint(x: 300, y: 400))
    tail.addQuadCurve(to: CGPoint(x: 262, y: 222), control: CGPoint(x: 306, y: 290))
    tail.addQuadCurve(to: CGPoint(x: 480, y: 320), control: CGPoint(x: 400, y: 236))
    tail.closeSubpath()
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: color(0x00205A, 0.35))
    context.addPath(bubble.union(tail))
    context.setFillColor(color(0xFFFFFF))
    context.fillPath()
    context.restoreGState()

    // Each stroke of the W folds over the one before it.
    let points = [(342, 656), (430, 432), (512, 620), (594, 432), (682, 656)].map { CGPoint(x: $0.0, y: $0.1) }
    let colors = [(0x1546D8, 0x1B5CF0), (0x0B6FE8, 0x12A4E8), (0x0F8FE0, 0x12B5CF), (0x14B8C0, 0x2AD9A4)]
    for (index, tint) in colors.enumerated() {
        let path = CGMutablePath()
        path.move(to: points[index])
        path.addLine(to: points[index + 1])
        let stroke = path.copy(strokingWithWidth: 92, lineCap: .round, lineJoin: .round, miterLimit: 1)
        context.saveGState()
        if index > 0 {
            // The shadow falls only on the stroke below.
            let below = CGMutablePath()
            below.move(to: points[index - 1])
            below.addLine(to: points[index])
            context.saveGState()
            context.addPath(below.copy(strokingWithWidth: 92, lineCap: .round, lineJoin: .round, miterLimit: 1))
            context.clip()
            context.setShadow(offset: .zero, blur: 34, color: color(0x001C66, 0.55))
            context.addPath(stroke)
            context.setFillColor(color(tint.0))
            context.fillPath()
            context.restoreGState()
        }
        context.addPath(stroke)
        context.clip()
        gradient(context, [color(tint.0), color(tint.1)], from: points[index], to: points[index + 1])
        context.restoreGState()
    }
}

func png(_ pixels: Int) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    draw(context)
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appending(path: "AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try png(size).write(to: iconset.appending(path: "icon_\(size)x\(size).png"))
    try png(size * 2).write(to: iconset.appending(path: "icon_\(size)x\(size)@2x.png"))
}
let iconutil = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: [
    "-c", "icns", iconset.path, "-o", root.appending(path: "Sources/WebexLite/AppIcon.icns").path,
])
iconutil.waitUntilExit()
try FileManager.default.removeItem(at: iconset)
exit(iconutil.terminationStatus)
