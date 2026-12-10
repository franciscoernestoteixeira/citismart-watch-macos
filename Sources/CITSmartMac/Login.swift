#if os(macOS)
import AppKit
import WebKit
import CITSmartCore

enum LoginError: LocalizedError {
    case cancelled
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .cancelled: return "Login cancelado"
        case .failed(let reason): return "Falha no login: \(reason)"
        }
    }
}

/// Janela de login do SSO. O cliente OIDC do portal só aceita redirect https para
/// o próprio portal, então o retorno é capturado interceptando a navegação.
@MainActor final class LoginWindow: NSObject, WKNavigationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<String, Error>?
    private var redirectURI = ""
    private var expectedState = ""
    private var finished = false

    /// Traz para frente a janela de login já aberta, se houver.
    func focus() -> Bool {
        guard let window else { return false }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return true
    }

    /// Em modo silencioso não há janela: a webview carrega fora da tela e o
    /// resultado sai pelo mesmo caminho. Sem resposta do SSO em 15 segundos,
    /// desiste, senão a chamada ficaria pendurada.
    func present(_ request: AuthRequest, silent: Bool = false) async throws -> String {
        redirectURI = request.redirectURI
        expectedState = request.state
        finished = false
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let configuration = WKWebViewConfiguration()
            // Store persistente de propósito: é essa sessão que permite abrir
            // chamados depois, sem novo login. "Sair da conta" apaga tudo.
            configuration.websiteDataStore = .default()
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 720), configuration: configuration)
            view.navigationDelegate = self

            if silent {
                self.webView = view
                view.load(URLRequest(url: request.url))
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                    self?.finish(.failure(LoginError.cancelled))
                }
                return
            }

            let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "Entrar no CITSmart"
            window.contentView = view
            window.center()
            window.delegate = self
            window.isReleasedWhenClosed = false
            self.webView = view
            self.window = window
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            view.load(URLRequest(url: request.url))
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard !finished else { return }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        window?.delegate = nil
        window?.close()
        window = nil
        webView = nil
        switch result {
        case .success(let code): continuation?.resume(returning: code)
        case .failure(let error): continuation?.resume(throwing: error)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              url.absoluteString.hasPrefix(redirectURI),
              let fragment = url.fragment else {
            decisionHandler(.allow); return
        }
        var items: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { items[parts[0]] = parts[1].removingPercentEncoding ?? parts[1] }
        }
        if let error = items["error"] {
            decisionHandler(.cancel)
            finish(.failure(LoginError.failed(error)))
            return
        }
        guard let code = items["code"] else { decisionHandler(.allow); return }
        guard items["state"] == expectedState else {
            decisionHandler(.cancel)
            finish(.failure(LoginError.failed("state divergente")))
            return
        }
        decisionHandler(.cancel)
        finish(.success(code))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(LoginError.failed(error.localizedDescription)))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // Navegação cancelada por nós ao capturar o código não é erro.
        if (error as NSError).code == NSURLErrorCancelled { return }
        finish(.failure(LoginError.failed(error.localizedDescription)))
    }

    func windowWillClose(_ notification: Notification) {
        finish(.failure(LoginError.cancelled))
    }
}
#endif
