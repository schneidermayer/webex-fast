import AppKit
import WebexCore
import WebKit

/// Grants the camera, microphone and screen to our own page and to Webex, and to nobody else.
class MediaPermissionDelegate: NSObject, WKUIDelegate {
    static let localHost = "call.webex-lite.invalid"

    static func trusts(_ origin: WKSecurityOrigin) -> Bool {
        origin.protocol == "https" && (origin.host == localHost || origin.host.hasSuffix(".webex.com"))
    }

    func webView(_ view: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(Self.trusts(origin) ? .grant : .deny)
    }

    private nonisolated static let displayCapture = #selector(webView(_:displayCaptureFor:frame:systemAudio:decisionHandler:))

    /// WebKit on macOS 14 refuses screen capture without this method (WebKit bug 274896).
    /// Newer versions show their own picker only if it is missing.
    @objc(_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:)
    private func webView(_ view: WKWebView, displayCaptureFor origin: WKSecurityOrigin, frame: WKFrameInfo,
                         systemAudio: Bool, decisionHandler: @escaping (Int) -> Void) {
        guard Self.trusts(origin) else { return decisionHandler(0) }
        let alert = NSAlert()
        alert.messageText = "What would you like to share?"
        for title in ["Screen", "Window", "Cancel"] { alert.addButton(withTitle: title) }
        switch alert.runModal() {
        case .alertFirstButtonReturn: decisionHandler(1)
        case .alertSecondButtonReturn: decisionHandler(2)
        default: decisionHandler(0)
        }
    }

    override func responds(to selector: Selector!) -> Bool {
        if #available(macOS 15, *), selector == Self.displayCapture { return false }
        return super.responds(to: selector)
    }
}

/// What Webex’s meeting page expects from a browser: dialogs, pop-ups and file pickers.
final class BrowserDelegate: MediaPermissionDelegate, WKNavigationDelegate, NSWindowDelegate {
    private var popups: [WKWebView: NSWindow] = [:]
    var onClose: () -> Void = {}
    var onError: (String) -> Void = { _ in }

    /// Webex turns away browsers that it doesn’t recognize.
    static let userAgent = "Version/\(safariVersion) Safari/605.1.15"
    private static var safariVersion: String {
        Bundle(path: "/Applications/Safari.app")?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "18.0"
    }

    static func configure(_ config: WKWebViewConfiguration) {
        config.mediaTypesRequiringUserActionForPlayback = []
        config.applicationNameForUserAgent = userAgent
        config.preferences.isElementFullscreenEnabled = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
    }

    func closePopups() {
        for window in Array(popups.values) { window.close() }
    }

    func windowWillClose(_ notification: Notification) {
        guard let view = popups.first(where: { $0.value === notification.object as? NSWindow })?.key else { return }
        popups[view] = nil
        view.shutDown()
    }

    func webView(_ view: WKWebView, createWebViewWith config: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let url = action.request.url
        if let url, url.scheme?.hasPrefix("http") == true, !url.isWebexMeeting {
            NSWorkspace.shared.open(url)
            return nil
        }
        let size = NSSize(width: windowFeatures.width?.doubleValue ?? 900, height: windowFeatures.height?.doubleValue ?? 700)
        let popup = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        popup.uiDelegate = self
        popup.navigationDelegate = self
        let window = NSWindow(contentRect: popup.frame, styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = "Webex"
        window.contentView = popup
        window.center()
        window.makeKeyAndOrderFront(nil)
        popups[popup] = window
        return popup
    }

    func webViewDidClose(_ view: WKWebView) {
        if let window = popups[view] { window.close() } else { onClose() }
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Links such as webex: would start the official app.
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        return ["https", "http", "about", "blob", "data"].contains(scheme) ? .allow : .cancel
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { report(error) }

    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        report(error)
    }

    private func report(_ error: Error) {
        let error = error as NSError
        // A blocked link and a replaced page load also arrive as errors.
        let harmless = error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102)
        if !harmless { onError(error.localizedDescription) }
    }

    func webView(_ view: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(message, in: view, buttons: ["OK"])
    }

    func webView(_ view: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(message, in: view, buttons: ["OK", "Cancel"])
    }

    func webView(_ view: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        let field = NSTextField(string: defaultText ?? "")
        field.frame.size = NSSize(width: 260, height: 24)
        return await ask(prompt, in: view, buttons: ["OK", "Cancel"], accessory: field) ? field.stringValue : nil
    }

    private func ask(_ text: String, in view: WKWebView, buttons: [String], accessory: NSView? = nil) async -> Bool {
        let alert = NSAlert()
        alert.messageText = text
        alert.accessoryView = accessory
        for title in buttons { alert.addButton(withTitle: title) }
        guard let window = view.window else { return alert.runModal() == .alertFirstButtonReturn }
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    func webView(_ view: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await panel.begin() == .OK ? panel.urls : nil
    }
}

extension WKWebView {
    /// Ends all capture and playback. Closing the window alone leaves the page running.
    func shutDown() {
        uiDelegate = nil
        navigationDelegate = nil
        stopLoading()
        setCameraCaptureState(.none, completionHandler: nil)
        setMicrophoneCaptureState(.none, completionHandler: nil)
        loadHTMLString("", baseURL: nil)
    }
}
