import SwiftUI
import WebexCore

struct MainView: View {
    let store: AppStore
    @Bindable var panels: Panels
    @Environment(\.colorScheme) private var scheme
    @State private var narrow = false

    private var dark: Bool { scheme == .dark }

    var body: some View {
        VStack(spacing: 0) {
            Header(store: store)
            HStack(spacing: 6) {
                Sidebar(store: store, narrow: narrow)
                if store.section == .messaging || store.section == .teams {
                    SpacesView(store: store)
                        .frame(width: narrow ? 255 : 296)
                        .background(panelBackground, in: RoundedRectangle(cornerRadius: 12))
                }
                Detail(store: store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(panelBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .padding([.bottom, .trailing], 8)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 1050 } action: { narrow = $0 }
        .background(LinearGradient(
            colors: dark ? [Color(white: 0.105), Color(white: 0.055)] : [Color(white: 0.94), Color(white: 0.97)],
            startPoint: .top, endPoint: .bottom
        ))
        .ignoresSafeArea(.container, edges: .top)
        .disabled(panels.searching)
        .overlay(alignment: .top) {
            if panels.searching { SearchPanel(store: store, panels: panels) }
        }
        .sheet(item: $panels.sheet) { sheet in
            Group {
                switch sheet {
                case .account: AccountSheet(store: store)
                case .shortcuts: ShortcutsSheet()
                case .explore: PublicSpacesSheet(store: store)
                case .space(let kind, let email, let teamId):
                    NewSpaceSheet(store: store, kind: kind, email: email, teamId: teamId)
                case .schedule(let roomId, let editing): NewMeetingSheet(store: store, roomId: roomId, editing: editing)
                case .join: JoinMeetingSheet(store: store)
                }
            }
            .onAppear {
                // An earlier, unrelated failure would show in the sheet. Settings keeps it: it often opens because of it.
                if sheet != .account { store.errorBanner = nil }
            }
        }
    }

    private var panelBackground: LinearGradient {
        LinearGradient(colors: dark ? [Color(white: 0.146), Color(white: 0.093)] : [.white, Color(white: 0.995)],
                       startPoint: .top, endPoint: .bottom)
    }
}

private struct Header: View {
    let store: AppStore
    @Environment(Panels.self) private var panels
    @State private var fullScreen = false

    var body: some View {
        HStack(spacing: 8) {
            AvailabilityButton(store: store)
            Spacer(minLength: 4)
            IconButton("Back (⌘[)", "chevron.left", size: 25) { Task { await store.stepBack() } }
                .disabled(!store.canGoBack)
            IconButton("Forward (⌘])", "chevron.right", size: 25) { Task { await store.stepForward() } }
                .disabled(!store.canGoForward)
            Button { panels.search() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text("Search, meet, and call")
                    Spacer()
                    Text("⌘K").font(.caption)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .frame(minWidth: 235, maxWidth: 390, minHeight: 29)
                .background(.primary.opacity(0.1), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            CreateMenu()
            Spacer(minLength: 4)
            Button { panels.sheet = .account } label: {
                HStack(spacing: 6) {
                    Circle().fill([.connected, .polling].contains(store.connectionStatus) ? Color.webexGreen : .orange)
                        .frame(width: 7, height: 7)
                    Text(store.connectionStatus.rawValue).font(.callout).lineLimit(1)
                }
                .padding(.horizontal, 12).frame(height: 27)
                .overlay(Capsule().stroke(.primary.opacity(0.28)))
            }
            .buttonStyle(.plain)
            IconButton("Refresh (⌘R)", "arrow.clockwise") { Task { await store.syncAll() } }
        }
        .padding(.leading, fullScreen ? 14 : 86) // Room for the traffic lights, which full screen hides.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in fullScreen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in fullScreen = false }
        .padding(.trailing, 14)
        .frame(height: 50)
    }
}

private struct Sidebar: View {
    let store: AppStore
    let narrow: Bool
    @Environment(Panels.self) private var panels
    @AppStorage("compactSidebar") private var compact = false

    var body: some View {
        let collapsed = narrow || compact
        return VStack(spacing: 3) {
            ForEach(NavSection.allCases) { section in
                if section == .teams { Divider().padding(.vertical, 6) }
                navButton(section.rawValue, icon: section.icon, collapsed: collapsed, active: store.section == section,
                          count: section == .messaging ? store.unreadCount : 0) {
                    Task { await store.navigate(section) }
                }
            }
            Spacer()
            navButton("Settings", icon: "gearshape.fill", collapsed: collapsed) { panels.sheet = .account }
            navButton("Help", icon: "questionmark.circle.fill", collapsed: collapsed) { panels.sheet = .shortcuts }
            if !narrow {
                navButton(compact ? "Expand" : "Collapse", icon: compact ? "sidebar.right" : "sidebar.left", collapsed: compact) {
                    compact.toggle()
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(width: collapsed ? 58 : 176)
        .onChange(of: store.unreadCount, initial: true) { _, count in
            NSApp.dockTile.badgeLabel = count == 0 ? nil : String(count)
        }
    }

    private func navButton(_ title: String, icon: String, collapsed: Bool, active: Bool = false,
                           count: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon).font(.system(size: 16)).frame(width: 20)
                if !collapsed {
                    Text(title).fontWeight(active ? .semibold : .regular)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 37)
            .foregroundStyle(active ? .primary : .secondary)
            .background(.primary.opacity(active ? 0.15 : 0), in: Capsule())
            .overlay(alignment: collapsed ? .topTrailing : .trailing) {
                if count > 0 {
                    Text(count > 99 ? "99+" : String(count)).font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                        .background(Color.webexBlue, in: Capsule())
                        .padding(.trailing, collapsed ? 0 : 7)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(count > 0 ? "\(count) unread" : "")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct Detail: View {
    let store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            if let error = store.errorBanner {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).lineLimit(3).textSelection(.enabled)
                    Spacer()
                    IconButton("Dismiss", "xmark", size: 22) { store.errorBanner = nil }
                }
                .padding(9)
                .background(.orange.opacity(0.12))
            }
            if let incoming = store.incomingCall ?? store.waitingCall {
                let answer = store.incomingCall == nil ? "End call and answer" : "Answer"
                HStack {
                    CallAvatar(store: store, call: incoming)
                    Text(incoming.ringingText).fontWeight(.semibold)
                    Spacer()
                    Button("Decline", role: .destructive) { store.declineIncomingCall() }
                    IconButton("\(answer) with audio", "phone.fill", tint: .webexGreen) { store.acceptIncomingCall(video: false) }
                    IconButton("\(answer) with video", "video.fill", tint: .webexGreen) { store.acceptIncomingCall(video: true) }
                }
                .padding(12)
                .background(Color.webexGreen.opacity(0.14))
            }
            if let call = store.activeCall, store.isCallMinimized {
                CallMiniBar(store: store, call: call)
            }
            ZStack {
                if store.activeCall == nil || store.isCallMinimized { content }
                if let call = store.activeCall {
                    CallStageView(store: store, call: call)
                        .id(call.id)
                        .opacity(store.isCallMinimized ? 0 : 1)
                        .allowsHitTesting(!store.isCallMinimized)
                        .accessibilityHidden(store.isCallMinimized)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var content: some View {
        switch store.section {
        case .meetings: MeetingsView(store: store)
        case .contacts, .calling: DirectoryView(store: store)
        case .messaging, .teams:
            if let space = store.selectedSpace, store.section == .messaging || space.kind == .channel {
                ChatView(store: store, space: space)
            } else {
                ContentUnavailableView(store.section == .teams ? "Select a team space" : "Select a conversation",
                                       systemImage: store.section.icon)
            }
        }
    }
}

struct CreateMenu: View {
    @Environment(Panels.self) private var panels
    var includeMeetings = true

    var body: some View {
        Menu {
            Button("Send a direct message", systemImage: "bubble.left") { panels.sheet = .space(.direct) }
            Button("Create a space", systemImage: "person.2") { panels.sheet = .space(.group) }
            Button("Create a team space", systemImage: "person.3") { panels.sheet = .space(.channel) }
            Button("Explore public spaces", systemImage: "globe") { panels.sheet = .explore }
            if includeMeetings {
                Divider()
                Button("Schedule a meeting", systemImage: "calendar.badge.plus") { panels.sheet = .schedule(nil) }
                Button("Join a meeting", systemImage: "video") { panels.sheet = .join }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 13, weight: .medium))
                .frame(width: 25, height: 25)
                .overlay(Circle().stroke(.primary.opacity(0.35)))
        }
        .iconMenu()
        .help("Add")
        .accessibilityLabel("Add")
    }
}
