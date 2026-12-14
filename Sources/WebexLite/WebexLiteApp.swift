import AppKit
import SwiftUI
import WebexCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if !Bundle.main.bundlePath.hasSuffix(".app") {
            NSApp.setActivationPolicy(.regular)
        }
    }
}

struct WebexLiteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = AppStore()
    @State private var showQuickSwitcher = false
    @State private var showNewSpace = false
    @State private var showAccount = false

    private let forceDemo = CommandLine.arguments.contains("--demo")
    private let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1-0"

    var body: some Scene {
        WindowGroup("webex-lite") {
            MainView(
                store: store,
                showQuickSwitcher: $showQuickSwitcher,
                showNewSpace: $showNewSpace,
                showAccount: $showAccount
            )
            .frame(minWidth: 900, minHeight: 600)
            .task { await store.bootstrap(forceDemo: forceDemo) }
        }
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit webex-lite \(appVersion)") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }

            CommandMenu("Navigate") {
                Button("Quick Switcher") { showQuickSwitcher.toggle() }
                    .keyboardShortcut("k", modifiers: .command)
                Divider()
                Button("Chats") { store.section = .chats }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Groups") { store.section = .groups }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Channels") { store.section = .channels }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Meetings") { store.section = .meetings }
                    .keyboardShortcut("4", modifiers: .command)
                Divider()
                Button("New Chat / Channel…") { showNewSpace = true }
                    .keyboardShortcut("n", modifiers: .command)
                Button("Account & Connection…") { showAccount = true }
                    .keyboardShortcut(",", modifiers: .command)
            }

            CommandMenu("Call") {
                Button(store.activeCall?.isMuted == true ? "Unmute" : "Mute") { store.toggleMute() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(store.activeCall == nil)
                Button(store.activeCall?.isVideoOn == true ? "Stop Video" : "Start Video") { store.toggleVideo() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(store.activeCall == nil)
                Button("Leave Call") { Task { await store.endCall() } }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(store.activeCall == nil)
            }

            CommandMenu("Demo") {
                Button("Simulate Incoming Message") { Task { await store.triggerDemoIncomingMessage() } }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(store.mode != .demo)
                Button("Simulate Incoming Video Call") { Task { await store.triggerDemoIncomingCall() } }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(store.mode != .demo)
            }
        }
    }
}
