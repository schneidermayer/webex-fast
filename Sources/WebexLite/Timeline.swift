import SwiftUI
import WebexCore

struct Timeline: View {
    let store: AppStore
    let space: Space
    @Environment(\.scenePhase) private var phase
    @State private var collapsed = Set<String>()
    @State private var deleting: Message?

    var body: some View {
        let messages = store.history?.messages ?? store.currentMessages
        let threads = MessageThread.group(messages)
        if let page = store.history {
            HStack(spacing: 10) {
                Text("Cached history").foregroundStyle(.secondary)
                Spacer()
                Button("Earlier") { store.browse(around: messages.first) }
                    .disabled(messages.first?.id == page.anchor)
                Button("Later") { store.browse(around: messages.last) }
                    .disabled(messages.last?.id == page.anchor)
                Button("Jump to latest") { store.browse(around: nil) }
                    .buttonStyle(PillStyle(selected: true))
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
        }
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if store.history == nil && store.canLoadEarlier {
                        Button("Load earlier messages") {
                            let anchor = threads.first?.id
                            Task {
                                await store.loadMessages(for: space.id, earlier: true)
                                if let anchor { reader.scrollTo(anchor, anchor: .top) }
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(store.loading.contains(space.id))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    ForEach(Array(threads.enumerated()), id: \.element.id) { index, thread in
                        if index == 0 || !Calendar.current.isDate(threads[index - 1].root.created, inSameDayAs: thread.root.created) {
                            day(thread.root.created)
                        }
                        row(thread.root)
                        if !thread.replies.isEmpty { replies(thread) }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
            }
            .overlay {
                if threads.isEmpty && !store.loading.contains(space.id) {
                    ContentUnavailableView("Start the conversation", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .onChange(of: messages.last?.id, initial: true) { _, last in
                guard store.revealMessageId == nil, let last else { return }
                reader.scrollTo(last, anchor: .bottom)
            }
            .task(id: store.revealMessageId) {
                guard let id = store.revealMessageId else { return }
                if let parent = messages.first(where: { $0.id == id })?.parentId { collapsed.remove(parent) }
                await Task.yield()
                reader.scrollTo(id, anchor: .center)
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { store.revealMessageId = nil }
            }
        }
        .onChange(of: phase, initial: true) { _, phase in
            store.viewingMessages = phase == .active
            if phase == .active { store.markRead(space.id) }
        }
        .onDisappear { store.viewingMessages = false }
        .alert("Delete message?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { message in
            Button("Delete", role: .destructive) { Task { await store.deleteMessage(message) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.text.prefix(140)) }
    }

    private func day(_ date: Date) -> some View {
        HStack {
            Rectangle().fill(.primary.opacity(0.12)).frame(height: 1)
            Text(Calendar.current.isDateInToday(date) ? "Today" : date.formatted(date: .abbreviated, time: .omitted))
                .font(.caption.weight(.medium)).fixedSize().foregroundStyle(.secondary)
            Rectangle().fill(.primary.opacity(0.12)).frame(height: 1)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
    }

    private func row(_ message: Message) -> some View {
        MessageRow(store: store, message: message, deleting: $deleting)
            .id(message.id)
    }

    private func replies(_ thread: MessageThread) -> some View {
        let hidden = collapsed.contains(thread.id)
        return VStack(alignment: .leading, spacing: 4) {
            if !hidden {
                VStack(spacing: 0) {
                    ForEach(thread.replies) { row($0) }
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(.secondary.opacity(0.7)).frame(width: 2) }
            }
            HStack {
                let count = thread.replies.count
                let label = count == 1 ? "1 reply" : "\(count) replies"
                if space.canPost(as: store.me) {
                    Button("Reply to thread", systemImage: "arrowshape.turn.up.left") {
                        collapsed.remove(thread.id)
                        store.replyingTo = thread.root
                    }
                }
                Button(hidden ? label : "Collapse", systemImage: hidden ? "chevron.down" : "chevron.up") {
                    collapsed.formSymmetricDifference([thread.id])
                }
                .accessibilityLabel(hidden ? label : "Collapse thread")
            }
            .buttonStyle(PillStyle(bordered: true))
            .font(.callout)
        }
        .padding(.leading, 46)
        .padding(.bottom, 10)
    }
}

private struct MessageRow: View {
    let store: AppStore
    let message: Message
    @Binding var deleting: Message?
    @State private var hovered = false

    private var own: Bool { message.personId == store.me.id }
    private var pinned: Bool { store.pinned.contains(message.id) }
    private var writable: Bool { store.selectedSpace?.canPost(as: store.me) == true }
    var body: some View {
        let person = own ? store.me : store.selectedSpace?.members.first { $0.id == message.personId }
        let sender = person?.displayName ?? message.personName
        HStack(alignment: .top, spacing: 12) {
            Avatar(name: sender, status: person?.status ?? .unknown, size: 31, image: person?.avatar)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(own ? "You" : sender).lineLimit(1)
                    Text(message.created, style: .time).font(.caption)
                    if message.updated != nil { Text("Edited").font(.caption) }
                    if pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange) }
                }
                .foregroundStyle(.secondary)
                if !message.text.isEmpty {
                    MessageText(text: message.displayText)
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .environment(\.openURL, OpenURLAction { url in
                            ["https", "http", "mailto"].contains(url.scheme) ? .systemAction : .discarded
                        })
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(message.files, id: \.self) { AttachmentButton(store: store, url: $0) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .background(store.revealMessageId == message.id ? Color.accentColor.opacity(0.23) : .primary.opacity(hovered ? 0.06 : 0),
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay(alignment: .topTrailing) {
            if hovered {
                HStack(spacing: 0) {
                    if writable {
                        IconButton("Reply in thread", "arrowshape.turn.up.left", size: 26, action: reply)
                        IconButton("Quote", "quote.opening", size: 26, action: quote)
                    }
                    IconButton(pinned ? "Unpin" : "Pin", pinned ? "pin.slash" : "pin", size: 26) { store.pin(message) }
                    Menu { actions } label: { Image(systemName: "ellipsis").frame(width: 26, height: 26) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                .padding(2)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.14), radius: 3)
                .padding(.trailing, 6)
            }
        }
        .onHover { hovered = $0 }
        .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        if writable {
            Button("Reply in thread", systemImage: "arrowshape.turn.up.left", action: reply)
            Button("Quote", systemImage: "quote.opening", action: quote)
        }
        Button("Copy", systemImage: "doc.on.doc") { copyToClipboard(message.text) }
        Button(pinned ? "Unpin for me" : "Pin for me", systemImage: "pin") { store.pin(message) }
        if own && writable {
            Divider()
            if message.files.isEmpty { Button("Edit", systemImage: "pencil") { store.beginEditing(message) } }
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = message }
        }
    }

    private func reply() {
        store.replyingTo = message
    }

    private func quote() {
        store.beginEditing(nil)
        store.quotedMessage = message
    }
}

private struct MessageText: View {
    let text: String

    var body: some View {
        if text.hasPrefix("> ") {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let quote = lines.prefix { $0.hasPrefix("> ") }
            let reply = lines.dropFirst(quote.count).joined(separator: "\n").trimmed
            VStack(alignment: .leading, spacing: 10) {
                formatted(quote.map { $0.dropFirst(2) }.joined(separator: "\n"))
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Capsule().fill(.secondary).frame(width: 2) }
                if !reply.isEmpty { formatted(reply) }
            }
        } else {
            formatted(text)
        }
    }

    private func formatted(_ value: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return Text((try? AttributedString(markdown: value, options: options)) ?? AttributedString(value))
    }
}
