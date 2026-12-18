import AppKit
import SwiftUI
import WebexCore

/// A floating bar on every Space while you share, also when the app is hidden.
@MainActor
final class SharingIndicator {
    private var panel: NSPanel?

    func show(_ store: AppStore) {
        guard panel == nil else { return }
        let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Closing the main window hides the app, but this bar must stay.
        panel.canHide = false
        panel.hidesOnDeactivate = false
        // Keeps the bar out of the shared picture.
        panel.sharingType = .none
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let content = NSHostingView(rootView: SharingBar(store: store))
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.midX - panel.frame.width / 2, y: screen.maxY - 8))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        panel?.close()
        panel = nil
    }
}

/// Buttons in a borderless panel need key status to take clicks. A non-activating panel takes it without activating the app.
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct SharingBar: View {
    let store: AppStore

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(.green).frame(width: 8, height: 8)
            Text("Sharing your screen").fontWeight(.medium)
            if let call = store.activeCall {
                IconButton(call.isMuted ? "Unmute" : "Mute", call.isMuted ? "mic.slash.fill" : "mic.fill",
                           tint: call.isMuted ? .red : nil, action: store.toggleMute)
                    .help(call.isMuted ? "Unmute microphone" : "Mute microphone")
            }
            Button("Stop sharing", action: store.toggleScreenShare)
                .buttonStyle(.borderedProminent).tint(.red)
        }
        .padding(.leading, 14).padding(.trailing, 8)
        .frame(height: 40)
        .background(.regularMaterial, in: Capsule())
        .fixedSize()
    }
}
