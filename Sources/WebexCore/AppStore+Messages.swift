import Foundation

extension AppStore {
    public func pin(_ message: Message) {
        cache.mark("pin", id: message.id, enabled: pinned.toggle(message.id))
    }

    public func pins(in roomId: String) -> [Message] {
        cache.pinnedMessages(roomId: roomId)
    }

    public func sharedContent(in roomId: String) async -> (files: [Message], links: [URL]) {
        await cache.sharedContent(roomId: roomId)
    }

    public func search(_ query: String, in roomId: String? = nil) {
        searchResults = cache.searchMessages(query: query, roomId: roomId)
    }

    public func reveal(_ message: Message) async {
        guard let space = spaces.first(where: { $0.id == message.roomId }) else { return }
        await selectSpace(space)
        guard selectedSpaceId == space.id else { return }
        if currentMessages.contains(where: { $0.id == message.id }) {
            revealMessageId = message.id
        } else {
            browse(around: message)
        }
    }

    /// Shows the thread of a reply whose parent isn't loaded.
    public func revealParent(of message: Message) async {
        guard let id = message.parentId else { return }
        var parent = cache.message(id: id)
        if parent == nil, let found = await perform({ try await $0.message(id: id, roomId: message.roomId) }) {
            cache.saveMessages([found])
            parent = found
        }
        if let parent { await reveal(parent) }
    }

    public func browse(around message: Message?) {
        guard let message else {
            history = nil
            revealMessageId = nil
            return
        }
        let older = cache.loadMessages(roomId: message.roomId, before: message, limit: 25)
        let newer = cache.loadMessages(roomId: message.roomId, after: message, limit: 25)
        history = (older + [message] + newer, message.id)
        revealMessageId = message.id
    }

    @discardableResult
    public func loadMessages(for roomId: String, earlier: Bool = false) async -> Message? {
        guard !earlier || selectedSpaceId == roomId, loading.insert(roomId).inserted else { return nil }
        let session = cache
        defer { if session === cache { loading.remove(roomId) } }

        let previous = selectedSpaceId == roomId ? currentMessages : cache.loadMessages(roomId: roomId, limit: Self.pageSize)
        let before = earlier ? previous.first : nil
        let page = connectionStatus == .offline ? nil : await perform {
            try await $0.listMessages(roomId: roomId, before: before?.id, max: Self.pageSize)
        }
        guard session === cache else { return nil }

        if earlier {
            let batch = page ?? cache.loadMessages(roomId: roomId, before: before, limit: Self.pageSize)
            if page != nil { cache.saveMessages(batch) }
            guard selectedSpaceId == roomId, currentMessages.first?.id == before?.id else { return nil }
            let ids = Set(currentMessages.map(\.id))
            currentMessages.insert(contentsOf: batch.filter { !ids.contains($0.id) }, at: 0)
            canLoadEarlier = batch.count == Self.pageSize
            refreshDetails(.history)
            return nil
        }

        guard let page else { return nil }
        loaded.insert(roomId)
        if selectedSpaceId == roomId {
            if currentMessages.count <= Self.pageSize { canLoadEarlier = page.count == Self.pageSize }
            refreshDetails()
            Task { await sendReceipt() }
        }
        guard previous != page else { return page.last }
        let ids = Set(page.map(\.id))
        let oldest = page.count == Self.pageSize ? page.first?.created : nil
        for message in previous where message.created > (oldest ?? .distantPast) && !ids.contains(message.id) {
            removeMessage(message.id, from: roomId)
        }
        let known = Set(previous)
        cache.saveMessages(page.filter { !known.contains($0) })
        if selectedSpaceId == roomId {
            let kept = currentMessages.filter { !ids.contains($0.id) }
            currentMessages = kept.isEmpty ? page : (kept + page).sorted { $0.created < $1.created }
        }
        return page.last
    }

    public var replyingTo: Message? {
        get { selectedSpaceId.flatMap { replies[$0] } }
        set {
            guard let id = selectedSpaceId, newValue == nil || newValue?.roomId == id else { return }
            beginEditing(nil)
            replies[id] = newValue
            if let text = drafts[id] { cache.saveDraft(roomId: id, text: text, replyId: newValue?.id) }
        }
    }

    public func updateDraft(_ text: String, for roomId: String) {
        guard (drafts[roomId] ?? "") != text else { return }
        drafts[roomId] = text.isEmpty ? nil : text
        cache.saveDraft(roomId: roomId, text: text, replyId: replies[roomId]?.id)
        signalTyping(!text.isEmpty, in: roomId)
    }

    /// Tells others that I'm typing, at most every 5 seconds, and when I stop.
    func signalTyping(_ active: Bool, in roomId: String) {
        guard let api = live else { return }
        if active {
            guard typingSent[roomId].map({ $0.timeIntervalSinceNow < -5 }) ?? true else { return }
            typingSent[roomId] = .now
        } else {
            guard typingSent.removeValue(forKey: roomId) != nil else { return }
        }
        Task { try? await api.typing(active, in: roomId) }
    }

    /// Mentions show as `@Name` while editing.
    public func beginEditing(_ message: Message?) {
        editingMessage = message
        editText = message?.displayText ?? ""
    }

    /// Edits the latest own text message, like ↑ in the Webex desktop app.
    @discardableResult public func editLastOwnMessage() -> Bool {
        guard let message = currentMessages.last(where: { $0.personId == me.id && $0.files.isEmpty }) else { return false }
        beginEditing(message)
        return true
    }

    public func attachmentInfo(_ url: URL) async -> SharedFile? {
        if let info = fileInfo[url] { return info }
        guard let info = await quietly({ try await $0.attachmentInfo(url) }) else { return nil }
        fileInfo[url] = info
        return info
    }

    /// Accepts files up to the Webex limit.
    public func attach(_ files: [URL], to roomId: String) {
        for file in files where attachments[roomId]?.contains(file) != true {
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true, values?.fileSize ?? .max <= Upload.limit else {
                errorBanner = "Can’t attach \(file.lastPathComponent): choose files up to 100 MB."
                continue
            }
            attachments[roomId, default: []].append(file)
        }
    }

    public func previewData(_ url: URL) async -> Data? {
        guard let download = await quietly({ try await $0.download(url) }) else { return nil }
        // Mapped data stays readable after the file is gone.
        defer { try? FileManager.default.removeItem(at: download.file) }
        return try? Data(contentsOf: download.file, options: .alwaysMapped)
    }

    public func download(_ url: URL) async -> Download? {
        await perform { try await $0.download(url) }
    }

    public func submitComposer() async {
        guard let roomId = selectedSpaceId, let space = selectedSpace, space.canPost(as: me),
              !sending.contains(roomId) else { return }
        let text = editingMessage == nil ? drafts[roomId] ?? "" : editText
        let files = editingMessage == nil ? attachments[roomId] ?? [] : []
        guard !text.trimmed.isEmpty || !files.isEmpty else { return }
        let session = cache
        sending.insert(roomId)
        defer { if session === cache { sending.remove(roomId) } }
        let markup = text.trimmed.mentioning(space.members)

        if let editing = editingMessage {
            if await editMessage(editing, newText: markup), editingMessage == editing, text == editText {
                beginEditing(nil)
            }
            return
        }

        let reply = replyingTo
        let parent = reply?.parentId ?? reply?.id
        let quote = quotedMessage
        var body = markup
        if let quote, quote.roomId == roomId {
            let person = quote.personId == me.id ? me : people[quote.personId]
            body = quote.quoting(as: person?.displayName ?? quote.personName) + "\n\n" + body
        }
        // Webex takes one file per message, so the text goes with the first.
        let batch: [URL?] = files.isEmpty ? [nil] : files
        for file in batch {
            guard let sent = await send(body, to: roomId, parentId: parent, file: file) else { return }
            if selectedSpaceId == roomId {
                history = nil
                // Replies show under their thread, which may be far from the end.
                if parent != nil { revealMessageId = sent.id }
            }
            if let file { attachments[roomId]?.removeAll { $0 == file } }
            guard !body.isEmpty else { continue }
            body = ""
            if (drafts[roomId] ?? "") == text && replies[roomId] == reply {
                replies[roomId] = nil
                updateDraft("", for: roomId)
            }
            if let quote, quotedMessage == quote { quotedMessage = nil }
        }
    }

    @discardableResult
    public func send(_ text: String, to roomId: String, parentId: String? = nil, file: URL? = nil) async -> Message? {
        guard let sent = await perform({
            try await $0.sendMessage(to: .space(roomId), text: text, parentId: parentId, file: file)
        }) else { return nil }
        appendMessage(sent)
        return sent
    }

    @discardableResult
    public func editMessage(_ message: Message, newText: String) async -> Bool {
        guard message.personId == me.id, !newText.trimmed.isEmpty, let updated = await perform({
            try await $0.editMessage(id: message.id, roomId: message.roomId, text: newText)
        }) else { return false }
        replace(updated)
        return true
    }

    /// Shows an edit made elsewhere.
    func reload(_ id: String, in roomId: String) async {
        guard cache.containsMessage(id), let message = await quietly({ try await $0.message(id: id, roomId: roomId) })
        else { return }
        replace(message)
    }

    private func replace(_ message: Message) {
        let id = message.id
        if let index = currentMessages.firstIndex(where: { $0.id == id }) { currentMessages[index] = message }
        if let index = history?.messages.firstIndex(where: { $0.id == id }) { history?.messages[index] = message }
        if let index = searchResults.firstIndex(where: { $0.id == id }) { searchResults[index] = message }
        if replies[message.roomId]?.id == id { replies[message.roomId] = message }
        if quotedMessage?.id == id { quotedMessage = message }
        cache.saveMessages([message])
    }

    public func deleteMessage(_ message: Message) async {
        guard message.personId == me.id, await perform({
            try await $0.deleteMessage(id: message.id, roomId: message.roomId)
        }) != nil else { return }
        removeMessage(message.id, from: message.roomId)
    }

    func removeMessage(_ id: String, from roomId: String) {
        if history?.anchor == id { history = nil }
        history?.messages.removeAll { $0.id == id }
        searchResults.removeAll { $0.id == id }
        if let reply = replies[roomId], reply.id == id || reply.parentId == id {
            replies[roomId] = nil
            if let text = drafts[roomId] { cache.saveDraft(roomId: roomId, text: text) }
        }
        if editingMessage?.id == id { beginEditing(nil) }
        if quotedMessage?.id == id { quotedMessage = nil }
        if roomId == selectedSpaceId { currentMessages.removeAll { $0.id == id } }
        if pinned.remove(id) != nil { cache.mark("pin", id: id, enabled: false) }
        cache.deleteMessage(id: id)
    }

    public func sendDirect(to email: String, text: String) async -> Bool {
        let email = email.trimmed
        guard email.isEmail, !text.trimmed.isEmpty,
              let message = await perform({ try await $0.sendMessage(to: .email(email), text: text.trimmed, parentId: nil, file: nil) })
        else { return false }

        let session = cache
        var room = spaces.first { $0.id == message.roomId }
        if room == nil { room = await perform { try await $0.space(id: message.roomId) } }
        guard session === cache else { return false }
        let space = room ?? Space(id: message.roomId, title: email, kind: .direct)
        upsertSpace(space)
        await selectSpace(space)
        if session === cache { appendMessage(message) }
        return true
    }

    func appendMessage(_ message: Message) {
        let roomId = message.roomId
        if roomId == selectedSpaceId {
            guard !currentMessages.contains(where: { $0.id == message.id }) else { return }
            currentMessages.append(message)
            if !message.files.isEmpty { refreshDetails(.latest) }
            Task {
                await resolve([message.personId])
                await sendReceipt()
            }
        }
        cache.saveMessages([message])
        if typing[roomId]?[message.personId] != nil { typing[roomId]?[message.personId] = nil }

        guard var space = spaces.first(where: { $0.id == roomId }) else { return }
        if message.personId != me.id { received(message, in: &space) }
        space.lastActivity = max(space.lastActivity, message.created)
        upsertSpace(space)
    }
}

extension AppStore {
    /// Remembers where unread messages begin before the space is marked read.
    func noteUnread(in space: Space) {
        guard space.unreadCount > 0 else {
            unreadSince = nil
            return
        }
        let others = currentMessages.filter { $0.personId != me.id }
        unreadSince = seen[space.id]?[me.id] ?? others.suffix(space.unreadCount).first?.created.addingTimeInterval(-0.01)
    }

    /// The first message from others after `unreadSince`.
    public func firstUnread(in messages: [Message]) -> String? {
        guard let since = unreadSince else { return nil }
        return messages.first { $0.personId != me.id && $0.created.isAfter(since) }?.id
    }

    public func mentionsMe(_ message: Message) -> Bool {
        let text = message.text
        guard message.personId != me.id, text.contains("<@") else { return false }
        return text.contains("<@all>") || text.contains("<@personId:\(me.id)") || text.contains("<@personId:\(me.id.webexResourceId)")
            || !me.email.isEmpty && text.contains("<@personEmail:\(me.email)")
    }
}

public extension Message {
    /// The `@Name`s that `displayText` shows for mentions.
    var mentions: [String] {
        guard text.contains("<@") else { return [] }
        var names = text.matches(of: /<@(?:personId|personEmail):[^|>]+(?:\|([^>]+))?>/).map { "@\($0.1 ?? "person")" }
        if text.contains("<@all>") { names.append("@all") }
        return names
    }
}

extension String {
    /// Turns `@Name` of these people, and `@all`, into Webex mention markup.
    func mentioning(_ people: [Person]) -> String {
        guard contains("@") else { return self }
        var markup = ["all": "<@all>", "All": "<@all>"]
        for person in people where !person.displayName.isEmpty {
            markup[person.displayName] = "<@personId:\(person.id)|\(person.displayName)>"
        }
        // Longer names first, so `@Anna Maria` wins over `@Anna`.
        let names = markup.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:))
        guard let regex = try? NSRegularExpression(pattern: "(?<![\\w@<])@(\(names.joined(separator: "|")))(?!\\w)")
        else { return self }
        var result = ""
        var rest = startIndex
        for match in regex.matches(in: self, range: NSRange(startIndex..., in: self)) {
            guard let whole = Range(match.range, in: self), let name = Range(match.range(at: 1), in: self) else { continue }
            result += self[rest..<whole.lowerBound]
            result += markup[String(self[name])] ?? ""
            rest = whole.upperBound
        }
        return result + self[rest...]
    }
}
