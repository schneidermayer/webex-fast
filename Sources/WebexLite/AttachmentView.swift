import QuickLook
import SwiftUI
import WebexCore

struct AttachmentView: View {
    let store: AppStore
    let message: Message
    let index: Int
    let url: URL
    var height: CGFloat = 280
    private static let previews = URL.temporaryDirectory.appending(path: "webex-lite-previews", directoryHint: .isDirectory)

    /// Opened files stay until the app quits, because Quick Look can pass them on to another app.
    static func removePreviews() { try? FileManager.default.removeItem(at: previews) }

    @State private var downloading = false
    @State private var opened: URL?

    private var file: SharedFile? {
        let files = store.details[message.id]?.files ?? []
        return files.indices.contains(index) ? files[index] : nil
    }

    var body: some View {
        Group {
            if let picture = file?.preview, picture.width > 0, picture.height > 0 {
                preview(picture)
            } else {
                button
            }
        }
        .contextMenu {
            Button("Open", systemImage: "eye", action: open)
            Button("Save As…", systemImage: "arrow.down.circle", action: save)
        }
        .disabled(downloading)
        .quickLookPreview($opened)
    }

    private func preview(_ picture: EncryptedImage) -> some View {
        let scale = min(1, 400 / CGFloat(picture.width), height / CGFloat(picture.height))
        return Button(action: open) {
            RemoteImage(key: picture.url.absoluteString, pixels: 800, fill: false) { await store.image(picture) }
                .frame(width: max(40, CGFloat(picture.width) * scale), height: max(30, CGFloat(picture.height) * scale))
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
            try await download.save(to: target)
            opened = target
        }
    }

    private func save() {
        fetch { download in
            let panel = NSSavePanel()
            panel.nameFieldStringValue = download.name
            guard await panel.begin() == .OK, let destination = panel.url else { return }
            try await download.save(to: destination)
        }
    }

    private func fetch(_ action: @escaping @MainActor (Download) async throws -> Void) {
        downloading = true
        Task {
            defer { downloading = false }
            guard let download = await store.download(url) else { return }
            do { try await action(download) } catch { store.errorBanner = error.localizedDescription }
        }
    }
}
