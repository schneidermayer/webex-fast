import SwiftUI
import WebexCore

struct MainView: View {
    @Bindable var store: AppStore
    @Binding var showQuickSwitcher: Bool
    @Binding var showNewSpace: Bool
    @Binding var showAccount: Bool
    @State private var sidebarFilter = ""

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                navRail
                Divider()
                if store.section != .meetings {
                    sidebar
                    Divider()
                }
                detailStage
            }

            if showQuickSwitcher {
                QuickSwitcherOverlay(store: store, isPresented: $showQuickSwitcher)
            }
        }
        .sheet(isPresented: $showAccount) { AccountSheet(store: store) }
        .sheet(isPresented: $showNewSpace) { NewSpaceSheet(store: store) }
    }

    // MARK: - Navigation Rail

    private var navRail: some View {
        VStack(spacing: 12) {
            ForEach(NavSection.allCases) { sec in
                Button { store.section = sec } label: {
                    VStack(spacing: 3) {
                        Image(systemName: icon(for: sec))
                            .font(.system(size: 16, weight: .medium))
                        Text(sec.rawValue)
                            .font(.system(size: 10))
                    }
                    .frame(width: 56, height: 46)
                    .background(store.section == sec ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(store.section == sec ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .topTrailing) {
                    let count = unreadCount(for: sec)
                    if count > 0 {
                        Text("\(count)")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.red, in: Capsule())
                            .foregroundStyle(.white)
                            .offset(x: -4, y: 2)
                    }
                }
            }

            Spacer()

            Button { showQuickSwitcher = true } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .help("Quick Switcher (⌘K)")

            Button { showAccount = true } label: {
                VStack(spacing: 3) {
                    Circle()
                        .fill(store.mode == .live ? Color.green : Color.orange)
                        .frame(width: 9, height: 9)
                    Text(store.me.initials)
                        .font(.system(size: 11, weight: .semibold))
                }
                .frame(width: 44, height: 40)
            }
            .buttonStyle(.plain)
            .help("\(store.me.displayName) · \(store.connectionStatus)")
        }
        .padding(.vertical, 12)
        .frame(width: 68)
        .background(.background.secondary)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text(store.section.rawValue)
                    .font(.headline)
                Spacer()
                Button { showNewSpace = true } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("New \(store.section.rawValue) (⌘N)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            TextField("Filter…", text: $sidebarFilter)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)

            List(selection: Binding(
                get: { store.selectedSpaceId },
                set: { id in
                    if let id, let sp = store.spaces.first(where: { $0.id == id }) {
                        Task { await store.selectSpace(sp) }
                    }
                }
            )) {
                if store.section == .channels {
                    ForEach(store.teams) { team in
                        let channels = filteredSpaces(for: .channels).filter { $0.teamId == team.id }
                        if !channels.isEmpty {
                            Section(team.name) {
                                ForEach(channels) { spaceRow($0) }
                            }
                        }
                    }
                    let ungrouped = filteredSpaces(for: .channels).filter { $0.teamId == nil }
                    if !ungrouped.isEmpty {
                        Section("Other Channels") {
                            ForEach(ungrouped) { spaceRow($0) }
                        }
                    }
                } else {
                    ForEach(filteredSpaces(for: store.section)) { spaceRow($0) }
                }
            }
            .listStyle(.sidebar)
        }
        .frame(width: 240)
    }

    private func spaceRow(_ space: Space) -> some View {
        HStack(spacing: 8) {
            Image(systemName: space.kind == .direct ? "person.circle.fill" : (space.kind == .group ? "person.2.fill" : "number"))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(space.title)
                .lineLimit(1)
                .fontWeight(space.unreadCount > 0 ? .semibold : .regular)
            Spacer()
            if space.unreadCount > 0 {
                Text("\(space.unreadCount)")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())
                    .foregroundStyle(.white)
            }
        }
        .tag(space.id)
    }

    // MARK: - Detail Stage

    private var detailStage: some View {
        VStack(spacing: 0) {
            if let error = store.errorBanner {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(error).lineLimit(2)
                    Spacer()
                    Button("Dismiss") { store.errorBanner = nil }.buttonStyle(.borderless)
                }
                .font(.caption)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.red.opacity(0.15))
            }

            if let incoming = store.incomingCall {
                incomingCallBanner(incoming)
            }

            if let call = store.activeCall {
                if store.isCallMinimized {
                    CallMiniBar(store: store, call: call)
                    Divider()
                    mainContent
                } else {
                    CallStageView(store: store, call: call)
                }
            } else {
                mainContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var mainContent: some View {
        if store.section == .meetings {
            MeetingsView(store: store)
        } else if let space = store.selectedSpace {
            ChatView(store: store, space: space)
        } else {
            ContentUnavailableView("Select a conversation", systemImage: "bubble.left.and.bubble.right")
        }
    }

    private func incomingCallBanner(_ call: CallSession) -> some View {
        HStack(spacing: 12) {
            Image(systemName: call.isVideoOn ? "video.fill" : "phone.fill")
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 1) {
                Text("Incoming \(call.isVideoOn ? "Video" : "Audio") Call")
                    .font(.caption.bold())
                Text(call.title).font(.subheadline)
            }
            Spacer()
            Button("Decline", role: .destructive) { store.declineIncomingCall() }
            Button("Audio") { store.acceptIncomingCall(video: false) }
            Button("Video") { store.acceptIncomingCall(video: true) }
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.green.opacity(0.14))
    }

    // MARK: - Helpers

    private func icon(for sec: NavSection) -> String {
        switch sec {
        case .chats: "bubble.left.fill"
        case .groups: "person.2.fill"
        case .channels: "number.square.fill"
        case .meetings: "video.fill"
        }
    }

    private func unreadCount(for sec: NavSection) -> Int {
        store.spaces(for: sec).reduce(0) { $0 + $1.unreadCount }
    }

    private func filteredSpaces(for sec: NavSection) -> [Space] {
        let list = store.spaces(for: sec)
        let q = sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return list }
        return list.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }
}

// MARK: - Quick Switcher (⌘K)

private struct QuickSwitcherOverlay: View {
    let store: AppStore
    @Binding var isPresented: Bool
    @State private var query = ""
    @FocusState private var focused: Bool

    private var matchingSpaces: [Space] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? store.spaces : store.spaces.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }

            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Jump to chat, group, or channel…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused($focused)
                        .onSubmit {
                            if let first = matchingSpaces.first {
                                Task { await store.selectSpace(first) }
                                isPresented = false
                            }
                        }
                    Button("Esc") { isPresented = false }
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.escape, modifiers: [])
                }
                .padding(12)

                Divider()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(matchingSpaces.prefix(12)) { sp in
                            Button {
                                Task { await store.selectSpace(sp) }
                                isPresented = false
                            } label: {
                                HStack {
                                    Text(sp.title)
                                    Spacer()
                                    Text(sp.kind.rawValue).font(.caption).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
            .frame(width: 460)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .shadow(radius: 18)
        }
        .onAppear { focused = true }
    }
}

// MARK: - Account Sheet

private struct AccountSheet: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Account & Connection").font(.headline)
            Text("Current: \(store.me.displayName) (\(store.connectionStatus))")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Divider()

            Text("Connect Cisco Webex").font(.subheadline.bold())
            SecureField("Paste Webex Personal Access Token or OAuth Bearer token", text: $token)
                .textFieldStyle(.roundedBorder)
            Text("Stored in macOS Keychain. You can grab a personal token at developer.webex.com.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                if store.mode == .live {
                    Button("Sign Out to Demo", role: .destructive) {
                        Task {
                            await store.signOut()
                            dismiss()
                        }
                    }
                }
                Spacer()
                Button("Close") { dismiss() }
                Button("Connect") {
                    Task {
                        await store.connectLive(token: token)
                        if store.mode == .live { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

// MARK: - New Space / Team / Channel Sheet

private struct NewSpaceSheet: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var kind: SpaceKind = .group
    @State private var title = ""
    @State private var inviteEmail = ""
    @State private var selectedTeamId = ""
    @State private var newTeamName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Space or Channel").font(.headline)

            Picker("Type", selection: $kind) {
                Text("1:1 Chat").tag(SpaceKind.direct)
                Text("Group Chat").tag(SpaceKind.group)
                Text("Channel").tag(SpaceKind.channel)
            }
            .pickerStyle(.segmented)

            if kind != .direct {
                TextField(kind == .channel ? "Channel name (e.g. backend)" : "Group title", text: $title)
                    .textFieldStyle(.roundedBorder)
            }

            if kind == .channel {
                Picker("Team", selection: $selectedTeamId) {
                    ForEach(store.teams) { team in
                        Text(team.name).tag(team.id)
                    }
                }
                HStack {
                    TextField("Or new team name…", text: $newTeamName)
                        .textFieldStyle(.roundedBorder)
                    Button("Add Team") {
                        Task {
                            await store.createTeam(name: newTeamName)
                            if let last = store.teams.last { selectedTeamId = last.id }
                            newTeamName = ""
                        }
                    }
                    .disabled(newTeamName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if kind != .channel {
                TextField(kind == .direct ? "Recipient email" : "Invite email (optional)", text: $inviteEmail)
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create") {
                    Task {
                        let tid = kind == .channel ? (selectedTeamId.isEmpty ? store.teams.first?.id : selectedTeamId) : nil
                        await store.createSpace(title: title, kind: kind, teamId: tid, inviteEmail: inviteEmail)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(kind == .direct ? inviteEmail.isEmpty : title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { selectedTeamId = store.teams.first?.id ?? "" }
    }
}
