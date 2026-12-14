import SwiftUI
import WebexCore

struct ChatView: View {
    let store: AppStore
    let space: Space
    @State private var showSearch = false

    private var orderedMessages: [Message] {
        let threads = Dictionary(grouping: store.currentMessages, by: \.parentId)
        var ordered: [Message] = []
        for root in threads[nil] ?? [] {
            ordered.append(root)
            if let replies = threads[root.id] { ordered.append(contentsOf: replies) }
        }
        return ordered
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if showSearch {
                searchBar
                Divider()
            }
            timeline
            Divider()
            composer
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: space.kind.icon)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(space.title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()

            Button {
                showSearch.toggle()
                if !showSearch { store.search("") }
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Search messages")

            Button { Task { await store.startCall(in: space, video: false) } } label: {
                Label("Call", systemImage: "phone.fill")
            }
            .buttonStyle(.bordered)

            Button { Task { await store.startCall(in: space, video: true) } } label: {
                Label("Video", systemImage: "video.fill")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var subtitle: String {
        switch space.kind {
        case .direct: "Direct chat"
        case .group: "Group · \(max(space.members.count, 2)) members"
        case .channel:
            if let tid = space.teamId, let team = store.teams.first(where: { $0.id == tid }) {
                "\(team.name) · Channel"
            } else {
                "Channel"
            }
        }
    }

    // MARK: - Search

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Search cached messages…", text: Binding(
                    get: { store.searchQuery },
                    set: { store.search($0, inRoomOnly: true) }
                ))
                .textFieldStyle(.roundedBorder)
                Button("Close") {
                    showSearch = false
                    store.search("")
                }
                .buttonStyle(.borderless)
            }
            if !store.searchResults.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(store.searchResults.prefix(8)) { hit in
                            HStack(spacing: 6) {
                                Text(hit.personName).font(.caption.bold())
                                Text(hit.text).font(.caption).lineLimit(1)
                                Spacer()
                                Text(hit.created, style: .time).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(maxHeight: 110)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.background.secondary)
    }

    // MARK: - Timeline

    private var timeline: some View {
        let messages = orderedMessages
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(messages) { message in
                        MessageRow(
                            message: message,
                            isOwn: message.personId == store.me.id,
                            onReply: {
                                store.replyingTo = message
                                store.editingMessage = nil
                            },
                            onEdit: {
                                store.editingMessage = message
                                store.replyingTo = nil
                                store.updateDraft(message.text, for: space.id)
                            },
                            onDelete: { Task { await store.deleteMessage(message) } }
                        )
                    }
                }
                .padding(14)
            }
            .onChange(of: messages.count) { _, _ in
                if let last = messages.last?.id {
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
        }
    }

    // MARK: - Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reply = store.replyingTo {
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left.fill").font(.caption)
                    Text("Replying to \(reply.personName): \(reply.text)").font(.caption).lineLimit(1)
                    Spacer()
                    Button("Cancel") { store.replyingTo = nil }.font(.caption).buttonStyle(.borderless)
                }
                .foregroundStyle(.secondary)
            } else if let editing = store.editingMessage {
                HStack(spacing: 6) {
                    Image(systemName: "pencil").font(.caption)
                    Text("Editing message").font(.caption)
                    Spacer()
                    Button("Cancel") {
                        store.editingMessage = nil
                        store.updateDraft("", for: space.id)
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .help(editing.text)
                }
                .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                TextField(
                    "Message \(space.title) as \(store.me.displayName)…",
                    text: Binding(
                        get: { store.drafts[space.id] ?? "" },
                        set: { store.updateDraft($0, for: space.id) }
                    ),
                    axis: .vertical
                )
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await store.submitComposer() } }

                Button {
                    Task { await store.submitComposer() }
                } label: {
                    Image(systemName: store.editingMessage == nil ? "paperplane.fill" : "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled((store.drafts[space.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
    }
}

private struct MessageRow: View {
    let message: Message
    let isOwn: Bool
    let onReply: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if message.parentId != nil {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.4))
                    .frame(width: 2)
                    .padding(.leading, 18)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(message.personName)
                        .font(.subheadline.bold())
                        .foregroundStyle(isOwn ? Color.accentColor : .primary)
                    Text(message.created, style: .time)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if message.updated != nil {
                        Text("(edited)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(message.text)
                    .textSelection(.enabled)
            }

            Spacer()

            if hovered {
                HStack(spacing: 4) {
                    Button(action: onReply) { Image(systemName: "arrowshape.turn.up.left") }
                        .help("Reply in thread")
                    if isOwn {
                        Button(action: onEdit) { Image(systemName: "pencil") }
                            .help("Edit")
                        Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                            .help("Delete")
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(hovered ? Color.primary.opacity(0.04) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovered = $0 }
    }
}
