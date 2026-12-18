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
            refreshDetails(earlier: true)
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
    }

    public func beginEditing(_ message: Message?) {
        editingMessage = message
        editText = message?.text ?? ""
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

    public func previewData(_ url: URL) async -> Data? {
        await quietly { try await $0.download(url).data }
    }

    public func download(_ url: URL) async -> Download? {
        await perform { try await $0.download(url) }
    }

    public func submitComposer() async {
        guard let roomId = selectedSpaceId, selectedSpace?.canPost(as: me) == true, !sending.contains(roomId) else { return }
        let text = editingMessage == nil ? drafts[roomId] ?? "" : editText
        let file = editingMessage == nil ? attachments[roomId] : nil
        guard !text.trimmed.isEmpty || file != nil else { return }
        let session = cache
        sending.insert(roomId)
        defer { if session === cache { sending.remove(roomId) } }

        if let editing = editingMessage {
            if await editMessage(editing, newText: text.trimmed), editingMessage == editing, text == editText {
                beginEditing(nil)
            }
            return
        }

        let reply = replyingTo
        let parent = reply?.parentId ?? reply?.id
        let quote = quotedMessage
        var body = text.trimmed
        if let quote, quote.roomId == roomId {
            let person = quote.personId == me.id ? me : people[quote.personId]
            body = quote.quoting(as: person?.displayName ?? quote.personName) + "\n\n" + body
        }
        guard await send(body, to: roomId, parentId: parent, file: file) else { return }
        if selectedSpaceId == roomId { history = nil }
        if (drafts[roomId] ?? "") == text && replies[roomId] == reply {
            replies[roomId] = nil
            updateDraft("", for: roomId)
        }
        if file != nil && attachments[roomId] == file { attachments[roomId] = nil }
        if let quote, quotedMessage == quote { quotedMessage = nil }
    }

    @discardableResult
    public func send(_ text: String, to roomId: String, parentId: String? = nil, file: URL? = nil) async -> Bool {
        guard let sent = await perform({
            try await $0.sendMessage(to: .space(roomId), text: text, parentId: parentId, file: file)
        }) else { return false }
        appendMessage(sent)
        return true
    }

    @discardableResult
    public func editMessage(_ message: Message, newText: String) async -> Bool {
        guard message.personId == me.id, !newText.trimmed.isEmpty, let updated = await perform({
            try await $0.editMessage(id: message.id, roomId: message.roomId, text: newText)
        }) else { return false }
        if let index = currentMessages.firstIndex(where: { $0.id == message.id }) {
            currentMessages[index] = updated
        }
        if let index = history?.messages.firstIndex(where: { $0.id == message.id }) { history?.messages[index] = updated }
        if let index = searchResults.firstIndex(where: { $0.id == message.id }) { searchResults[index] = updated }
        if replies[message.roomId]?.id == message.id { replies[message.roomId] = updated }
        if quotedMessage?.id == message.id { quotedMessage = updated }
        cache.saveMessages([updated])
        return true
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
            if !message.files.isEmpty { refreshDetails() }
            Task {
                await resolve([message.personId])
                await sendReceipt()
            }
        }
        cache.saveMessages([message])

        guard var space = spaces.first(where: { $0.id == roomId }) else { return }
        if message.personId != me.id { received(message, in: &space) }
        space.lastActivity = max(space.lastActivity, message.created)
        upsertSpace(space)
    }
}
