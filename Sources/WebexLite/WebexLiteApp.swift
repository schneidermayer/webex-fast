import AppKit
import SwiftUI
import WebexCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if !Bundle.main.bundlePath.hasSuffix(".app") { NSApp.setActivationPolicy(.regular) }
    }
}

@Observable @MainActor
final class Panels {
    enum Sheet: Identifiable, Hashable {
        case account, shortcuts, space(SpaceKind, email: String = "", teamId: String? = nil)
        case schedule, join
        var id: Self { self }
    }

    var sheet: Sheet?
    var searching = false
    var searchRoom: String?

    func search(in room: String? = nil) {
        searchRoom = room
        searching = true
    }
}

struct WebexLiteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = AppStore()
    @State private var panels = Panels()
    @AppStorage("appearance") private var appearance = "System"
    private let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1-0"

    var body: some Scene {
        Window("webex-lite", id: "main") {
            MainView(store: store, panels: panels)
                .environment(panels)
                .preferredColorScheme(appearance == "System" ? nil : appearance == "Dark" ? .dark : .light)
                .frame(minWidth: 900, minHeight: 600)
                .task { await store.bootstrap(forceDemo: CommandLine.arguments.contains("--demo")) }
        }
        .defaultSize(width: 1160, height: 740)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit webex-lite \(appVersion)") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { panels.sheet = .account }.keyboardShortcut(",")
            }
            CommandMenu("Navigate") {
                Button("Search") { panels.search() }.keyboardShortcut("k")
                Button("Search in Space") { panels.search(in: store.selectedSpaceId) }
                    .keyboardShortcut("f").disabled(store.selectedSpace == nil)
                Button("Back") { Task { await store.stepBack() } }.keyboardShortcut("[").disabled(!store.canGoBack)
                Button("Forward") { Task { await store.stepForward() } }.keyboardShortcut("]").disabled(!store.canGoForward)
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
                Button("Refresh") { Task { await store.syncAll(user: store.me) } }.keyboardShortcut("r")
                Button("Keyboard Shortcuts") { panels.sheet = .shortcuts }.keyboardShortcut("/")
            }
            CommandMenu("Call") {
                Button(store.activeCall?.isMuted == true ? "Unmute" : "Mute") { store.toggleMute() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(store.activeCall == nil || store.activeCall?.webLink != nil)
                Button(store.activeCall?.isVideoOn == true ? "Stop Video" : "Start Video") { store.toggleVideo() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(store.activeCall == nil || store.activeCall?.webLink != nil)
                Button("Leave Call") { Task { await store.endCall() } }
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
