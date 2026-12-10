#if os(macOS)
import AppKit
import CITSmartCore

/// Janela de configuração do servidor. Os endereços mudam entre instalações,
/// então nada aqui é fixo no código: o que vem preenchido é só ponto de partida.
@MainActor final class SetupWindow: NSObject {
    private enum Field: String, CaseIterable {
        case name, portal, issuer, client, redirect, requests
        var caption: String {
            switch self {
            case .name: return "Nome do sistema (aparece no menu)"
            case .portal: return "Endereço do portal"
            case .issuer: return "Endereço do login"
            case .client: return "Identificador do aplicativo"
            case .redirect: return "Endereço de retorno do login"
            case .requests: return "Tela de Minhas Solicitações"
            }
        }
        /// Campos de endereço precisam ser https.
        var isURL: Bool { self != .name && self != .client }
    }

    private var inputs: [Field: NSTextField] = [:]
    private var window: NSWindow?

    func present(_ current: OIDCConfig) -> OIDCConfig? {
        let values: [Field: String] = [
            .name: current.installationName,
            .portal: current.portalBaseURL,
            .issuer: current.issuer,
            .client: current.clientID,
            .redirect: current.redirectURI,
            .requests: current.myRequestsURL
        ]
        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 10
        form.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 16, right: 20)

        let intro = NSTextField(labelWithString: "Informe onde fica o sistema de chamados que você acompanha.")
        intro.font = .systemFont(ofSize: NSFont.systemFontSize)
        form.addArrangedSubview(intro)

        for field in Field.allCases {
            let caption = NSTextField(labelWithString: field.caption)
            caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            caption.textColor = .secondaryLabelColor
            let input = NSTextField(string: values[field] ?? "")
            input.translatesAutoresizingMaskIntoConstraints = false
            input.widthAnchor.constraint(equalToConstant: 520).isActive = true
            inputs[field] = input
            form.addArrangedSubview(caption)
            form.addArrangedSubview(input)
        }

        let cancel = NSButton(title: "Cancelar", target: self, action: #selector(cancel))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        let save = NSButton(title: "Salvar", target: self, action: #selector(save))
        save.bezelStyle = .rounded
        save.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancel, save])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        form.addArrangedSubview(buttons)

        let size = form.fittingSize
        form.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
        let window = NSWindow(contentRect: form.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Configurar servidor"
        window.contentView = form
        window.center()
        window.isReleasedWhenClosed = false
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        let response = NSApp.runModal(for: window)
        window.orderOut(nil)
        self.window = nil
        guard response == .OK else { return nil }

        var updated = current
        updated.installationName = text(.name)
        updated.portalBaseURL = text(.portal)
        updated.issuer = text(.issuer)
        updated.clientID = text(.client)
        updated.redirectURI = text(.redirect)
        updated.myRequestsURL = text(.requests)
        return updated
    }

    private func text(_ field: Field) -> String {
        (inputs[field]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @objc private func cancel() { NSApp.stopModal(withCode: .cancel) }

    @objc private func save() {
        for field in Field.allCases {
            let value = text(field)
            if value.isEmpty { return complain("Preencha o campo \"\(field.caption)\".") }
            if field.isURL, !value.hasPrefix("https://") { return complain("\"\(field.caption)\" precisa começar com https://.") }
        }
        NSApp.stopModal(withCode: .OK)
    }

    private func complain(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Configuração incompleta"
        alert.informativeText = message
        alert.addButton(withTitle: "Entendi")
        if let window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
    }
}
#endif
