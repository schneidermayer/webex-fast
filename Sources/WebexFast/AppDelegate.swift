import AppKit
import UserNotifications
import WebexCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static let bundled = Bundle.main.bundlePath.hasSuffix(".app")
    static var notifies: Bool { bundled && UserDefaults.standard.bool(forKey: "notifications") }
    /// The app may launch in the background and never become active.
    weak var store: AppStore? { didSet { store?.isFrontmost = NSApp.isActive } }
    let ringer = CallRinger()
    private var notificationRoom: String?
    private var closing: HideOnClose?

    func applicationWillTerminate(_ notification: Notification) {
        AttachmentView.removePreviews()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AttachmentView.removePreviews()
        UserDefaults.standard.register(defaults: ["notifications": true])
        if Self.bundled {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.setNotificationCategories([
                UNNotificationCategory(identifier: "message", actions: [
                    UNTextInputNotificationAction(identifier: "reply", title: "Reply"),
                    UNNotificationAction(identifier: "read", title: "Mark as Read"),
                ], intentIdentifiers: []),
                UNNotificationCategory(identifier: "call", actions: [
                    UNNotificationAction(identifier: "answer", title: "Answer", options: .foreground),
                    UNNotificationAction(identifier: "decline", title: "Decline", options: .destructive),
                ], intentIdentifiers: []),
            ])
            if Self.notifies { Task { _ = try? await center.requestAuthorization(options: [.alert, .sound]) } }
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

    func applicationDidBecomeActive(_ notification: Notification) { store?.isFrontmost = true }

    func applicationDidResignActive(_ notification: Notification) {
        store?.isFrontmost = false
        ringer.alert()
    }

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

    func notify(_ space: Space, _ message: Message) {
        guard Self.notifies, let store, store.activeCall?.isScreenSharing != true else { return }
        let content = UNMutableNotificationContent()
        content.title = store.title(of: space)
        let mention = message.mentions(store.me)
        if space.kind != .direct || mention {
            let name = store.author(of: message).displayName
            content.subtitle = mention ? "\(name) mentioned you" : name
        }
        content.body = message.quoteText
        content.categoryIdentifier = "message"
        content.sound = store.activeCall == nil ? .default : nil
        // One notification per space, so it disappears once the space is read.
        post(content, id: space.id)
    }

    func notifyMissed(_ call: CallSession) {
        guard Self.notifies else { return }
        let content = UNMutableNotificationContent()
        content.title = "Missed call"
        content.body = call.caller.map { $0 == call.title ? $0 : "\($0) in \(call.title)" } ?? call.title
        post(content, id: call.spaceId ?? call.id)
    }

    private func post(_ content: UNNotificationContent, id: String) {
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func dismiss(_ room: String) {
        guard Self.bundled else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [room])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             didReceive response: UNNotificationResponse) async {
        let room = response.notification.request.identifier
        let action = response.actionIdentifier
        let reply = (response as? UNTextInputNotificationResponse)?.userText.trimmed
        await MainActor.run {
            switch action {
            case "reply":
                guard let store, let reply, !reply.isEmpty else { return }
                store.markRead(room)
                Task { await store.send(reply, to: room) }
            case "read": store?.markRead(room)
            case "answer":
                store?.acceptIncomingCall(video: false)
                showWindow()
            case "decline": store?.declineIncomingCall()
            default:
                if room == CallRinger.notification { return showWindow() }
                notificationRoom = room
                openNotification()
            }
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
