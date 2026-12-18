import QuickLook
import SwiftUI
import WebexCore

struct AttachmentView: View {
    let store: AppStore
    let message: Message
    let index: Int
    let url: URL
    var height: CGFloat = 280
    static let previews = URL.temporaryDirectory.appending(path: "webex-fast-previews", directoryHint: .isDirectory)

    /// Opened files stay until the app quits, because Quick Look can pass them on to another app.
    static func removePreviews() { try? FileManager.default.removeItem(at: previews) }

    @State private var downloading = false
    @State private var opened: URL?
    @State private var info: SharedFile?
    @State private var thumbnail: CGImage?

    private struct PreviewRequest: Equatable {
        let detail: SharedFile?
        let offline: Bool
    }

    private var file: SharedFile? { info ?? detail }

    private var detail: SharedFile? {
        let files = store.details[message.id]?.files ?? []
        return files.indices.contains(index) ? files[index] : nil
    }

    var body: some View {
        Group {
            if let thumbnail {
                preview(thumbnail)
            } else {
                button
            }
        }
        .task(id: PreviewRequest(detail: detail, offline: store.connectionStatus == .offline)) {
            await loadPreview()
        }
        .contextMenu {
            Button("Open", systemImage: "eye", action: open)
            Button("Save As…", systemImage: "arrow.down.circle", action: save)
        }
        .disabled(downloading)
        .quickLookPreview($opened)
    }

    private func loadPreview() async {
        let key = "attachment:\(store.me.id):\(url.absoluteString)"
        let loader = ImageLoader.shared
        if let cached = loader.cached(key) {
            thumbnail = cached
            return
        }
        guard store.connectionStatus != .offline else { return }
        if let picture = detail?.preview,
           let image = await loader.image(key, pixels: 800, fetch: { await store.image(picture) }) {
            thumbnail = image
            return
        }
        // Give message details a chance to supply the smaller encrypted thumbnail.
        if detail == nil {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        if detail == nil || detail?.name == "Webex file" {
            info = await store.attachmentInfo(url)
        }
        guard !Task.isCancelled, file?.isImage == true || detail?.isImage == true else { return }
        thumbnail = await loader.image(key, pixels: 800) { await store.previewData(url) }
    }

    private func preview(_ image: CGImage) -> some View {
        let scale = min(1, 400 / CGFloat(image.width), height / CGFloat(image.height))
        return Button(action: open) {
            Image(decorative: image, scale: 2).resizable().scaledToFit()
                .frame(width: max(40, CGFloat(image.width) * scale), height: max(30, CGFloat(image.height) * scale))
                .background(.primary.opacity(0.06))
                .overlay { if downloading { ProgressView().controlSize(.small) } }
                .clipShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .help(file?.name ?? "Open image")
        .accessibilityLabel("Open \(file?.name ?? "image")")
    }

    private var button: some View {
        Button(action: save) {
            HStack(spacing: 12) {
                Image(systemName: "doc.fill").font(.title2).foregroundStyle(.white)
                    .frame(width: 42, height: 44).background(Color.webexBlue)
                VStack(alignment: .leading, spacing: 1) {
                    Text(file?.name ?? (store.mode == .demo ? url.lastPathComponent : "Webex file"))
                        .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if let size = file?.size {
                        Text(Int64(size), format: .byteCount(style: .file)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 105, maxWidth: 300, alignment: .leading)
                .fixedSize()
                Image(systemName: downloading ? "hourglass" : "arrow.down.circle.fill").font(.title2)
            }
            .padding(.trailing, 10)
            .background(.primary.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .help("Save file")
    }

    private func open() {
        fetch { download in
            let folder = Self.previews.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appending(path: URL(filePath: download.name).lastPathComponent)
            try download.save(to: target)
            opened = target
        }
    }

    /// Asks where to save first, then downloads straight there.
    private func save() {
        Task {
            var name = file?.name
            if name == nil || name == "Webex file" { name = await store.attachmentInfo(url)?.name }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name ?? "Attachment"
            guard await panel.begin() == .OK, let destination = panel.url else { return }
            fetch { try $0.save(to: destination) }
        }
    }

    private func fetch(_ action: @escaping @MainActor (Download) throws -> Void) {
        downloading = true
        Task {
            defer { downloading = false }
            guard let download = await store.download(url) else { return }
            do { try action(download) } catch {
                try? FileManager.default.removeItem(at: download.file)
                store.errorBanner = error.localizedDescription
            }
        }
    }
}
