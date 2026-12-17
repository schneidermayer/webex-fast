import SwiftUI
import WebexCore

struct ChatView: View {
    private enum Activity: String, CaseIterable {
        case messages = "Messages"
        case people = "People"
        case content = "Content"
        case meetings = "Meetings"
    }

    let store: AppStore
    let space: Space
    @Environment(Panels.self) private var panels
    @State private var activity = Activity.messages
    @State private var showPins = false
    @State private var renaming = false
    @State private var name = ""
    @State private var makingPrivate = false
    @State private var height: CGFloat = 600

    private var favorite: Bool { store.favorites.contains(space.id) }
    private var muted: Bool { store.muted.contains(space.id) }
    private var subtitle: String {
        if space.kind == .direct {
            guard let peer = store.peer(of: space) else { return "Direct message" }
            return peer.status == .unknown ? peer.email : peer.status.label
        }
        let team = store.teams.first { $0.id == space.teamId }?.name
        if let description = space.publicDescription { return description.isEmpty ? "Public space" : description }
        let people = space.members.isEmpty ? "Space" : space.members.count == 1 ? "1 member" : "\(space.members.count) members"
        return [team, people].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            tabs
            Divider()
            switch activity {
            case .messages:
                Timeline(store: store, space: space).id(space.id)
                if space.canPost(as: store.me) {
                    Composer(store: store, space: space, maxHeight: height * 0.4)
                } else {
                    Label(space.isReadOnly ? "This space is read-only" : "Only moderators can post announcements",
                          systemImage: space.isReadOnly ? "lock" : "megaphone")
                        .foregroundStyle(.secondary).padding()
                }
            case .people:
                PeopleView(store: store, space: space)
            case .content:
                ContentView(store: store, roomId: space.id)
            case .meetings:
                MeetingsView(store: store, space: space)
            }
        }
        .background {
            GeometryReader { area in
                Color.clear.onChange(of: area.size.height, initial: true) { height = $1 }
            }
        }
        .onChange(of: space.id) {
            activity = .messages
            showPins = false
            renaming = false
            makingPrivate = false
        }
        .onChange(of: store.revealMessageId) { _, id in if id != nil { activity = .messages } }
        .task(id: space.isAnnouncementOnly ? space.id : nil) {
            if space.isAnnouncementOnly { await store.loadMembers(of: space.id) }
        }
        .alert("Rename space", isPresented: $renaming) {
            TextField("Space name", text: $name)
            Button("Rename") { Task { await store.updateSpace(space, title: name) } }
                .disabled(name.trimmed.isEmpty || name.trimmed == space.title)
            Button("Cancel", role: .cancel) {}
        }
        .alert("Make this space private?", isPresented: $makingPrivate) {
            Button("Make private", role: .destructive) {
                Task { await store.updateSpace(space, title: space.title, makePrivate: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Only members can find it. You can’t make it public again.") }
    }

    private var header: some View {
        HStack(spacing: 6) {
            SpaceAvatar(store: store, space: space, size: 36).padding(.trailing, 5)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(store.title(of: space)).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                    if space.isPublic { Image(systemName: "globe").foregroundStyle(.secondary).help("Public space") }
                    if space.isLocked { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
                    Button { store.favorite(space.id) } label: {
                        Image(systemName: favorite ? "star.fill" : "star")
                            .foregroundStyle(favorite ? Color.orange : .secondary).frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(favorite ? "Remove from Favorites" : "Add to Favorites")
                }
                Text(subtitle).foregroundStyle(.secondary).font(.callout).lineLimit(1)
            }
            Spacer(minLength: 0)
            IconButton("Schedule a meeting", "calendar.badge.plus") { panels.sheet = .schedule(space.id) }
            CallButtons(store: store, space: space)
        }
        .padding(.horizontal, 17)
        .padding(.top, 13)
    }

    private var tabs: some View {
        HStack(spacing: 1) {
            ForEach(Activity.allCases, id: \.self) { tab in
                let title = tab == .people && space.kind == .direct ? "Profile" : tab.rawValue
                Button(title) { activity = tab }.buttonStyle(PillStyle(selected: tab == activity))
            }
            Spacer(minLength: 0)
            IconButton("Pinned messages", "pin") { showPins = true }
                .popover(isPresented: $showPins) { pins }
            IconButton("Search in space (⌘F)", "magnifyingglass") { panels.search(in: space.id) }
            Menu {
                Button(muted ? "Unmute" : "Mute", systemImage: muted ? "bell" : "bell.slash") { store.mute(space.id) }
                Button("Mark as Unread") { store.markRead(space.id, unread: true) }
                if space.kind != .direct && (!space.isLocked || space.isModerator(store.me)) {
                    Button("Rename space…") { name = space.title; renaming = true }
                    if space.isPublic {
                        Button("Make private…") { makingPrivate = true }
                    }
                }
                Button("Copy space name") { copyToClipboard(space.title) }
                Button("Refresh messages") { Task { await store.loadMessages(for: space.id) } }
            } label: {
                Image(systemName: "gearshape").font(.system(size: 15)).frame(width: 25)
            }
            .iconMenu().help("Space settings")
        }
        .padding(.horizontal, 15)
        .padding(.top, 9)
        .padding(.bottom, 7)
    }

    private var pins: some View {
        let messages = store.pins(in: space.id)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Pinned for me").font(.headline)
            if messages.isEmpty {
                Text("No pinned messages").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    ForEach(messages) { message in
                        HStack {
                            Button {
                                showPins = false
                                Task { await store.reveal(message) }
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(store.author(of: message).displayName).font(.callout).foregroundStyle(.secondary)
                                    Text(message.quoteText).lineLimit(2)
                                }
                            }.buttonStyle(.plain)
                            Spacer()
                            IconButton("Unpin", "pin.slash") { store.pin(message); showPins = false }
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
        }
        .padding(16).frame(width: 320)
    }
}
