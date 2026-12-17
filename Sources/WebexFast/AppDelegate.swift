import AppKit
import UserNotifications
import WebexCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static let bundled = Bundle.main.bundlePath.hasSuffix(".app")
    weak var store: AppStore?
    let ringer = CallRinger()
    private var notificationRoom: String?
    private var closing: HideOnClose?

    func applicationWillTerminate(_ notification: Notification) {
        AttachmentView.removePreviews()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AttachmentView.removePreviews()
        if Self.bundled {
            UNUserNotificationCenter.current().delegate = self
        } else {
            NSApp.setActivationPolicy(.regular)
            if let icon = Bundle.module.url(forResource: "AppIcon", withExtension: "icns") {
                NSApp.applicationIconImage = NSImage(contentsOf: icon)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    func keepRunningAfterClose() {
        guard closing == nil, let window = NSApp.windows.first(where: { $0.styleMask.contains(.closable) }) else { return }
        closing = HideOnClose(window)
    }

    func applicationDidResignActive(_ notification: Notification) { ringer.alert() }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let store, store.needsToLeaveCall else { return .terminateNow }
        Task {
            await store.leaveBeforeQuitting()
            app.reply(toApplicationShouldTerminate: true)
        }
        // Quitting must not wait for a slow network.
        Task {
            try? await Task.sleep(for: .seconds(3))
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func notify(_ space: Space) {
        guard Self.bundled, UserDefaults.standard.bool(forKey: "notifications") else { return }
        let content = UNMutableNotificationContent()
        content.title = space.title
        content.body = space.unreadCount == 1 ? "New message" : "\(space.unreadCount) unread messages"
        content.sound = .default
        let request = UNNotificationRequest(identifier: space.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    func dismiss(_ room: String) {
        guard Self.bundled, UserDefaults.standard.bool(forKey: "notifications") else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [room])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             didReceive response: UNNotificationResponse) async {
        let room = response.notification.request.identifier
        await MainActor.run {
            if room == CallRinger.notification { return showWindow() }
            notificationRoom = room
            openNotification()
        }
    }

    func openNotification() {
        guard let store, let id = notificationRoom, let space = store.spaces.first(where: { $0.id == id }) else { return }
        notificationRoom = nil
        showWindow()
        Task { await store.selectSpace(space) }
    }

    private func showWindow() {
        NSApp.activate()
        closing?.window?.makeKeyAndOrderFront(nil)
    }
}

/// Hides the app instead of closing its window, so that messages, calls and the Dock badge stay live.
@MainActor
private final class HideOnClose: NSObject, NSWindowDelegate {
    private(set) weak var window: NSWindow?
    /// SwiftUI’s own delegate, which still gets everything else.
    nonisolated(unsafe) private let original: (any NSWindowDelegate)?
    private var leavingFullScreen = false

    init(_ window: NSWindow) {
        self.window = window
        original = window.delegate
        super.init()
        window.delegate = self
    }

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? { original }

    func windowShouldClose(_ window: NSWindow) -> Bool {
        // macOS ignores hiding while a window fills the screen.
        leavingFullScreen = window.styleMask.contains(.fullScreen)
        if leavingFullScreen { window.toggleFullScreen(nil) } else { NSApp.hide(nil) }
        return false
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        original?.windowDidExitFullScreen?(notification)
        if leavingFullScreen { NSApp.hide(nil) }
        leavingFullScreen = false
    }
}
