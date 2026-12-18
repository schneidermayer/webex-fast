import SwiftUI
import WebexCore

struct Timeline: View {
    let store: AppStore
    let space: Space
    @Environment(\.scenePhase) private var phase
    @State private var collapsed = Set<String>()
    @State private var deleting: Message?
    @State private var atBottom = true
    @State private var resized = Date.distantPast
    @State private var anchor: String?
    @State private var unreadShown = false
    private static let end = "end"

    var body: some View {
        let messages = store.history?.messages ?? store.currentMessages
        let readers = store.history == nil ? store.readers(of: messages) : [:]
        let threads = MessageThread.group(messages)
        let unread = store.history == nil ? store.firstUnread(in: messages) : nil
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
                                guard let anchor else { return }
                                reader.scrollTo(anchor, anchor: .top)
                                // Hold the scroll position while previews load.
                                self.anchor = anchor
                                try? await Task.sleep(for: .seconds(5))
                                if self.anchor == anchor { self.anchor = nil }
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
                        if let parent = thread.root.parentId, index == 0 || threads[index - 1].root.parentId != parent {
                            // The thread starts before the loaded messages.
                            Button("Reply in a thread", systemImage: "arrowshape.turn.up.left") {
                                Task { await store.revealParent(of: thread.root) }
                            }
                            .buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary)
                            .padding(.leading, 52).padding(.top, 8)
                        }
                        row(thread.root, readers[thread.root.id], after: index == 0 ? nil : threads[index - 1].standalone,
                            unread: unread)
                        if !thread.replies.isEmpty { replies(thread, readers, unread: unread) }
                    }
                    Color.clear.frame(height: 1).id(Self.end)
                        .onAppear { atBottom = true }
                        .onDisappear {
                            // A growing composer covers the end for a moment, until the timeline follows.
                            if resized.timeIntervalSinceNow < -0.2 { atBottom = false }
                        }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
            }
            .environment(\.openURL, OpenURLAction { url in
                ["https", "http", "mailto"].contains(url.scheme) ? .systemAction : .discarded
            })
            .overlay {
                if threads.isEmpty && !store.loading.contains(space.id) {
                    ContentUnavailableView("Start the conversation", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .onChange(of: messages.last?.id, initial: true) { old, last in
                if !unreadShown, let unread {
                    unreadShown = true
                    reader.scrollTo(unread, anchor: .top)
                    return
                }
                guard store.revealMessageId == nil, last != nil,
                      old == last || atBottom || messages.last?.personId == store.me.id else { return }
                reader.scrollTo(Self.end, anchor: .bottom)
            }
            // Previews, reactions and read receipts can change row heights.
            .onChange(of: store.details) { keepPosition(reader) }
            .onChange(of: readers) { keepPosition(reader) }
            .background {
                GeometryReader { area in
                    Color.clear.onChange(of: area.size.height) {
                        guard atBottom else { return }
                        resized = .now
                        keepPosition(reader)
                    }
                }
            }
            .onChange(of: store.history == nil) { _, latest in
                if latest && store.revealMessageId == nil { reader.scrollTo(Self.end, anchor: .bottom) }
            }
            .task(id: store.revealMessageId) {
                guard let id = store.revealMessageId else { return }
                atBottom = false
                if let parent = messages.first(where: { $0.id == id })?.parentId { collapsed.remove(parent) }
                await Task.yield()
                reader.scrollTo(id, anchor: .center)
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { store.revealMessageId = nil }
            }
        }
        .onChange(of: phase, initial: true) { _, phase in
            store.viewingMessages = phase == .active
            if phase == .active { Task { await store.resumeReading(space.id) } }
        }
        .onDisappear { store.viewingMessages = false }
        .alert("Delete message?", isPresented: $deleting.isPresent(), presenting: deleting) { message in
            Button("Delete", role: .destructive) { Task { await store.deleteMessage(message) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.quoteText.prefix(140)) }
    }

    private func keepPosition(_ reader: ScrollViewProxy) {
        guard store.history == nil, store.revealMessageId == nil else { return }
        if atBottom {
            reader.scrollTo(Self.end, anchor: .bottom)
        } else if let anchor {
            reader.scrollTo(anchor, anchor: .top)
        }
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

    private func row(_ message: Message, _ readers: [Person]?, after previous: Message?, unread: String?) -> some View {
        let continued = previous.map(message.continues) == true && !store.pinned.contains(message.id) && message.id != unread
        return VStack(alignment: .leading, spacing: 0) {
            if message.id == unread { newMessages }
            MessageRow(store: store, message: message, author: store.author(of: message),
                       reactions: store.details[message.id]?.reactions ?? [],
                       writable: space.canPost(as: store.me), continued: continued, deleting: $deleting)
            if let readers { SeenBy(people: readers) }
        }
        .id(message.id)
    }

    private var newMessages: some View {
        HStack {
            Rectangle().fill(.red.opacity(0.6)).frame(height: 1)
            Text("New").font(.caption.weight(.semibold)).foregroundStyle(.red)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("New messages")
    }

    private func replies(_ thread: MessageThread, _ readers: [String: [Person]], unread: String?) -> some View {
        let hidden = collapsed.contains(thread.id)
        return VStack(alignment: .leading, spacing: 4) {
            if !hidden {
                VStack(spacing: 0) {
                    ForEach(Array(thread.replies.enumerated()), id: \.element.id) { index, reply in
                        row(reply, readers[reply.id], after: index == 0 ? nil : thread.replies[index - 1], unread: unread)
                    }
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
                    collapsed.toggle(thread.id)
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
    let author: Person
    let reactions: [Reaction]
    let writable: Bool
    let continued: Bool
    @Binding var deleting: Message?
    @State private var hovered = false
    @State private var picking = false

    private var own: Bool { message.personId == store.me.id }
    private var pinned: Bool { store.pinned.contains(message.id) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if continued {
                Text(message.created, style: .time).font(.system(size: 9))
                    .foregroundStyle(hovered ? AnyShapeStyle(.secondary) : AnyShapeStyle(.clear))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 31, height: 18)
                    .accessibilityLabel("\(own ? "You" : author.displayName), \(message.created.formatted(date: .omitted, time: .shortened))")
            } else {
                Avatar(author, size: 31)
            }
            VStack(alignment: .leading, spacing: 4) {
                if !continued {
                    HStack(spacing: 7) {
                        Text(own ? "You" : author.displayName).fontWeight(.semibold).foregroundStyle(.primary).lineLimit(1)
                        Text(message.created, style: .time).font(.caption)
                        if message.updated != nil { Text("Edited").font(.caption) }
                        if pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange) }
                    }
                    .foregroundStyle(.secondary)
                }
                if !message.text.isEmpty {
                    MessageText(text: message.displayText, mentions: message.mentionNames)
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(message.files.enumerated()), id: \.element) { index, url in
                    AttachmentView(store: store, message: message, index: index, url: url)
                }
                if !reactions.isEmpty { ReactionBar(store: store, message: message, reactions: reactions) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.top, continued ? 2 : 9)
        .padding(.bottom, 3)
        .contentShape(Rectangle())
        .background(store.revealMessageId == message.id ? Color.accentColor.opacity(0.23)
                        : message.mentions(store.me) ? .orange.opacity(hovered ? 0.18 : 0.11)
                        : .primary.opacity(hovered ? 0.06 : 0),
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay(alignment: .topTrailing) {
            if hovered || picking {
                HStack(spacing: 0) {
                    IconButton("Add reaction", "face.smiling", size: 26) { picking = true }
                        .popover(isPresented: $picking) { ReactionPicker(store: store, message: message, shown: $picking) }
                    if writable {
                        IconButton("Reply in thread", "arrowshape.turn.up.left", size: 26, action: reply)
                        IconButton("Quote", "quote.opening", size: 26, action: quote)
                    }
                    IconButton(pinned ? "Unpin" : "Pin", pinned ? "pin.slash" : "pin", size: 26) { store.pin(message) }
                    Menu { actions } label: { Image(systemName: "ellipsis").frame(width: 26, height: 26) }
                        .iconMenu()
                }
                .padding(2)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.14), radius: 3)
                .padding(.trailing, 6)
                // Short rows are lower than the bar, and the next row would cover its end.
                .offset(y: continued ? -16 : 0)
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
        Button("Add reaction", systemImage: "face.smiling") { picking = true }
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
    var mentions: [String] = []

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
        var text = (try? AttributedString(markdown: value, options: options)) ?? AttributedString(value)
        for mention in Set(mentions) {
            var start = text.startIndex
            while let range = text[start...].range(of: mention) {
                text[range].swiftUI.foregroundColor = .accentColor
                text[range].inlinePresentationIntent = .stronglyEmphasized
                start = range.upperBound
            }
        }
        return Text(text)
    }
}
