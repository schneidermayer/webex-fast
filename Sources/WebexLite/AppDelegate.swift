import AppKit
import UserNotifications
import WebexCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static let bundled = Bundle.main.bundlePath.hasSuffix(".app")
    weak var store: AppStore?
    private var notificationRoom: String?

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
            notificationRoom = room
            openNotification()
        }
    }

    func openNotification() {
        guard let store, let id = notificationRoom, let space = store.spaces.first(where: { $0.id == id }) else { return }
        notificationRoom = nil
        NSApp.activate()
        NSApp.windows.first(where: \.canBecomeMain)?.makeKeyAndOrderFront(nil)
        Task { await store.selectSpace(space) }
    }
}
