import SwiftUI
import WebexCore

struct SearchPanel: View {
    let store: AppStore
    let panels: Panels
    @State private var query = ""
    @FocusState private var focused: Bool
    @State private var index = 0
    @State private var listHeight: CGFloat = 390

    private enum Hit: Identifiable {
        case space(Space)
        case message(Message)
        case meeting(Meeting)
        case email(String)

        var id: String {
            switch self {
            case .space(let space): "s" + space.id
            case .message(let message): "m" + message.id
            case .meeting(let meeting): "c" + meeting.id
            case .email(let email): "e" + email
            }
        }
    }

    private var results: [Hit] {
        let term = query.trimmed
        var hits: [Hit] = []
        if panels.searchRoom == nil {
            if term.isEmail { hits.append(.email(term)) }
            let rooms = store.spaces.lazy.filter {
                term.isEmpty || $0.title.localizedStandardContains(term) || $0.members.contains { $0.email.localizedStandardContains(term) }
            }
            hits += rooms.prefix(12).map(Hit.space)
            if !term.isEmpty {
                hits += store.meetings.filter {
                    $0.title.localizedStandardContains(term) || $0.meetingNumber?.contains(term) == true
                }.map(Hit.meeting)
            }
        }
        hits += store.searchResults.map(Hit.message)
        return hits
    }

    var body: some View {
        let hits = results
        ZStack(alignment: .top) {
            Color.black.opacity(0.24).ignoresSafeArea().onTapGesture { close() }
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(panels.searchRoom == nil ? "Search spaces, meetings and messages" : "Search in this space",
                              text: $query)
                        .font(.title3)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .onChange(of: query, refresh)
                        .onChange(of: panels.searchRoom, refresh)
                        .onSubmit {
                            if hits.indices.contains(index) { select(hits[index]) }
                        }
                        .onKeyPress(.downArrow) { index = min(index + 1, max(hits.count - 1, 0)); return .handled }
                        .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
                    Button("Esc") { close() }.buttonStyle(.borderless).keyboardShortcut(.cancelAction)
                }.padding(16)
                Divider()
                if hits.isEmpty {
                    Text(query.isEmpty ? "Enter a search term" : "No results").foregroundStyle(.secondary).padding(20)
                } else {
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(hits.enumerated()), id: \.element.id) { i, hit in
                                    Button { select(hit) } label: {
                                        HStack(spacing: 10) {
                                            label(hit)
                                            Spacer(minLength: 0)
                                        }
                                        .padding(9)
                                        .background(.primary.opacity(i == index ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 8))
                                        .contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                }
                            }
                            .padding(6)
                            .onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
                        }
                        .frame(height: min(390, listHeight))
                        .onChange(of: index) { _, i in if hits.indices.contains(i) { reader.scrollTo(hits[i].id) } }
                    }
                }
            }
            .frame(width: 520)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
            .shadow(color: .black.opacity(0.3), radius: 25, y: 8)
            .padding(.top, 30)
        }
        .task {
            await Task.yield()
            focused = true
        }
        .onDisappear { store.search("") }
    }

    @ViewBuilder private func label(_ hit: Hit) -> some View {
        switch hit {
        case .space(let room):
            SpaceAvatar(store: store, space: room)
            Text(store.title(of: room)).lineLimit(1)
        case .message(let message):
            let author = store.author(of: message)
            Avatar(author)
            VStack(alignment: .leading) {
                Text("\(author.displayName) · \(store.spaces.first { $0.id == message.roomId }?.title ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
                Text(message.quoteText).lineLimit(1)
            }
        case .meeting(let meeting):
            Image(systemName: "video").frame(width: 30)
            Text(meeting.title).lineLimit(1)
            Text(meeting.start, style: .date).foregroundStyle(.secondary)
        case .email(let email):
            Image(systemName: "bubble.left").frame(width: 30)
            Text("Message \(email)").lineLimit(1)
        }
    }

    private func select(_ hit: Hit) {
        close()
        switch hit {
        case .space(let space): Task { await store.selectSpace(space) }
        case .message(let message): Task { await store.reveal(message) }
        case .meeting(let meeting):
            panels.meetingTarget = meeting
            Task { await store.navigate(.meetings) }
        case .email(let email): panels.sheet = .space(.direct, email: email)
        }
    }

    private func refresh() {
        index = 0
        store.search(query, in: panels.searchRoom)
    }

    private func close() { panels.searching = false }
}
