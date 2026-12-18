import SwiftUI
import UniformTypeIdentifiers
import WebexCore

struct Composer: View {
    @Bindable var store: AppStore
    let space: Space
    let maxHeight: CGFloat
    /// The height the user dragged the text area to, or 0 to grow with the text.
    @AppStorage("composerHeight") private var height = 0.0
    @State private var shownHeight: CGFloat = 0
    @State private var dragStart: CGFloat?
    @FocusState private var focused: Bool
    @State private var choosingFile = false
    /// The highlighted mention suggestion.
    @State private var suggestion = 0
    /// Where Escape closed the mention suggestions.
    @State private var dismissedMention: Int?

    private var editing: Bool { store.editingMessage != nil }
    private var input: Binding<String> {
        editing ? $store.editText : Binding(
            get: { store.drafts[space.id] ?? "" },
            set: { store.updateDraft($0, for: space.id) }
        )
    }

    private var files: [URL] { editing ? [] : store.attachments[space.id] ?? [] }
    private var sending: Bool { store.sending.contains(space.id) }
    private var offline: Bool { store.connectionStatus == .offline || store.connectionStatus == .signIn }
    private var canSend: Bool { !offline && !sending && (!files.isEmpty || !input.wrappedValue.trimmed.isEmpty) }

    var body: some View {
        let mention = self.mention
        let people = mention.map { people(matching: $0.query) } ?? []
        VStack(alignment: .leading, spacing: 8) {
            if let message = store.editingMessage ?? store.replyingTo {
                HStack {
                    Image(systemName: editing ? "pencil" : "arrowshape.turn.up.left")
                    Text(editing ? "Editing message" : "\(store.author(of: message).displayName) · \(message.quoteText)").lineLimit(1)
                    Spacer()
                    IconButton("Cancel", "xmark", size: 21, action: cancel)
                }
                .foregroundStyle(.secondary)
                .padding(.leading, 7)
            }
            if !editing, let quote = store.quotedMessage {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(store.author(of: quote).displayName).fontWeight(.medium)
                            Button("Go to message") { Task { await store.reveal(quote) } }.buttonStyle(.borderless)
                        }
                        Text(quote.quoteText).lineLimit(2)
                    }
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Capsule().fill(.secondary).frame(width: 2) }
                    Spacer()
                    IconButton("Remove quote", "xmark", size: 21) { store.quotedMessage = nil }
                }
                .font(.callout)
            }
            if !files.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(files, id: \.self) { file in
                        HStack {
                            Image(systemName: "doc.fill")
                            Text(file.lastPathComponent).lineLimit(1)
                            IconButton("Remove \(file.lastPathComponent)", "xmark", size: 20) {
                                store.attachments[space.id]?.removeAll { $0 == file }
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.primary.opacity(0.08), in: Capsule())
                    }
                }
            }
            textArea
            toolbar
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background {
            RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.04))
                .onTapGesture(perform: focusAtEnd)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(focused ? Color.webexBlue.opacity(0.75) : .primary.opacity(0.18))
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) { resizeHandle }
        .overlay(alignment: .topLeading) {
            Group {
                if let mention, !people.isEmpty {
                    suggestions(people, for: mention)
                } else {
                    TypingIndicator(store: store, space: space).padding(.leading, 8)
                }
            }
            .alignmentGuide(.top) { $0[.bottom] + 4 }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 14)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            do { store.attach(try result.get(), to: space.id) }
            catch { store.errorBanner = error.localizedDescription }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !editing, !files.isEmpty else { return false }
            store.attach(files, to: space.id)
            return true
        }
        .onChange(of: mention?.query) { suggestion = 0 }
        .task(id: mention != nil) {
            if mention != nil { await store.loadMembers(of: space.id) }
        }
        .task(id: space.id) {
            dismissExistingMention()
            choosingFile = false
            await Task.yield()
            focused = true
        }
        .onChange(of: store.editingMessage ?? store.replyingTo) { _, _ in
            dismissExistingMention()
            focused = true
        }
        .onChange(of: store.quotedMessage) { focused = true }
    }

    private var textArea: some View {
        let fixed: CGFloat? = height > 0 ? min(height, maxHeight) : nil
        let lines = fixed.map { max(1, Int($0 / Self.lineHeight)) } ?? 7
        return TextField("Write a message to \(store.title(of: space))", text: input, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .lineLimit((fixed == nil ? 1 : lines)...lines)
            .focused($focused)
            .id(space.id) // ⌘Z must not bring back text from another space.
            .onExitCommand {
                if let mention { dismissedMention = mention.range.location } else { cancel() }
            }
            .onKeyPress(.upArrow) {
                if moveSuggestion(by: -1) { return .handled }
                guard !editing, input.wrappedValue.isEmpty, files.isEmpty, store.editLastOwnMessage() else { return .ignored }
                return .handled
            }
            .onKeyPress(.downArrow) { moveSuggestion(by: 1) ? .handled : .ignored }
            .onKeyPress(.tab) { completeMention() ? .handled : .ignored }
            .onKeyPress(keys: ["v"]) { press in
                press.modifiers == .command && !editing && pasteFiles() ? .handled : .ignored
            }
            .onSubmit {
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    type("\n")
                } else if !completeMention() {
                    send()
                }
            }
            .frame(height: fixed, alignment: .top)
            .onChange(of: height) {
                // AppKit scrolls back to the first line when the field changes its size.
                Task { if let editor { editor.scrollRangeToVisible(editor.selectedRange()) } }
            }
            .background {
                GeometryReader { area in
                    Color.clear.onChange(of: area.size.height, initial: true) { shownHeight = $1 }
                }
            }
            .padding(.horizontal, 5)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active = phase { NSCursor.iBeam.set() } else { NSCursor.arrow.set() }
            }
    }

    private static let lineHeight: CGFloat = 17

    private var resizeHandle: some View {
        Capsule().fill(.primary.opacity(dragStart == nil ? 0.2 : 0.45))
            .frame(width: 34, height: 4)
            .frame(maxWidth: .infinity)
            .frame(height: 12)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active = phase { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = dragStart ?? shownHeight
                    dragStart = start
                    resize(to: start - drag.translation.height)
                }
                .onEnded { _ in dragStart = nil })
            .simultaneousGesture(TapGesture(count: 2).onEnded { height = 0 })
            .help("Drag to resize, double-click to fit the text")
            .accessibilityElement()
            .accessibilityLabel("Message field height")
            .accessibilityAdjustableAction { direction in
                resize(to: shownHeight + (direction == .increment ? 2 : -2) * Self.lineHeight)
            }
    }

    /// A single line goes back to growing with the text.
    private func resize(to value: CGFloat) {
        height = value < Self.lineHeight * 1.5 ? 0 : min(value, maxHeight)
    }

    private var toolbar: some View {
        HStack(spacing: 3) {
            IconButton("Attach file", "paperclip") { choosingFile = true }.disabled(editing)
            Menu {
                Button("Bold") { insert("**", "bold", "**") }
                Button("Italic") { insert("_", "italic", "_") }
                Button("Code") { insert("`", "code", "`") }
                Button("Link") { insert("[", "description", "](https://)") }
                Button("Quote") { insert("> ", "quote") }
            } label: {
                Image(systemName: "textformat").font(.system(size: 15)).frame(width: 27)
            }
            .iconMenu().help("Format selected text")
            IconButton("Emoji", "face.smiling") {
                focused = true
                NSApp.orderFrontCharacterPalette(nil)
            }
            IconButton("Mention someone", "at") {
                let before = selection.map { (input.wrappedValue as NSString).substring(to: $0.location) } ?? input.wrappedValue
                type(before.last.map(\.isWhitespace) == false ? " @" : "@")
            }
            Spacer()
            Text(offline ? "Reconnect to send" : "⇧↩ for a new line")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .padding(.trailing, 6)
            Button(action: send) {
                Group {
                    if sending {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: editing ? "checkmark" : "arrow.up").font(.system(size: 14, weight: .semibold))
                    }
                }
                .frame(width: 28, height: 28)
                    .foregroundStyle(canSend ? Color.white : .secondary)
                    .background(canSend ? Color.webexBlue : .primary.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help(editing ? "Save edit" : "Send")
            .accessibilityLabel(editing ? "Save edit" : "Send")
        }
    }

    private var editor: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }

    /// The caret in the text area, if it has focus.
    private var selection: NSRange? {
        editor.flatMap { $0.string == input.wrappedValue ? $0.selectedRange() : nil }
    }

    /// Types at the caret, like the keyboard.
    private func type(_ text: String) {
        if let editor, let selection {
            editor.insertText(text, replacementRange: selection)
        } else {
            input.wrappedValue += text
        }
        focused = true
    }

    private struct Mention {
        let range: NSRange
        let query: String
    }

    private static let everyone = Person(id: "all", displayName: "All", email: "")

    /// The `@name` typed before the caret.
    /// Suggests only for an `@` typed now, not for a mention the text already ends with.
    private func dismissExistingMention() {
        dismissedMention = nil
        dismissedMention = mention?.range.location
    }

    private var mention: Mention? {
        let text = input.wrappedValue
        guard text.contains("@") else { return nil }
        let caret = selection ?? NSRange(location: text.utf16.count, length: 0)
        guard caret.length == 0 else { return nil }
        let before = (text as NSString).substring(to: caret.location)
        guard let at = before.lastIndex(of: "@"), at == before.startIndex || before[before.index(before: at)].isWhitespace
        else { return nil }
        let query = before[before.index(after: at)...]
        guard query.count <= 30, query.last?.isWhitespace != true, query.filter(\.isWhitespace).count <= 1 else { return nil }
        let start = before.utf16.distance(from: before.startIndex, to: at)
        guard start != dismissedMention else { return nil }
        return Mention(range: NSRange(location: start, length: caret.location - start), query: String(query))
    }

    private func people(matching query: String) -> [Person] {
        var people = space.members.filter { $0.id != store.me.id }
        if space.kind != .direct { people.append(Self.everyone) }
        let query = query.lowercased()
        return Array(people.lazy.filter {
            let name = $0.displayName.lowercased()
            return query.isEmpty || name.hasPrefix(query) || name.contains(" " + query)
        }.prefix(8))
    }

    private func suggestions(_ people: [Person], for mention: Mention) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                Button { complete(person, mention) } label: {
                    HStack(spacing: 8) {
                        if person == Self.everyone {
                            Image(systemName: "person.3.fill").frame(width: 22)
                            Text("All").fontWeight(.medium)
                            Text("Everyone in this space").foregroundStyle(.secondary)
                        } else {
                            Avatar(person, size: 22)
                            Text(person.displayName).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 7).frame(height: 30)
                    .background(index == min(suggestion, people.count - 1) ? Color.accentColor.opacity(0.22) : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .frame(width: 280)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.16), radius: 6)
    }

    private func moveSuggestion(by step: Int) -> Bool {
        guard let mention else { return false }
        let count = people(matching: mention.query).count
        guard count > 0 else { return false }
        suggestion = (min(suggestion, count - 1) + step + count) % count
        return true
    }

    private func completeMention() -> Bool {
        guard let mention else { return false }
        let people = people(matching: mention.query)
        guard !people.isEmpty else { return false }
        complete(people[min(suggestion, people.count - 1)], mention)
        return true
    }

    private func complete(_ person: Person, _ mention: Mention) {
        let text = "@\(person.displayName) "
        if let editor, selection != nil {
            editor.insertText(text, replacementRange: mention.range)
        } else {
            input.wrappedValue = (input.wrappedValue as NSString).replacingCharacters(in: mention.range, with: text)
        }
        focused = true
    }

    /// Attaches copied files or images. Text pastes as usual.
    private func pasteFiles() -> Bool {
        let board = NSPasteboard.general
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            store.attach(urls, to: space.id)
            return true
        }
        guard board.string(forType: .string) == nil, let image = board.data(forType: .png)
                ?? board.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) })
        else { return false }
        do {
            let folder = AttachmentView.previews.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "Image.png")
            try image.write(to: file)
            store.attach([file], to: space.id)
        } catch {
            store.errorBanner = error.localizedDescription
        }
        return true
    }

    /// Focusing alone would select the whole draft.
    private func focusAtEnd() {
        if focused, let editor {
            editor.moveToEndOfDocument(nil)
            return
        }
        focused = true
        Task { if let editor { editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0)) } }
    }

    private func insert(_ prefix: String, _ placeholder: String, _ suffix: String = "") {
        let text = input.wrappedValue as NSString
        let range = editor?.string == text as String ? editor?.selectedRange() : nil
        let selection = range ?? NSRange(location: text.length, length: 0)
        let value = selection.length == 0 || prefix.isEmpty ? placeholder : text.substring(with: selection)
        input.wrappedValue = text.replacingCharacters(in: selection, with: prefix + value + suffix)
        focused = true
    }

    private func send() {
        guard canSend else { return }
        Task { if space.id == store.selectedSpaceId { await store.submitComposer() } }
    }

    private func cancel() {
        if editing { store.beginEditing(nil) }
        else if store.quotedMessage != nil { store.quotedMessage = nil }
        else { store.replyingTo = nil }
    }
}

/// Who else is typing in the space, for 10 seconds after each start.
private struct TypingIndicator: View {
    let store: AppStore
    let space: Space

    var body: some View {
        if let typing = store.typing[space.id], !typing.isEmpty {
            // Redraws only when someone stops counting as typing.
            TimelineView(.explicit(typing.values.map { $0.addingTimeInterval(10) }.sorted())) { context in
                let names = typing.filter { $0.value.timeIntervalSince(context.date) > -10 }.keys.map(name).sorted()
                if !names.isEmpty {
                    Text(caption(names)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private func name(_ id: String) -> String {
        store.people[id]?.displayName ?? space.members.first { $0.id == id }?.displayName ?? "Someone"
    }

    private func caption(_ names: [String]) -> String {
        switch names.count {
        case 1: "\(names[0]) is typing…"
        case 2: "\(names[0]) and \(names[1]) are typing…"
        default: "Several people are typing…"
        }
    }
}
