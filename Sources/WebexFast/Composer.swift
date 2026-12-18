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
            if let file {
                HStack {
                    Image(systemName: "doc.fill")
                    Text(file.lastPathComponent).lineLimit(1)
                    IconButton("Remove file", "xmark", size: 20) { store.attachments[space.id] = nil }
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(.primary.opacity(0.08), in: Capsule())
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
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 14)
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
            await Task.yield()
            focused = true
        }
        .onChange(of: store.editingMessage ?? store.replyingTo) { _, _ in focused = true }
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
            .onExitCommand(perform: cancel)
            .onKeyPress(.upArrow) {
                guard !editing, input.wrappedValue.isEmpty, file == nil, store.editLastOwnMessage() else { return .ignored }
                return .handled
            }
            .onSubmit {
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    if let editor {
                        editor.insertText("\n", replacementRange: editor.selectedRange())
                    } else {
                        insert("", "\n")
                    }
                } else {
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
            Text(offline ? "Reconnect to send" : "⇧↩ for a new line")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .padding(.trailing, 6)
            Button(action: send) {
                Image(systemName: editing ? "checkmark" : "arrow.up")
                    .font(.system(size: 14, weight: .semibold))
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
