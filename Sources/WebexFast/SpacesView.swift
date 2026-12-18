import SwiftUI
import WebexCore

struct SpacesView: View {
    @Bindable var store: AppStore
    @Environment(Panels.self) private var panels
    @State private var showFavorites = true
    @State private var collapsedTeams = Set<String>()

    private var teams: Bool { store.section == .teams }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(store.section.rawValue).font(.system(size: 18, weight: .semibold))
                Spacer()
                if !teams {
                    Menu {
                        Picker("Filter", selection: $store.filter) {
                            ForEach(SpaceFilter.allCases, id: \.self) { Text($0.rawValue) }
                        }.labelsHidden()
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 15))
                            .foregroundStyle(store.filter == .all ? Color.primary : .webexBlue)
                    }
                    .iconMenu()
                    .help("Filter spaces")
                    .accessibilityLabel("Filter spaces")
                }
                CreateMenu(includeMeetings: false)
            }
            .padding(.horizontal, 16)
            .padding(.top, 13)
            if !teams {
                HStack(spacing: 2) {
                    ForEach(SpaceTab.allCases, id: \.self) { tab in
                        Button(tab.rawValue) { store.tab = tab }
                            .buttonStyle(PillStyle(selected: store.tab == tab))
                    }
                    Spacer(minLength: 0)
                }
                .font(.callout)
                .padding(.horizontal, 6)
                .padding(.top, 5)
                if store.tab == .publicSpaces {
                    Button("Explore public spaces", systemImage: "globe") { panels.sheet = .explore }
                        .buttonStyle(PillStyle(bordered: true)).padding(.top, 9)
                }
                if store.filter != .all {
                    HStack {
                        Text(store.filter.rawValue).font(.callout.weight(.medium))
                        Spacer()
                        IconButton("Clear filter", "xmark", size: 20) { store.filter = .all }
                    }
                    .padding(.horizontal, 19).padding(.top, 8)
                }
                TimelineView(.everyMinute) { context in
                    if let meeting = store.meetings.first(where: { $0.showQuickJoin(at: context.date) }) {
                        quickJoin(meeting)
                    }
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if teams { teamList } else { spaceList }
                    }
                    .padding(.horizontal, 9)
                    .padding(.bottom, 10)
                }
                .onChange(of: store.selectedSpaceId, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            .padding(.top, 12)
        }
    }

    private func quickJoin(_ meeting: Meeting) -> some View {
        HStack {
            Image(systemName: "calendar").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title).font(.callout.weight(.medium)).lineLimit(1)
                Text(meeting.start, style: .time).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button("Join") { Task { await store.joinMeeting(meeting, video: true) } }
                .buttonStyle(.borderedProminent).tint(.webexGreen).buttonBorderShape(.capsule)
                .disabled(!store.canStartCall)
        }
        .padding(.horizontal, 16).padding(.top, 12)
    }

    @ViewBuilder private var spaceList: some View {
        let spaces = store.matchingSpaces
        let favorites = spaces.filter { store.favorites.contains($0.id) }
        if store.spaces.isEmpty && store.connectionStatus == .connecting {
            ProgressView().frame(maxWidth: .infinity).padding()
        } else if spaces.isEmpty {
            Text("No matching spaces").foregroundStyle(.secondary).padding(10)
        } else if favorites.isEmpty || store.filter != .all {
            ForEach(spaces) { row($0) }
        } else {
            Button { showFavorites.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: showFavorites ? "chevron.down" : "chevron.right").font(.caption)
                    Text("Favorites")
                    Image(systemName: "star.fill").foregroundStyle(.orange).font(.caption)
                }
                .padding(8)
            }.buttonStyle(.plain)
            if showFavorites { ForEach(favorites) { row($0) } }
            Divider().padding(8)
            ForEach(spaces.filter { !store.favorites.contains($0.id) }) { row($0) }
        }
    }

    @ViewBuilder private var teamList: some View {
        let channels = store.spaces.filter { $0.kind == .channel }
        let byTeam = Dictionary(grouping: channels, by: \.teamId)
        ForEach(store.teams) { team in
            let closed = collapsedTeams.contains(team.id)
            HStack {
                Button { collapsedTeams.toggle(team.id) } label: {
                    HStack {
                        Image(systemName: closed ? "chevron.right" : "chevron.down").font(.caption)
                        Text(team.name).fontWeight(.semibold).lineLimit(1)
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                IconButton("Add team space", "plus", size: 22) {
                    panels.sheet = .space(.channel, teamId: team.id)
                }
            }.padding(.horizontal, 9).padding(.vertical, 4)
            if !closed { ForEach(byTeam[team.id] ?? []) { row($0) } }
        }
        let known = Set(store.teams.map(\.id))
        ForEach(channels.filter { !known.contains($0.teamId ?? "") }) { row($0) }
        if store.teams.isEmpty && channels.isEmpty {
            Button("Create a team") { panels.sheet = .space(.channel) }.padding()
        }
    }

    private func row(_ space: Space) -> some View {
        SpaceRow(store: store, space: space, teams: teams)
    }
}

private struct SpaceRow: View {
    let store: AppStore
    let space: Space
    let teams: Bool

    var body: some View {
        let muted = store.muted.contains(space.id)
        let unread = space.unreadCount > 0
        let favorite = store.favorites.contains(space.id)
        let selected = store.selectedSpaceId == space.id
        Button {
            Task { await store.selectSpace(space, inTeams: teams) }
        } label: {
            HStack(spacing: 10) {
                SpaceAvatar(store: store, space: space)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.title(of: space)).lineLimit(1).font(.system(size: 14, weight: unread ? .bold : .regular))
                    SpaceSubtitle(store: store, space: space, teams: teams)
                }
                Spacer(minLength: 2)
                if muted { Image(systemName: "bell.slash").foregroundStyle(.secondary).font(.caption) }
                if unread { Circle().fill(muted ? Color.gray : .webexBlue).frame(width: 10, height: 10) }
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
            .background(.primary.opacity(selected ? 0.11 : 0), in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(unread ? "\(space.unreadCount) unread" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(favorite ? "Remove from Favorites" : "Add to Favorites") { store.favorite(space.id) }
            Button(unread ? "Mark as Read" : "Mark as Unread") { store.markRead(space.id, unread: !unread) }
            Button(muted ? "Unmute" : "Mute") { store.mute(space.id) }
        }
    }
}

/// Apart from the row, because the draft changes with every keystroke.
private struct SpaceSubtitle: View {
    let store: AppStore
    let space: Space
    let teams: Bool

    var body: some View {
        Group {
            if let draft = store.drafts[space.id], !draft.trimmed.isEmpty {
                Text("Draft · \(draft)").foregroundStyle(.orange).lineLimit(1)
            } else if !teams, let team = store.teams.first(where: { $0.id == space.teamId }) {
                Text(team.name).lineLimit(1)
            } else if space.isPublic {
                Label("Public", systemImage: "globe")
            } else if let status = store.peer(of: space)?.status, status != .unknown {
                Text(status.label)
            }
        }
        .foregroundStyle(.secondary).font(.callout)
    }
}
