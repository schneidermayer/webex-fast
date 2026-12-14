import SwiftUI
import WebexCore

struct DirectoryView: View {
    let store: AppStore
    @Environment(Panels.self) private var panels
    @State private var query = ""
    @State private var confirmingClear = false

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
                    if calling && !store.recentCalls.isEmpty {
                        HStack {
                            Text("Recents").font(.headline)
                            Spacer()
                            Button("Clear history…") { confirmingClear = true }.buttonStyle(.borderless)
                        }
                        ForEach(store.recentCalls.filter { matches($0.title) }) { recent in
                            recentCall(recent)
                        }
                        Divider()
                    }
                    Text(calling ? "Call a space" : "Direct messages").font(.headline)
                    ForEach((calling ? store.spaces : rooms).filter { room in
                        matches(room.title) || room.members.contains { $0.id != store.me.id && matches($0.email) }
                    }) { room in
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
        .alert("Clear call history on this Mac?", isPresented: $confirmingClear) {
            Button("Clear", role: .destructive) { store.clearCallHistory() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func recentCall(_ call: RecentCall) -> some View {
        HStack(spacing: 12) {
            Avatar(name: call.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(call.title).fontWeight(.medium)
                HStack(spacing: 5) {
                    Image(systemName: call.direction == .outgoing ? "arrow.up.right" : "arrow.down.left")
                    Text(call.direction.rawValue.capitalized)
                    if call.direction != .declined {
                        Text(Duration.seconds(call.duration).formatted(.time(pattern: .minuteSecond)))
                    }
                }
                .font(.caption).foregroundStyle(call.direction == .declined ? Color.red : .secondary)
            }
            Spacer()
            Text(call.date, format: .dateTime.month().day().hour().minute()).foregroundStyle(.secondary)
            if let meeting = store.meetings.first(where: { $0.id == call.meetingId && $0.end > .now }) {
                Button("Rejoin") { Task { await store.joinMeeting(meeting, video: true) } }
                    .disabled(!store.canStartCall)
            } else if let room = store.spaces.first(where: { $0.id == call.spaceId }) {
                CallButtons(store: store, space: room)
            }
        }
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
        }.disabled(!store.canStartCall)
    }
}
