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
    context.setShadow(offset: CGSize(width: 0, height: -10 * context.ctm.a), blur: 24 * context.ctm.a, color: color(0x001030, 0.35))
    context.addPath(tile)
    context.setFillColor(color(0x101D36))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tile)
    context.clip()
    gradient(context, [color(0x203654), color(0x101D36), color(0x080E20)],
             from: CGPoint(x: 360, y: 924), to: CGPoint(x: 660, y: 100))
    context.restoreGState()

    func ribbon(_ start: CGPoint, _ end: CGPoint, _ first: CGPoint, _ second: CGPoint, _ colors: [Int]) {
        let path = CGMutablePath()
        path.move(to: start)
        path.addCurve(to: end, control1: first, control2: second)
        context.saveGState()
        context.addPath(path.copy(strokingWithWidth: 128, lineCap: .round, lineJoin: .round, miterLimit: 1))
        context.clip()
        gradient(context, colors.map { color($0) }, from: start, to: end)
        context.restoreGState()
    }

    let left = CGPoint(x: 382, y: 338)
    let right = CGPoint(x: 642, y: 338)
    let crest = CGPoint(x: 642, y: 698)
    let fold = CGPoint(x: 382, y: 698)

    // The two rear strands darken where they pass under the front ribbon.
    ribbon(left, crest, CGPoint(x: 522, y: 338), CGPoint(x: 502, y: 698),
           [0x00AEC7, 0x006587, 0x008978, 0x35E9AD])
    ribbon(right, CGPoint(x: 804, y: 620), CGPoint(x: 742, y: 338), CGPoint(x: 784, y: 502),
           [0x317BFF, 0x143EA9, 0x486FFF])
    ribbon(crest, CGPoint(x: 718, y: 604), CGPoint(x: 681, y: 698), CGPoint(x: 699, y: 653),
           [0x35E9AD, 0x86F878])
    ribbon(CGPoint(x: 252, y: 558), fold, CGPoint(x: 290, y: 648), CGPoint(x: 321, y: 698),
           [0x173DAD, 0x416AFF])
    ribbon(fold, right, CGPoint(x: 521, y: 698), CGPoint(x: 503, y: 338),
           [0x416AFF, 0x268FFF, 0x317BFF])

    // The lower edge of the cyan strand curls into a chat tail.
    let tail = CGMutablePath()
    tail.move(to: CGPoint(x: 286, y: 376))
    tail.addQuadCurve(to: CGPoint(x: 244, y: 240), control: CGPoint(x: 286, y: 300))
    tail.addQuadCurve(to: CGPoint(x: 434, y: 314), control: CGPoint(x: 364, y: 246))
    tail.closeSubpath()
    context.addPath(tail)
    context.setFillColor(color(0x00AEC7))
    context.fillPath()
    ribbon(CGPoint(x: 220, y: 620), left, CGPoint(x: 240, y: 502), CGPoint(x: 282, y: 338),
           [0x4AF4FF, 0x00CEF3, 0x00AEC7])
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
