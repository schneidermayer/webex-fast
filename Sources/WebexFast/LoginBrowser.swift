import AuthenticationServices
import WebexCore
import WebKit

/// Signs in inside the app like the official Webex desktop client.
/// A browser session sends Safari’s user agent, which Entra conditional access treats as
/// “Browser”. The embedded default user agent counts as a desktop client instead.
@MainActor
final class LoginBrowser: NSObject, WKNavigationDelegate, NSWindowDelegate {
    private static var current: LoginBrowser?
    private var window: NSWindow?
    private var continuation: CheckedContinuation<URL, Error>?

    static func authenticate(using url: URL) async throws -> URL {
        let browser = LoginBrowser()
        current = browser
        defer { current = nil }
        return try await withCheckedThrowingContinuation { browser.open(url, continuation: $0) }
    }

    private func open(_ url: URL, continuation: CheckedContinuation<URL, Error>) {
        self.continuation = continuation
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 720), configuration: config)
        view.navigationDelegate = self
        let window = NSWindow(contentRect: view.bounds, styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Sign in with Webex"
        window.contentView = view
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        view.load(URLRequest(url: url))
        self.window = window
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        window?.close()
        window = nil
        continuation.resume(with: result)
    }

    func windowWillClose(_ notification: Notification) {
        finish(.failure(ASWebAuthenticationSessionError(.canceledLogin)))
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .allow }
        if url.scheme == WebexLogin.scheme {
            finish(.success(url))
            return .cancel
        }
        return ["https", "http", "about", "data"].contains(url.scheme?.lowercased() ?? "") ? .allow : .cancel
    }
}
