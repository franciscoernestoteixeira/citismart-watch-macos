#if os(macOS)
import AppKit
import SwiftUI
import UserNotifications
import Security
import CITSmartCore

private enum Secret {
    static let tokenService = "br.gov.saude.citsmart-watch.native.tokens"
    static func readTokens() -> TokenSet? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: tokenService, kSecAttrAccount as String: NSUserName(), kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let d = result as? Data else { return nil }
        return try? JSONDecoder().decode(TokenSet.self, from: d)
    }
    static func writeTokens(_ tokens: TokenSet) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: tokenService, kSecAttrAccount as String: NSUserName()]
        SecItemDelete(q as CFDictionary)
        var attrs = q
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let result = SecItemAdd(attrs as CFDictionary, nil)
        if result != errSecSuccess { NSAlert(error: NSError(domain: "Keychain", code: Int(result))).runModal() }
    }
    static func clearTokens() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: tokenService, kSecAttrAccount as String: NSUserName()]
        SecItemDelete(q as CFDictionary)
    }
}
@MainActor final class Controller: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var totalCount = 0
    private var lastCheck: Date?
    /// Mensagem que substitui a contagem quando há erro ou falta sessão.
    private var stateMessage: String? = "Aguardando sincronização"
    /// Evita repetir o convite de login a cada ciclo enquanto a sessão está caída.
    private var askedToSignIn = false
    /// Mudanças ainda não vistas; zera quando o menu é aberto.
    private var unseen = 0
    /// Confirma o login assim que a primeira consulta volta.
    private var announceLogin = false
    /// Tudo que veio na última consulta, antes do filtro de situações.
    private var allTickets: [Ticket] = []
    private var ticketSectionStart = 0
    private var ticketSectionCount = 0
    private var summaryIndex = 0
    private var statusBoxes: [NSButton] = []
    private weak var allStatusesBox: NSButton?
    private let defaults = UserDefaults.standard
    private let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/CITSmartWatch", isDirectory: true)
    private var running = false
    private var timer: Timer?
    private var lastTickets: [Ticket] = []
    private var session: SessionUser?
    private var loginWindow: LoginWindow?
    private let portalWindow = PortalWindow()
    private var config: CITSmartCore.Settings {
        if let data = defaults.data(forKey: "settings"), let settings = try? JSONDecoder().decode(CITSmartCore.Settings.self, from: data) { return settings }
        return CITSmartCore.Settings()
    }
    /// Campos de login não combinam com correção automática: o domínio AppKit do
    /// app tem precedência sobre as preferências globais do sistema.
    private func disableAutomaticTextSubstitutions() {
        for key in ["NSAutomaticSpellingCorrectionEnabled", "NSAutomaticCapitalizationEnabled",
                    "NSAutomaticPeriodSubstitutionEnabled", "NSAutomaticTextReplacementEnabled",
                    "NSAutomaticQuoteSubstitutionEnabled", "NSAutomaticDashSubstitutionEnabled",
                    "WebAutomaticSpellingCorrectionEnabled", "WebContinuousSpellCheckingEnabled"] {
            defaults.set(false, forKey: key)
        }
    }
    private func save(_ settings: CITSmartCore.Settings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: "settings")
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // App acessório não carrega o ícone sozinho; sem isso os alertas saem
        // com o ícone genérico do sistema.
        if let icon = NSImage(named: "AppIcon") { NSApp.applicationIconImage = icon }
        disableAutomaticTextSubstitutions()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = statusImage()
        statusItem.menu = menu
        menu.delegate = self
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in }
        rebuildMenu()
        // Uma consulta por ciclo já renova o token, desde que o intervalo fique
        // abaixo da validade do refresh (1800s).
        applyPollInterval()
        // A configuração abre um laço modal. Rodar isso dentro do
        // applicationDidFinishLaunching trava a inicialização antes do app
        // entrar no run loop, então fica para o ciclo seguinte.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.config.configured { self.refresh() } else { self.configureServer(firstRun: true) }
        }
    }
    /// Silhueta do logotipo como template, para acompanhar claro e escuro.
    /// Fora do bundle (swift run) cai no símbolo do sistema.
    /// Com mudanças não vistas, desenha um ponto no canto superior direito.
    private func statusImage() -> NSImage? {
        let base = NSImage(named: "menubar") ?? NSImage(systemSymbolName: "ticket", accessibilityDescription: "CITSmart Watch")
        guard let base else { return nil }
        let badge = unseen > 0
        let side: CGFloat = 18
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            // Com o ponto, o símbolo encolhe um pouco para não encostar nele.
            let inset: CGFloat = badge ? 3 : 0
            base.draw(in: NSRect(x: 0, y: 0, width: side - inset, height: side - inset))
            if badge {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: side - 6, y: side - 6, width: 6, height: 6)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
    nonisolated func menuWillOpen(_ menu: NSMenu) {
        Task { @MainActor in
            guard self.unseen > 0 else { return }
            self.unseen = 0
            self.statusItem.button?.image = self.statusImage()
        }
    }
    /// As ações ficam acima da lista de propósito: a lista muda de tamanho com o
    /// filtro, e o item de submenu aberto não pode se deslocar, senão o realce
    /// do macOS fica preso na posição antiga. Tudo que muda de altura fica abaixo.
    private func rebuildMenu() {
        menu.removeAllItems()
        menu.addItem(disabled(headerLine()))
        menu.addItem(.separator())

        // Sem sessão não há o que verificar, o que listar nem para onde mandar a pessoa.
        if session != nil {
            let refresh = NSMenuItem(title: "Verificar agora", action: #selector(forceRefresh), keyEquivalent: "r"); refresh.target = self; menu.addItem(refresh)
        }
        menu.addItem(preferencesItem())
        if session != nil {
            let portal = NSMenuItem(title: "Minhas Solicitações", action: #selector(openPortal), keyEquivalent: "o"); portal.target = self; menu.addItem(portal)
        }
        menu.addItem(.separator())

        // Deslogado, "Não autenticado" só repetiria o item de entrar.
        if session != nil || stateMessage != "Não autenticado" {
            summaryIndex = menu.numberOfItems
            menu.addItem(disabled(summaryLine()))
        } else {
            summaryIndex = 0
        }
        ticketSectionStart = 0
        ticketSectionCount = 0
        if session != nil {
            ticketSectionStart = menu.numberOfItems
            let items = ticketItems()
            for item in items { menu.addItem(item) }
            ticketSectionCount = items.count
        }
        if menu.item(at: menu.numberOfItems - 1)?.isSeparatorItem == false { menu.addItem(.separator()) }

        if session == nil {
            let login = NSMenuItem(title: "Entrar no \(config.oidc.installationName)…", action: #selector(signIn), keyEquivalent: "l"); login.target = self; menu.addItem(login)
        }
        let quit = NSMenuItem(title: "Sair", action: #selector(quitApp), keyEquivalent: "q"); quit.target = self; menu.addItem(quit)
    }
    private func headerLine() -> String {
        let nome = config.oidc.installationName.isEmpty ? "Chamados" : config.oidc.installationName
        guard let session else { return nome }
        return "\(nome): \(cut(session.name, 30))"
    }
    private func ticketItems() -> [NSMenuItem] {
        let filtered = !config.statuses.isEmpty
        let sorted = lastTickets.sorted { $0.id.localizedStandardCompare($1.id) == .orderedDescending }
        guard !sorted.isEmpty else {
            guard filtered, !allTickets.isEmpty else {
                return [disabled(filtered ? "Nenhum chamado nas situações monitoradas" : "Nenhum chamado")]
            }
            // Com tudo filtrado, a lista vazia parece falha de consulta.
            let plural = allTickets.count == 1 ? "chamado está" : "chamados estão"
            let item = NSMenuItem(title: "Mostrar todas as situações", action: #selector(showAllStatuses), keyEquivalent: "")
            item.target = self
            return [disabled("\(allTickets.count) \(plural) fora do filtro"), item]
        }
        let limit = max(1, config.maxMenuItems)
        var items = sorted.prefix(limit).map { ticket -> NSMenuItem in
            let item = NSMenuItem(title: "#\(ticket.id) · \(cut(ticket.title, 38)) [\(ticket.status)]", action: #selector(openTicket(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = ticket.id
            return item
        }
        if sorted.count > limit {
            let more = NSMenuItem(title: "Mais \(sorted.count - limit) em Minhas Solicitações", action: #selector(openPortal), keyEquivalent: "")
            more.target = self
            items.append(more)
        }
        return items
    }
    /// Atualiza a lista e o resumo sem trocar os itens que continuam existindo.
    /// Remover e reinserir faz o realce do menu aberto pular para o índice antigo.
    private func refreshTicketSection() {
        guard ticketSectionStart > 0, menu.numberOfItems >= ticketSectionStart + ticketSectionCount else { rebuildMenu(); return }
        let items = ticketItems()
        let shared = min(items.count, ticketSectionCount)
        for offset in 0..<shared {
            guard let existing = menu.item(at: ticketSectionStart + offset) else { continue }
            let replacement = items[offset]
            existing.title = replacement.title
            existing.action = replacement.action
            existing.target = replacement.target
            existing.representedObject = replacement.representedObject
        }
        if items.count > ticketSectionCount {
            for offset in shared..<items.count { menu.insertItem(items[offset], at: ticketSectionStart + offset) }
        } else if items.count < ticketSectionCount {
            for _ in items.count..<ticketSectionCount { menu.removeItem(at: ticketSectionStart + items.count) }
        }
        ticketSectionCount = items.count
        if summaryIndex > 0 { menu.item(at: summaryIndex)?.title = summaryLine() }
    }
    /// Reaplica o filtro sobre o que já foi consultado, sem ir à rede.
    private func applyFilter() {
        let selected = Set(config.statuses)
        lastTickets = allTickets.filter { ticket in
            guard !selected.isEmpty else { return true }
            guard let id = ticket.statusID else { return false }
            return selected.contains(id)
        }
        refreshTicketSection()
    }
    /// Corta no limite preservando palavra inteira quando dá, com reticências.
    private func cut(_ text: String, _ limit: Int) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > limit else { return clean }
        let head = clean.prefix(limit)
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > limit / 2 {
            return head[..<space].trimmingCharacters(in: .whitespaces) + "…"
        }
        return head.trimmingCharacters(in: .whitespaces) + "…"
    }
    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
    /// Uma única linha de estado: erro, situação especial ou a contagem.
    private func summaryLine() -> String {
        if let stateMessage { return stateMessage }
        let hora = lastCheck.map { " · \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
        let plural = totalCount == 1 ? "chamado" : "chamados"
        return config.statuses.isEmpty ? "\(totalCount) \(plural)\(hora)" : "\(lastTickets.count) de \(totalCount) \(plural)\(hora)"
    }
    private static let menuLimits = [5, 10, 15, 20, 30]
    private static let pollOptions = [5, 10, 15, 20, 25]

    /// Painel de preferências num item com view própria: clicar não fecha o menu.
    private func preferencesItem() -> NSMenuItem {
        let selected = Set(config.statuses)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 12, right: 16)

        stack.addArrangedSubview(sectionLabel("Situações monitoradas"))
        let todas = NSButton(checkboxWithTitle: "Todas", target: self, action: #selector(toggleAllStatuses(_:)))
        todas.state = selected.isEmpty ? .on : .off
        stack.addArrangedSubview(todas)
        allStatusesBox = todas
        statusBoxes = RequestStatus.all.map { status in
            let box = NSButton(checkboxWithTitle: status.label, target: self, action: #selector(toggleStatus(_:)))
            box.tag = status.id
            box.state = selected.contains(status.id) ? .on : .off
            stack.addArrangedSubview(box)
            return box
        }

        stack.addArrangedSubview(sectionLabel("Chamados no menu"))
        let limits = NSSegmentedControl(labels: Controller.menuLimits.map(String.init), trackingMode: .selectOne, target: self, action: #selector(changeMenuLimit(_:)))
        limits.selectedSegment = Controller.menuLimits.firstIndex(of: config.maxMenuItems) ?? 1
        stack.addArrangedSubview(limits)

        stack.addArrangedSubview(sectionLabel("Verificar a cada (minutos)"))
        let poll = NSSegmentedControl(labels: Controller.pollOptions.map(String.init), trackingMode: .selectOne, target: self, action: #selector(changePollInterval(_:)))
        poll.selectedSegment = Controller.pollOptions.firstIndex(of: config.pollMinutes) ?? 2
        stack.addArrangedSubview(poll)

        stack.addArrangedSubview(sectionLabel("Servidor"))
        let server = NSButton(title: "Configurar servidor…", target: self, action: #selector(reconfigureServer))
        server.bezelStyle = .rounded
        stack.addArrangedSubview(server)

        if session != nil {
            stack.addArrangedSubview(sectionLabel("Conta"))
            let out = NSButton(title: "Sair da conta", target: self, action: #selector(signOut))
            out.bezelStyle = .rounded
            stack.addArrangedSubview(out)
        }

        let size = stack.fittingSize
        stack.frame = NSRect(x: 0, y: 0, width: max(240, size.width), height: size.height)
        let holder = NSMenuItem()
        holder.view = stack
        let submenu = NSMenu()
        submenu.addItem(holder)
        let item = NSMenuItem(title: "Preferências", action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }
    private func sectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }
    @objc private func showAllStatuses() {
        var settings = config
        settings.statuses = []
        save(settings)
        applyFilter()
        rebuildMenu()
    }
    @objc private func toggleAllStatuses(_ sender: NSButton) {
        var settings = config
        settings.statuses = []
        save(settings)
        sender.state = .on
        for box in statusBoxes { box.state = .off }
        applyFilter()
    }
    @objc private func toggleStatus(_ sender: NSButton) {
        var settings = config
        var selected = Set(settings.statuses)
        if sender.state == .on { selected.insert(sender.tag) } else { selected.remove(sender.tag) }
        settings.statuses = selected.sorted()
        save(settings)
        allStatusesBox?.state = selected.isEmpty ? .on : .off
        applyFilter()
    }
    @objc private func changeMenuLimit(_ sender: NSSegmentedControl) {
        guard Controller.menuLimits.indices.contains(sender.selectedSegment) else { return }
        var settings = config
        settings.maxMenuItems = Controller.menuLimits[sender.selectedSegment]
        save(settings)
        refreshTicketSection()
    }
    @objc private func changePollInterval(_ sender: NSSegmentedControl) {
        guard Controller.pollOptions.indices.contains(sender.selectedSegment) else { return }
        var settings = config
        settings.pollMinutes = Controller.pollOptions[sender.selectedSegment]
        save(settings)
        applyPollInterval()
    }
    /// Reagenda o ciclo quando o intervalo muda.
    private func applyPollInterval() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: config.pollInterval, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
        timer?.tolerance = 60
    }
    @objc private func reconfigureServer() { configureServer(firstRun: false) }
    /// Abre a configuração do servidor. Trocar de servidor derruba a sessão,
    /// porque a credencial vale só para onde foi emitida.
    private func configureServer(firstRun: Bool) {
        menu.cancelTracking()
        var settings = config
        let previous = settings.oidc
        guard let updated = SetupWindow().present(previous) else {
            if firstRun {
                stateMessage = "Servidor não configurado"
                rebuildMenu()
            }
            return
        }
        settings.oidc = updated
        settings.configured = true
        save(settings)
        if !updated.sameServer(as: previous), Secret.readTokens() != nil {
            Secret.clearTokens()
            session = nil
            allTickets = []
            lastTickets = []
            totalCount = 0
            lastCheck = nil
            stateMessage = "Servidor alterado"
            askedToSignIn = false
            rebuildMenu()
            offerSignIn("Servidor alterado", "O acesso anterior não vale no novo endereço.")
            return
        }
        rebuildMenu()
        if Secret.readTokens() == nil {
            askedToSignIn = false
            offerSignIn("Tudo pronto", "Falta entrar no \(updated.installationName).")
        } else {
            refresh()
        }
    }
    /// Confirmação para ações que interrompem o monitoramento.
    private func confirm(_ title: String, _ detail: String, _ action: String) -> Bool {
        menu.cancelTracking()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancelar")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
    @objc private func quitApp() {
        guard confirm("Encerrar o CITSmart Watch?",
                      "Você deixa de receber avisos quando algum chamado se mexer.",
                      "Encerrar") else { return }
        NSApp.terminate(nil)
    }
    @objc private func forceRefresh() {
        guard config.configured else { configureServer(firstRun: true); return }
        guard Secret.readTokens() != nil else {
            askedToSignIn = false
            offerSignIn("Você ainda não entrou", "É preciso entrar no \(config.oidc.installationName) para ver seus chamados.")
            return
        }
        refresh()
    }
    /// Vai para o navegador do sistema de propósito. A aplicação de página
    /// única do portal chama /_api/logout toda vez que carrega, encerrando a
    /// sessão em uso. Dentro do app isso derrubaria a sessão do monitor e
    /// exigiria novo login.
    @objc private func openPortal() {
        guard let url = URL(string: config.oidc.myRequestsURL), url.scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }
    @objc private func openTicket(_ sender: NSMenuItem) {
        // A URL vem na própria listagem; sem ela, cai no portal.
        guard let id = sender.representedObject as? String,
              let link = lastTickets.first(where: { $0.id == id })?.url,
              let url = URL(string: link), url.scheme == "https" else { openPortal(); return }
        portalWindow.open(url, title: "Chamado #\(id)")
    }
    @objc private func signIn() {
        // Uma janela de login por vez; cliques repetidos reaproveitam a aberta.
        if let loginWindow, loginWindow.focus() { return }
        let settings = config
        Task { @MainActor in
            do {
                let auth = AuthClient(config: settings.oidc)
                let request = try await auth.authorizationRequest()
                let window = LoginWindow()
                loginWindow = window
                let code = try await window.present(request)
                loginWindow = nil
                let tokens = try await auth.exchange(code: code, verifier: request.verifier)
                Secret.writeTokens(tokens)
                announceLogin = true
                refresh()
            } catch {
                loginWindow = nil
                if case LoginError.cancelled = error { return }
                stateMessage = "Erro: \(error.localizedDescription)"
                rebuildMenu()
                let alert = NSAlert()
                alert.messageText = "Não foi possível entrar"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "Entendi")
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }
    /// Avisa e pergunta uma vez, não a cada ciclo.
    private func offerSignIn(_ title: String, _ reason: String) {
        guard !askedToSignIn else { return }
        askedToSignIn = true
        menu.cancelTracking()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "\(reason) Quer entrar agora?"
        alert.addButton(withTitle: "Entrar")
        alert.addButton(withTitle: "Agora não")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { signIn() }
    }
    private func hasUsableCredential() -> Bool {
        guard let tokens = Secret.readTokens() else { return false }
        return tokens.accessValid || tokens.refreshValid
    }
    /// Autenticação sem interface. O refresh do SSO dura 1800s, bem menos que a
    /// sessão do navegador; depois de desligar a máquina, é isso que evita
    /// pedir login toda manhã.
    private func trySilentSignIn() async -> Bool {
        do {
            let auth = AuthClient(config: config.oidc)
            let request = try await auth.authorizationRequest(silent: true)
            let window = LoginWindow()
            loginWindow = window
            let code = try await window.present(request, silent: true)
            loginWindow = nil
            let tokens = try await auth.exchange(code: code, verifier: request.verifier)
            Secret.writeTokens(tokens)
            return true
        } catch {
            loginWindow = nil
            return false
        }
    }
    @objc private func signOut() {
        guard confirm("Sair da conta?",
                      "Você vai precisar entrar de novo para continuar acompanhando seus chamados. A tela de login abre em seguida.",
                      "Sair da conta") else { return }
        Secret.clearTokens()
        PortalWindow.clearSession()
        session = nil
        allTickets = []
        lastTickets = []
        totalCount = 0
        lastCheck = nil
        stateMessage = "Desconectado"
        askedToSignIn = false
        rebuildMenu()
        signIn()
    }
    /// Renova o token se necessário e reabre a sessão de cookie do portal.
    private func ensureSession(_ settings: CITSmartCore.Settings) async throws {
        let auth = AuthClient(config: settings.oidc)
        guard var tokens = Secret.readTokens() else { session = nil; throw MonitorError.unauthorized }
        if !tokens.accessValid {
            guard tokens.refreshValid else {
                Secret.clearTokens(); session = nil
                throw MonitorError.unauthorized
            }
            tokens = try await auth.refresh(tokens.refreshToken)
            Secret.writeTokens(tokens)
        }
        try await auth.openSession(accessToken: tokens.accessToken)
        session = try await auth.userLogged()
    }
    private func refresh() {
        guard !running else { return }
        let settings = config
        guard hasUsableCredential() else {
            // Sem credencial utilizável, tenta reconectar em silêncio antes de
            // declarar o estado. A sessão do SSO costuma durar mais que o refresh.
            session = nil
            allTickets = []
            lastTickets = []
            totalCount = 0
            stateMessage = "Reconectando…"
            rebuildMenu()
            Task { @MainActor in
                if await self.trySilentSignIn() {
                    self.refresh()
                } else {
                    self.stateMessage = "Não autenticado"
                    self.rebuildMenu()
                }
            }
            return
        }
        running = true
        stateMessage = "Consultando…"
        rebuildMenu()
        let storage = Store(directory: directory)
        Task {
            var expired = false
            do {
                try await ensureSession(settings)
                guard let requester = session?.id else { throw MonitorError.unauthorized }
                let before = await storage.load()
                let portal = PortalClient(config: settings.oidc, maxPages: settings.maxPages)
                let listing = try await portal.myRequests(requesterID: requester)
                let tickets = listing.tickets
                // A própria listagem traz data de alteração, anexos e mensagens;
                // não há chamada por chamado.
                var after = Snapshot(tickets: tickets, occurrenceSignatures: settings.checkOccurrences ? listing.signatures : [:], initialized: true)
                after.occurrenceSignatures = after.occurrenceSignatures.filter { tickets[$0.key] != nil }
                // O retrato guarda tudo; o filtro decide o que listar e o que avisar.
                let selected = Set(settings.statuses)
                let monitored: (Ticket) -> Bool = { ticket in
                    guard !selected.isEmpty else { return true }
                    guard let id = ticket.statusID else { return false }
                    return selected.contains(id)
                }
                let changes = Diff.changes(from: before, to: after).filter { change in
                    if monitored(change.ticket) { return true }
                    // Chamado que acabou de sair da faixa monitorada ainda avisa uma vez.
                    guard let previous = before.tickets[change.ticket.id] else { return false }
                    return monitored(previous)
                }
                try await storage.save(after)
                allTickets = Array(tickets.values)
                lastTickets = allTickets.filter(monitored)
                totalCount = tickets.count
                lastCheck = Date()
                stateMessage = nil
                askedToSignIn = false
                if announceLogin {
                    announceLogin = false
                    announceConnection()
                }
                if !changes.isEmpty {
                    unseen += changes.count
                    statusItem.button?.image = statusImage()
                }
                notify(changes)
            } catch {
                if case MonitorError.unauthorized = error {
                    session = nil
                    allTickets = []
                    lastTickets = []
                    stateMessage = "Sessão expirada"
                    expired = true
                } else {
                    stateMessage = "Erro: \(error.localizedDescription)"
                }
            }
            running = false
            rebuildMenu()
            // Fora do bloco de propósito: offerSignIn dispara nova consulta, e
            // com running ainda ligado ela seria descartada, deixando o menu
            // parado em "Consultando…".
            if expired {
                // Antes de incomodar, tenta reconectar sozinho.
                if await self.trySilentSignIn() {
                    self.refresh()
                } else {
                    self.offerSignIn("Não foi possível ver seus chamados", "Seu acesso expirou.")
                }
            }
        }
    }
    /// Login silencioso não dá retorno nenhum: o menu está fechado nessa hora.
    /// Por isso avisa e abre o menu com o resultado da primeira consulta.
    private func announceConnection() {
        let content = UNMutableNotificationContent()
        content.title = "Conectado ao \(config.oidc.installationName)"
        let quem = session.map { "Olá, \($0.name.split(separator: " ").first.map(String.init) ?? $0.name). " } ?? ""
        content.body = "\(quem)\(lastTickets.count) de \(totalCount) chamados sendo acompanhados."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        rebuildMenu()
        statusItem.button?.performClick(nil)
    }
    private func notify(_ changes: [Change]) {
        guard !changes.isEmpty else { return }
        // One notification per cycle, rather than a burst. Default no sound.
        let count = changes.count
        let content = UNMutableNotificationContent()
        content.title = count == 1 ? "CITSmart · #\(changes[0].ticket.id)" : "CITSmart · \(count) atualizações"
        content.body = count == 1 ? "\(changes[0].ticket.title): \(changes[0].message)" : changes.prefix(3).map { "#\($0.ticket.id): \($0.message)" }.joined(separator: " · ")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }
}
@main struct WatchApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = Controller()
        app.delegate = delegate
        app.run()
        _ = delegate
    }
}
#else
@main struct UnsupportedPlatform {
    static func main() { print("CITSmartMac: execute este binário no macOS 13 ou superior") }
}
#endif
