import AVFoundation
import SwiftUI
import WebexCore
import WebKit

/// Runs the local WebRTC page for one call.
@MainActor
final class CallMediaPage: NSObject, CallMediaEngine, WKScriptMessageHandler, WKNavigationDelegate {
    let view: WKWebView
    private let permissions = MediaPermissionDelegate()
    private let media: CallMedia
    private let onReady: (CallMediaPage) -> Void
    private let onEvent: (CallMediaEvent) -> Void
    private var loaded = false
    /// Webex sends a black picture while nobody has a camera on.
    var quiet = false {
        didSet { if loaded, quiet != oldValue { apply() } }
    }
    /// Nobody sees the videos of a minimized call, so the page stops drawing them.
    var minimized = false {
        didSet { if loaded, minimized != oldValue { apply() } }
    }

    init(media: CallMedia, onReady: @escaping (CallMediaPage) -> Void, onEvent: @escaping (CallMediaEvent) -> Void) {
        self.media = media
        self.onReady = onReady
        self.onEvent = onEvent
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(WeakHandler(self), name: "call")
        view.uiDelegate = permissions
        view.navigationDelegate = self
    }

    func load() {
        // WebKit exposes media devices only in secure contexts.
        view.loadHTMLString(callPage, baseURL: URL(string: "https://\(MediaPermissionDelegate.localHost)"))
    }

    // MARK: Page

    private func run(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        do {
            return try await view.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
        } catch {
            let reason = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
            throw CallMediaError.unavailable(reason ?? error.localizedDescription)
        }
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard !loaded else { return }
        loaded = true
        apply()
        onReady(self)
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        loaded ? .cancel : .allow
    }

    func webViewWebContentProcessDidTerminate(_ view: WKWebView) { onEvent(.failed) }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === view else { return }
        switch message.body {
        case "videoStarted" as String: media.remoteVideo = true
        case "videoStopped" as String: media.remoteVideo = false
        case let event as String: if let event = CallMediaEvent(rawValue: event) { onEvent(event) }
        case let body as [String: Any]:
            let devices = (body["devices"] as? [[String: Any]] ?? []).compactMap(MediaDevice.init)
            if devices != media.devices { media.devices = devices }
        default: break
        }
    }

    private func apply() {
        Task { _ = try? await run("show('quiet', quiet); minimize(minimized)", ["quiet": quiet, "minimized": minimized]) }
    }

    func choose(_ kind: MediaDevice.Kind, _ label: String) {
        Task { _ = try? await run("await choose(kind, label)", ["kind": kind.rawValue, "label": label]) }
    }

    // MARK: Media

    func capture(video: Bool, muted: Bool) async throws -> Bool {
        guard ![.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) else {
            throw CallMediaError.microphoneDenied
        }
        let chosen = MediaDevice.Kind.allCases.reduce(into: [String: String]()) { $0[$1.rawValue] = $1.chosen }
        let result = try await run("return await capture(video, muted, chosen)",
                                   ["video": video, "muted": muted, "chosen": chosen]) as? [String: Any]
        switch result?["error"] as? String {
        case nil: return result?["camera"] as? Bool ?? false
        case "NotAllowedError", "SecurityError": throw CallMediaError.microphoneDenied
        default: throw CallMediaError.microphoneMissing
        }
    }

    func connect(relay: CallRelay?) async throws {
        _ = try await run("connect(relay)", ["relay": Self.arguments(relay)])
    }

    func createOffer(restart: Bool, relay: CallRelay?) async throws -> String {
        try await sdp("return await createOffer(restart, relay)", ["restart": restart, "relay": Self.arguments(relay)])
    }

    func createAnswer(to offer: String) async throws -> String {
        try await sdp("return await createAnswer(offer)", ["offer": offer])
    }

    func accept(answer: String) async throws { _ = try await run("await accept(answer)", ["answer": answer]) }

    func setMuted(_ muted: Bool) async { _ = try? await run("setMuted(muted)", ["muted": muted]) }

    func setVideo(_ on: Bool) async throws -> Bool {
        do {
            return try await run("return await setVideo(on)", ["on": on]) as? Bool ?? false
        } catch { throw CallMediaError.camera }
    }

    func startSharing() async throws -> Bool {
        switch try await run("return await startSharing()") as? String {
        case "started": true
        case "cancelled": false
        default: throw CallMediaError.screen
        }
    }

    func stopSharing() async { _ = try? await run("await stopSharing()") }

    func showShare(_ visible: Bool) async { _ = try? await run("show('share', visible)", ["visible": visible]) }

    func close() {
        guard view.navigationDelegate != nil else { return }
        view.navigationDelegate = nil
        view.evaluateJavaScript("close()") { [view] _, _ in
            view.configuration.userContentController.removeScriptMessageHandler(forName: "call")
            // Leaving the page makes WebKit dismiss a screen picker that is still open.
            view.loadHTMLString("", baseURL: nil)
        }
    }

    private func sdp(_ script: String, _ arguments: [String: Any]) async throws -> String {
        guard let sdp = try await run(script, arguments) as? String else {
            throw CallMediaError.unavailable("no session description")
        }
        return sdp
    }

    private static func arguments(_ relay: CallRelay?) -> Any {
        relay.map { ["urls": $0.urls, "username": $0.username, "password": $0.password] } ?? NSNull()
    }
}

/// A content controller keeps its handlers alive, which would keep the whole page alive.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: CallMediaPage?
    init(_ target: CallMediaPage) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

struct NativeCallView: NSViewRepresentable {
    let store: AppStore
    let id: String
    let media: CallMedia
    let quiet: Bool
    let minimized: Bool

    func makeCoordinator() -> CallMediaPage {
        CallMediaPage(media: media) { [store, id] page in
            store.attach(page, to: id)
        } onEvent: { [store, id] event in
            store.mediaChanged(event, in: id)
        }
    }

    func makeNSView(context: Context) -> WKWebView {
        media.reset()
        media.page = context.coordinator
        context.coordinator.load()
        return context.coordinator.view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.quiet = quiet
        context.coordinator.minimized = minimized
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: CallMediaPage) { coordinator.close() }
}

/// A microphone, speaker or camera as the call page lists it.
struct MediaDevice: Identifiable, Hashable {
    enum Kind: String, CaseIterable {
        case audioinput, audiooutput, videoinput

        var title: String {
            switch self {
            case .audioinput: "Microphone"
            case .audiooutput: "Speaker"
            case .videoinput: "Camera"
            }
        }

        /// The label of the device last chosen. WebKit’s device IDs change with every page.
        var chosen: String? {
            get { UserDefaults.standard.string(forKey: title.lowercased()) }
            nonmutating set { UserDefaults.standard.set(newValue, forKey: title.lowercased()) }
        }
    }

    let kind: Kind
    let label: String
    let selected: Bool
    var id: String { "\(kind.rawValue) \(label)" }

    init?(_ info: [String: Any]) {
        guard let kind = (info["kind"] as? String).flatMap(Kind.init), let label = info["label"] as? String else { return nil }
        self.kind = kind
        self.label = label
        selected = info["selected"] as? Bool == true
    }
}
