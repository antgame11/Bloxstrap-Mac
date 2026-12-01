import AppKit
import WebKit

/// Signs in on Roblox's own website and hands back the session cookie.
@MainActor
final class LoginWindow: NSWindow, WKNavigationDelegate, WKHTTPCookieStoreObserver, NSWindowDelegate {
    private static var current: LoginWindow?
    private var webView: WKWebView!
    private var continuation: CheckedContinuation<String?, Never>?

    static func signIn() async -> String? {
        guard current == nil else {
            current?.makeKeyAndOrderFront(nil)
            return nil
        }
        return await withCheckedContinuation { continuation in
            let window = LoginWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 720),
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            current = window
            window.continuation = continuation
            window.start()
        }
    }

    private func start() {
        title = "Sign in to Roblox"
        subtitle = "www.roblox.com"
        isReleasedWhenClosed = false
        delegate = self
        let configuration = WKWebViewConfiguration()
        // Nothing from this sign-in is written to disk.
        configuration.websiteDataStore = .nonPersistent()
        configuration.websiteDataStore.httpCookieStore.add(self)
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 720), configuration: configuration)
        webView.navigationDelegate = self
        contentView = webView
        webView.load(URLRequest(url: URL(string: "https://www.roblox.com/login")!))
        center()
        makeKeyAndOrderFront(nil)
    }

    private func finish(_ cookie: String?) {
        guard let continuation else { return }
        self.continuation = nil
        webView.configuration.websiteDataStore.httpCookieStore.remove(self)
        webView.stopLoading()
        orderOut(nil)
        Self.current = nil
        continuation.resume(returning: cookie)
    }

    func windowWillClose(_ notification: Notification) { finish(nil) }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in
            let cookies = await cookieStore.allCookies()
            if let cookie = cookies.first(where: {
                $0.name == ".ROBLOSECURITY" && ($0.domain == "roblox.com" || $0.domain.hasSuffix(".roblox.com")) && $0.value.count > 100
            }) {
                self.finish(cookie.value)
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.scheme == "about" { return .allow }
        guard url.scheme == "https", let host = url.host?.lowercased() else {
            return url.scheme == "data" && action.targetFrame?.isMainFrame == false ? .allow : .cancel
        }
        func within(_ domains: [String]) -> Bool { domains.contains { host == $0 || host.hasSuffix(".\($0)") } }
        // The page itself stays on Roblox; frames may also load its verification providers.
        if action.targetFrame?.isMainFrame != false { return within(["roblox.com"]) ? .allow : .cancel }
        return within(["roblox.com", "rbxcdn.com", "arkoselabs.com", "arkose.com", "funcaptcha.com",
                       "hcaptcha.com", "recaptcha.net", "google.com", "gstatic.com"]) ? .allow : .cancel
    }
}
