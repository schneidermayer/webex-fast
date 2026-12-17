import SwiftUI
import WebKit
import WebexCore

@MainActor @Observable
final class CallMedia {
    weak var webView: WKWebView?
    var microphone: WKMediaCaptureState = .none
    var camera: WKMediaCaptureState = .none
    var sharing = false
    var remoteVideo = false
    var status: String?
    var error: String?

    func reset() {
        camera = .none
        microphone = .none
        error = nil
        sharing = false
        status = nil
        remoteVideo = false
    }

    func toggleMute(_ store: AppStore) {
        guard store.activeCall?.webLink != nil else { return store.toggleMute() }
        if microphone != .none {
            webView?.setMicrophoneCaptureState(microphone == .active ? .muted : .active, completionHandler: nil)
        }
    }

    func toggleVideo(_ store: AppStore) {
        guard store.activeCall?.webLink != nil else { return store.toggleVideo() }
        if camera != .none {
            webView?.setCameraCaptureState(camera == .active ? .muted : .active, completionHandler: nil)
        }
    }
}

/// Shows Webex’s meeting page, or the local page of a demo call.
struct CallWebView: NSViewRepresentable {
    let store: AppStore
    let call: CallSession
    let media: CallMedia

    func makeCoordinator() -> Coordinator { Coordinator(store, media, video: call.isVideoOn) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        BrowserDelegate.configure(config)
        let coordinator = context.coordinator
        if call.webLink == nil {
            config.userContentController.add(coordinator, name: "loopback")
        }
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = coordinator
        media.reset()
        media.webView = view
        if let url = call.webLink {
            coordinator.observers = [
                view.observe(\.microphoneCaptureState) { view, _ in
                    MainActor.assumeIsolated { media.microphone = view.microphoneCaptureState }
                },
                view.observe(\.cameraCaptureState) { [weak coordinator] view, _ in
                    MainActor.assumeIsolated { coordinator?.cameraChanged(view) }
                },
            ]
            let browser = coordinator.browser
            browser.onClose = { [store] in store.endCall() }
            browser.onError = { [media] in media.error = $0 }
            view.uiDelegate = browser
            view.navigationDelegate = browser
            view.load(URLRequest(url: url))
        } else {
            // WebKit exposes media devices only in secure contexts.
            view.loadHTMLString(loopbackPage, baseURL: URL(string: "https://demo.invalid"))
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard call.webLink == nil else { return }
        context.coordinator.sync(view, call)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.observers.removeAll()
        coordinator.browser.closePopups()
        view.uiDelegate = nil
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "loopback")
        view.stopLoading()
        view.setCameraCaptureState(.none, completionHandler: nil)
        view.setMicrophoneCaptureState(.none, completionHandler: nil)
        view.loadHTMLString("", baseURL: nil)
        let media = coordinator.media
        if media.webView === view {
            media.webView = nil
            media.reset()
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let store: AppStore
        let media: CallMedia
        let browser = BrowserDelegate()
        var observers = [NSKeyValueObservation]()
        private var ready = false
        private var previous: String?
        private var muteCameraOnStart: Bool

        init(_ store: AppStore, _ media: CallMedia, video: Bool) {
            self.store = store
            self.media = media
            muteCameraOnStart = !video
        }

        func cameraChanged(_ view: WKWebView) {
            guard media.webView === view else { return }
            media.camera = view.cameraCaptureState
            guard muteCameraOnStart, media.camera != .none else { return }
            muteCameraOnStart = false
            if media.camera == .active {
                view.setCameraCaptureState(.muted, completionHandler: nil)
            }
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            guard let call = store.activeCall, call.webLink == nil else { return }
            ready = true
            sync(view, call)
        }

        func sync(_ view: WKWebView, _ call: CallSession) {
            guard ready else { return }
            let script = "sync(\(call.isMuted), \(call.isVideoOn), \(call.isScreenSharing))"
            guard script != previous else { return }
            previous = script
            view.evaluateJavaScript(script, completionHandler: nil)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.webView === media.webView, let value = message.body as? String else { return }
            switch value {
            case "sharing":
                media.sharing = true
                media.error = nil
            case "stopped": store.activeCall?.isScreenSharing = false
            case "shareFailed":
                store.activeCall?.isScreenSharing = false
                media.error = "Screen sharing is unavailable. Check your screen recording permissions."
            case "failed": media.error = "Couldn’t start the local WebRTC call."
            default: media.status = value
            }
        }

        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            media.error = error.localizedDescription
        }

        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { media.error = error.localizedDescription }
        }
    }
}
