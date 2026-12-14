import SwiftUI
import WebexCore

struct DirectoryView: View {
    let store: AppStore
    @Environment(Panels.self) private var panels
    @State private var query = ""

    private var calling: Bool { store.section == .calling }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(store.section.rawValue).font(.title.bold())
                Spacer()
                Button("New message", systemImage: "square.and.pencil") { panels.sheet = .space(.direct) }
            }
            TextField("Search by name or email", text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    let rooms = store.spaces.filter { $0.kind == .direct }
                    let people = contacts(excluding: rooms)
                    Text(calling ? "Call a space" : "Direct messages").font(.headline)
                    ForEach((calling ? store.spaces : rooms).filter { matches($0.title) }) { room in
                        HStack(spacing: 12) {
                            Avatar(name: room.title)
                            Button(room.title) { Task { await store.selectSpace(room) } }.buttonStyle(.plain)
                            Spacer()
                            IconButton("Message", "bubble.left") { Task { await store.selectSpace(room) } }
                            CallButtons(store: store, space: room)
                        }
                    }
                    if !calling && !people.isEmpty {
                        Divider()
                        Text("People in your spaces").font(.headline)
                        ForEach(people) { person in
                            HStack(spacing: 12) {
                                Avatar(name: person.displayName, status: person.status)
                                Text(person.displayName)
                                Text(person.email).foregroundStyle(.secondary)
                                Spacer()
                                IconButton("Message", "bubble.left") { panels.sheet = .space(.direct, email: person.email) }
                            }
                        }
                    }
                }
            }
        }
        .padding(24)
    }

    private func matches(_ text: String) -> Bool {
        query.trimmed.isEmpty || text.localizedStandardContains(query.trimmed)
    }

    private func contacts(excluding rooms: [Space]) -> [Person] {
        var seen = Set(rooms.flatMap(\.members).map(\.id) + [store.me.id])
        return store.spaces.flatMap(\.members).filter {
            !$0.email.isEmpty && seen.insert($0.id).inserted && (matches($0.displayName) || matches($0.email))
        }.sorted { $0.displayName < $1.displayName }
    }
}

struct CallButtons: View {
    let store: AppStore
    let space: Space

    var body: some View {
        HStack(spacing: 6) {
            IconButton("Audio call", "phone", tint: .webexGreen) {
                Task { await store.startCall(in: space, video: false) }
            }
            IconButton("Video call", "video", tint: .webexGreen) {
                Task { await store.startCall(in: space, video: true) }
            }
        }.disabled(store.activeCall != nil)
    }
}
