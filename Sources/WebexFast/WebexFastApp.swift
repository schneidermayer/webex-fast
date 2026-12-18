import AppKit
import SwiftUI
import WebexCore

@Observable @MainActor
final class Panels {
    enum Sheet: Identifiable, Hashable {
        case account, shortcuts, explore, space(SpaceKind, email: String = "", teamId: String? = nil)
        case schedule(String?, editing: Meeting? = nil), join
        var id: Self { self }
    }

    var sheet: Sheet?
    var searching = false
    var searchRoom: String?
    var meetingTarget: Meeting?

    func search(in room: String? = nil) {
        searchRoom = room
        searching = true
    }
}

struct WebexFastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store: AppStore
    @State private var panels = Panels()
    @State private var media = CallMedia()
    @AppStorage("appearance") private var appearance = "System"
    private let version = appVersion()

    init() {
        do {
            store = try AppStore()
        } catch {
            NSAlert(error: error).runModal()
            exit(EXIT_FAILURE)
        }
    }

    var body: some Scene {
        Window("webex-fast", id: "main") {
            MainView(store: store, panels: panels)
                .environment(panels)
                .environment(media)
                .frame(minWidth: 900, minHeight: 600)
                // preferredColorScheme(nil) doesn't revert to System, and sheets and menus can ignore it.
                .onChange(of: appearance, initial: true) {
                    NSApp.appearance = appearance == "System" ? nil : NSAppearance(named: appearance == "Dark" ? .darkAqua : .aqua)
                }
                .task {
                    delegate.keepRunningAfterClose()
                    delegate.store = store
                    store.onUnread = delegate.notify
                    store.onRead = delegate.dismiss
                    store.onMissedCall = delegate.notifyMissed
                    store.sendsReceipts = UserDefaults.standard.bool(forKey: "readReceipts")
                    store.onRing = delegate.ringer.ring
                    let demo = CommandLine.arguments.contains("--demo")
                    await store.bootstrap(forceDemo: demo)
                    if !demo, store.mode == .demo, panels.sheet == nil { panels.sheet = .account }
                    delegate.openNotification()
                }
        }
        .defaultSize(width: 1160, height: 740)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit webex-fast \(version)") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { panels.sheet = .account }.keyboardShortcut(",")
            }
            CommandMenu("Navigate") {
                Button("Search") { panels.search() }.keyboardShortcut("k")
                Button("Search in Space") { panels.search(in: store.selectedSpaceId) }
                    .keyboardShortcut("f").disabled(store.selectedSpaceId == nil)
                Button("Back") { Task { await store.stepBack() } }.keyboardShortcut("[").disabled(!store.canGoBack)
                Button("Forward") { Task { await store.stepForward() } }.keyboardShortcut("]").disabled(!store.canGoForward)
                Group {
                    Button("Previous Conversation") { Task { await store.selectSpace(offset: -1) } }
                        .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                    Button("Next Conversation") { Task { await store.selectSpace(offset: 1) } }
                        .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                    Button("Next Unread Conversation") { Task { await store.selectNextUnread() } }
                        .keyboardShortcut("u", modifiers: [.command, .shift])
                }.disabled(store.spaces.isEmpty)
                Divider()
                ForEach(NavSection.allCases) { section in
                    Button(section.rawValue) { Task { await store.navigate(section) } }
                        .keyboardShortcut(section.shortcut)
                }
                Divider()
                Button("Group Spaces") {
                    Task {
                        await store.navigate(.messaging)
                        store.tab = .spaces
                    }
                }.keyboardShortcut("2")
                Button("New Message…") { panels.sheet = .space(.direct) }.keyboardShortcut("n")
                Button("Create Space…") { panels.sheet = .space(.group) }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Refresh") { Task { await store.syncAll() } }.keyboardShortcut("r")
                Button("Keyboard Shortcuts") { panels.sheet = .shortcuts }.keyboardShortcut("/")
            }
            CommandMenu("Call") {
                if let call = store.activeCall {
                    DeviceButtons(store: store, call: call, menu: true).environment(media)
                    if call.webLink == nil, !call.phase.isOver {
                        Divider()
                        DeviceMenu().environment(media)
                        Divider()
                    }
                    if call.canRaiseHand {
                        Button(call.isHandRaised ? "Lower Hand" : "Raise Hand") { store.toggleHandRaise() }
                            .keyboardShortcut("r", modifiers: [.command, .shift])
                    }
                }
                Button("Leave Call") { store.endCall() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(store.activeCall == nil)
            }
            if store.mode == .demo {
                CommandMenu("Demo") {
                    Button("Simulate Incoming Message") { Task { await store.triggerDemoIncomingMessage() } }
                        .keyboardShortcut("i", modifiers: [.command, .shift])
                    Button("Simulate Incoming Video Call") { Task { await store.triggerDemoIncomingCall() } }
                        .keyboardShortcut("c", modifiers: [.command, .shift])
                }
            }
        }
    }
}

extension NavSection {
    var shortcut: KeyEquivalent {
        switch self {
        case .messaging: "1"
        case .teams: "3"
        case .meetings: "4"
        case .calling: "5"
        case .contacts: "6"
        }
    }

    var icon: String {
        switch self {
        case .messaging: "bubble.left.fill"
        case .teams: "person.3.fill"
        case .meetings: "calendar"
        case .calling: "phone.fill"
        case .contacts: "person.crop.rectangle.stack.fill"
        }
    }
}
