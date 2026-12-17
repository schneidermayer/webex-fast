import AppKit
import UserNotifications
import WebexCore

/// Draws attention to an incoming call while the app is in the background.
@MainActor
final class CallRinger {
    static let notification = "incoming-call"
    private var sound: Task<Void, Never>?
    private var attention: Int?

    func ring(_ call: CallSession?) {
        stop()
        guard let call, !NSApp.isActive else { return }
        attention = NSApp.requestUserAttention(.criticalRequest)
        sound = Task {
            while !Task.isCancelled {
                NSSound(named: "Submarine")?.play()
                try? await Task.sleep(for: .seconds(2.5))
            }
        }
        guard AppDelegate.bundled, UserDefaults.standard.bool(forKey: "notifications") else { return }
        let content = UNMutableNotificationContent()
        content.title = call.ringingText
        content.body = "Click to answer in webex-lite"
        let request = UNNotificationRequest(identifier: Self.notification, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private func stop() {
        sound?.cancel()
        sound = nil
        if let attention { NSApp.cancelUserAttentionRequest(attention) }
        attention = nil
        guard AppDelegate.bundled else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notification])
    }
}

extension CallSession {
    var ringingText: String {
        guard let caller, caller != title else { return "\(title) is calling" }
        return "\(caller) is calling in \(title)"
    }
}
