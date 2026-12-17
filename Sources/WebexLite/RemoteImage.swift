import ImageIO
import SwiftUI

@MainActor
final class ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSString, CGImage>()
    private var running: [String: Task<CGImage?, Never>] = [:]

    private init() { cache.totalCostLimit = 96 << 20 }

    func cached(_ key: String) -> CGImage? { cache.object(forKey: key as NSString) }

    func image(_ key: String, pixels: Int, fetch: @escaping @MainActor () async -> Data?) async -> CGImage? {
        if let image = cached(key) { return image }
        if let task = running[key] { return await task.value }
        // Not tied to one view: rows scroll away while others still wait for the same image.
        let task = Task { () -> CGImage? in
            guard let data = await fetch() else { return nil }
            return await Task.detached(priority: .utility) { Self.decode(data, pixels: pixels) }.value
        }
        running[key] = task
        let image = await task.value
        running[key] = nil
        if let image { cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height) }
        return image
    }

    private nonisolated static func decode(_ data: Data, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
        ] as CFDictionary)
    }

    // Photo addresses are public, so this session never carries a token.
    private static let session = URLSession(configuration: .ephemeral)

    /// Webex offers each photo in fixed sizes, chosen by the end of its address.
    static func photo(_ url: URL?, size: CGFloat) async -> Data? {
        guard let url, url.scheme == "https" else { return nil }
        let pixels = [80, 110, 192, 640].first { CGFloat($0) >= size } ?? 1600
        let small = URL(string: url.absoluteString.replacing(/~\d+$/, with: "~\(pixels)"))
        for address in [small, url].compactMap({ $0 }) {
            if let (data, response) = try? await session.data(from: address),
               (response as? HTTPURLResponse)?.statusCode == 200 { return data }
        }
        return nil
    }
}

struct RemoteImage: View {
    let key: String?
    let pixels: Int
    var fill = true
    let fetch: @MainActor () async -> Data?
    @State private var image: CGImage?

    private var id: String? { key.map { "\($0)@\(pixels)" } }

    var body: some View {
        Group {
            if let image = id.flatMap(ImageLoader.shared.cached) ?? image {
                Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                Color.clear
            }
        }
        .task(id: id) {
            image = nil
            guard let id else { return }
            for delay in [0, 3, 10, 30, 60, 120, 300] {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                image = await ImageLoader.shared.image(id, pixels: pixels, fetch: fetch)
                if image != nil { return }
            }
        }
    }
}
