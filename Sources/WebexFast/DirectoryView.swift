import SwiftUI
import WebexCore

struct DirectoryView: View {
    let store: AppStore
    @Environment(Panels.self) private var panels
    @State private var query = ""
    @State private var confirmingClear = false
    @State private var lookingUp = false
    @State private var results: [Person]?

    private var calling: Bool { store.section == .calling }
    private var canLookUp: Bool { !calling && store.mode == .live && store.connectionStatus != .offline }

    var body: some View {
        let rooms = calling ? [] : store.spaces.filter { $0.kind == .direct }
        let people = calling ? [] : contacts(excluding: rooms)
        let recents = calling ? store.recentCalls.filter { matches($0.title) } : []
        let matchingRooms = (calling ? store.spaces : rooms).filter { room in
            matches(room.title) || room.members.contains { $0.id != store.me.id && matches($0.email) }
        }
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(store.section.rawValue).font(.title.bold())
                Spacer()
                Button("New message", systemImage: "square.and.pencil") { panels.sheet = .space(.direct) }
            }
            HStack {
                TextField("Search by name or email", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: query) { results = nil }
                    .onSubmit(lookUp)
                if canLookUp {
                    if lookingUp { ProgressView().controlSize(.small) }
                    Button("Search Webex", action: lookUp).disabled(lookingUp || query.trimmed.isEmpty)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !recents.isEmpty {
                        HStack {
                            Text("Recents").font(.headline)
                            Spacer()
                            Button("Clear history…") { confirmingClear = true }.buttonStyle(.borderless)
                        }
                        ForEach(recents) { recentCall($0) }
                        Divider()
                    }
                    if !matchingRooms.isEmpty { Text(calling ? "Call a space" : "Direct messages").font(.headline) }
                    ForEach(matchingRooms) { room in
                        HStack(spacing: 12) {
                            SpaceAvatar(store: store, space: room)
                            Button(store.title(of: room)) { Task { await store.selectSpace(room) } }.buttonStyle(.plain)
                            Spacer()
                            IconButton("Message", "bubble.left") { Task { await store.selectSpace(room) } }
                            CallButtons(store: store, space: room)
                        }
                    }
                    if !people.isEmpty {
                        if !matchingRooms.isEmpty { Divider() }
                        Text(results == nil ? "People in your spaces" : "People").font(.headline)
                        ForEach(people) { person in
                            HStack(spacing: 12) {
                                Avatar(store.profile(person))
                                Text(person.displayName)
                                Text(person.email).foregroundStyle(.secondary).textSelection(.enabled)
                                Spacer()
                                IconButton("Message", "bubble.left") { panels.sheet = .space(.direct, email: person.email) }
                            }
                        }
                    }
                }
            }
            .overlay {
                if recents.isEmpty && matchingRooms.isEmpty && people.isEmpty {
                    ContentUnavailableView(
                        calling ? "No calls" : "No matching contacts",
                        systemImage: calling ? "phone" : "person.crop.circle.badge.questionmark",
                        description: canLookUp && results == nil ? Text("Press Return to search Webex.") : nil
                    )
                }
            }
        }
        .padding(24)
        .alert("Clear call history on this Mac?", isPresented: $confirmingClear) {
            Button("Clear", role: .destructive) { store.clearCallHistory() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func lookUp() {
        guard canLookUp, !lookingUp, !query.trimmed.isEmpty else { return }
        let term = query
        lookingUp = true
        Task {
            let people = await store.people(matching: term)
            if term == query { results = people }
            lookingUp = false
        }
    }

    private func recentCall(_ call: RecentCall) -> some View {
        let room = store.spaces.first { $0.id == call.spaceId }
        return HStack(spacing: 12) {
            if let room {
                SpaceAvatar(store: store, space: room)
            } else {
                Avatar(name: call.title)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(call.title).fontWeight(.medium)
                HStack(spacing: 5) {
                    Image(systemName: call.direction == .outgoing ? "arrow.up.right" : "arrow.down.left")
                    Text(call.direction.rawValue.capitalized)
                    if call.direction == .incoming || call.direction == .outgoing {
                        Text(Duration.seconds(call.duration).formatted(.time(pattern: .minuteSecond)))
                    }
                }
                .font(.caption).foregroundStyle([.declined, .missed].contains(call.direction) ? Color.red : .secondary)
            }
            Spacer()
            Text(call.date, format: .dateTime.month().day().hour().minute()).foregroundStyle(.secondary)
            if let meeting = store.meetings.first(where: { $0.id == call.meetingId && !$0.hasEnded(at: .now) }) {
                Button("Rejoin") { Task { await store.joinMeeting(meeting, video: true) } }
                    .disabled(!store.canStartCall)
            } else if let room {
                CallButtons(store: store, space: room)
            }
        }
    }

    private func matches(_ text: String) -> Bool {
        let term = query.trimmed
        return term.isEmpty || text.localizedStandardContains(term)
    }

    private func contacts(excluding rooms: [Space]) -> [Person] {
        var seen = Set(rooms.flatMap(\.members).map(\.id) + [store.me.id])
        let found = (results ?? []).filter { !$0.email.isEmpty && seen.insert($0.id).inserted }
        let local = store.spaces.flatMap(\.members).filter {
            !$0.email.isEmpty && !seen.contains($0.id) && (matches($0.displayName) || matches($0.email))
                && seen.insert($0.id).inserted
        }
        return (found + local).sorted { $0.displayName < $1.displayName }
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
