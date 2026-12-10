#if os(macOS)
import AppKit
import WebKit

/// Abre páginas do portal reaproveitando o mesmo armazenamento do WebKit usado
/// no login. Assim o portal reconhece a sessão do SSO e autentica sozinho, sem
/// depender de o navegador do sistema estar logado.
@MainActor final class PortalWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var webView: WKWebView?

    func open(_ url: URL, title: String) {
        if let window, let webView {
            window.title = title
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            copySession(to: webView.configuration.websiteDataStore) { webView.load(URLRequest(url: url)) }
            return
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let frame = NSRect(x: 0, y: 0, width: 1100, height: 800)
        let view = WKWebView(frame: frame, configuration: configuration)
        let window = NSWindow(contentRect: frame,
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = title
        window.contentView = view
        window.center()
        window.delegate = self
        window.isReleasedWhenClosed = false
        self.window = window
        self.webView = view
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        copySession(to: configuration.websiteDataStore) { view.load(URLRequest(url: url)) }
    }

    /// A sessão do portal nasce no URLSession, pelo /_api/set-cookie, e o
    /// WebKit não a enxerga. As rotas de detalhe respondem JSON direto, sem
    /// redirecionar para o SSO, então o cookie precisa ser copiado.
    private func copySession(to store: WKWebsiteDataStore, then load: @escaping () -> Void) {
        let cookies = HTTPCookieStorage.shared.cookies ?? []
        guard !cookies.isEmpty else { load(); return }
        var remaining = cookies.count
        for cookie in cookies {
            store.httpCookieStore.setCookie(cookie) {
                remaining -= 1
                if remaining == 0 { load() }
            }
        }
    }

    /// Esquece a sessão do portal e do SSO guardada pelo WebKit.
    static func clearSession() {
        let store = WKWebsiteDataStore.default()
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            self.window = nil
            self.webView = nil
        }
    }
}
#endif
