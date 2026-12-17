import SwiftUI
import UniformTypeIdentifiers
import WebexCore

struct Composer: View {
    @Bindable var store: AppStore
    let space: Space
    @Environment(\.undoManager) private var undo
    @FocusState private var focused: Bool
    @State private var choosingFile = false
    @State private var mentioning = false

    private var editing: Bool { store.editingMessage != nil }
    private var input: Binding<String> {
        editing ? $store.editText : Binding(
            get: { store.drafts[space.id] ?? "" },
            set: { store.updateDraft($0, for: space.id) }
        )
    }

    private var file: URL? { editing ? nil : store.attachments[space.id] }
    private var sending: Bool { store.sending.contains(space.id) }
    private var offline: Bool { store.connectionStatus == .offline || store.connectionStatus == .signIn }
    private var canSend: Bool { !offline && !sending && (file != nil || !input.wrappedValue.trimmed.isEmpty) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            toolbar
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
            if let file {
                HStack {
                    Image(systemName: "doc.fill")
                    Text(file.lastPathComponent).lineLimit(1)
                    IconButton("Remove file", "xmark", size: 20) { store.attachments[space.id] = nil }
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(.primary.opacity(0.08), in: Capsule())
            }
            HStack(alignment: .bottom, spacing: 12) {
                TextField("Write a message to \(store.title(of: space))", text: input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...7)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 7)
                    .focused($focused)
                    .onExitCommand(perform: cancel)
                    .onSubmit {
                        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                            insert("", "\n")
                        } else {
                            send()
                        }
                    }
                Button(action: send) {
                    Image(systemName: editing ? "checkmark" : "paperplane")
                        .font(.system(size: 15))
                        .frame(width: 46, height: 28)
                        .foregroundStyle(canSend ? Color.white : .secondary)
                        .background(canSend ? Color.webexBlue : .clear, in: Capsule())
                        .overlay(Capsule().stroke(.primary.opacity(0.28)))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help(editing ? "Save edit" : "Send")
                .accessibilityLabel(editing ? "Save edit" : "Send")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 15)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data]) { result in
            do { store.attachments[space.id] = try result.get() }
            catch { store.errorBanner = error.localizedDescription }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !editing, let url = urls.first, url.isFileURL else { return false }
            store.attachments[space.id] = url
            return true
        }
        .task(id: space.id) {
            mentioning = false
            choosingFile = false
            undo?.removeAllActions() // ⌘Z must not bring back text from another space.
            await Task.yield()
            focused = true
        }
        .onChange(of: store.editingMessage ?? store.replyingTo) { _, _ in focused = true }
        .onChange(of: store.quotedMessage) { focused = true }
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
            IconButton("Mention someone", "at") { mentioning = true }
                .popover(isPresented: $mentioning) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(space.members.filter { $0.id != store.me.id }) { person in
                                Button(person.displayName) {
                                    let mention = store.mode == .live ? "<@personId:\(person.id)|\(person.displayName)>" : "@\(person.displayName)"
                                    insert("", mention + " ")
                                    mentioning = false
                                }.buttonStyle(.plain)
                            }
                            if space.members.count < 2 { Text("No other members").foregroundStyle(.secondary) }
                        }
                        .padding()
                    }
                    .frame(width: 240)
                    .frame(maxHeight: 300)
                    .task { if store.mode == .live { await store.loadMembers(of: space.id) } }
                }
            Spacer()
            Text(offline ? "Reconnect to send" : "Shift + Enter for a new line")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func insert(_ prefix: String, _ placeholder: String, _ suffix: String = "") {
        let text = input.wrappedValue as NSString
        let editor = NSApp.keyWindow?.firstResponder as? NSTextView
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
