import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Situações da solicitação, conforme experienceCenterRequests/getStatusFilter.
public enum RequestStatus {
    /// Pares id/rótulo na ordem em que o filtro do portal os devolve.
    public static let all: [(id: Int, label: String)] = [
        (1, "Em andamento"), (5, "Reaberta"), (2, "Suspensa"),
        (4, "Resolvida"), (6, "Fechada"), (3, "Cancelada")
    ]
    public static func label(_ id: Int?) -> String {
        guard let id, let found = all.first(where: { $0.id == id }) else { return "Sem situação" }
        return found.label
    }
}

public enum JSONParser {
    /// Resposta de experienceCenterRequests/listMyRequests.
    /// A assinatura de mudança sai da própria listagem: as ocorrências do portal
    /// voltam como HTML renderizado, não como dados.
    static func requests(_ data: Data) throws -> (tickets: [Ticket], lastPage: Int?, signatures: [String: String]) {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["requests"] as? [[String: Any]] else { throw MonitorError.malformed }
        var tickets: [Ticket] = []
        var signatures: [String: String] = [:]
        for raw in rows {
            func text(_ key: String) -> String {
                guard let value = raw[key], !(value is NSNull) else { return "" }
                if let number = value as? NSNumber { return number.stringValue }
                return String(describing: value)
            }
            let identifier = text("id")
            guard !identifier.isEmpty else { throw MonitorError.malformed }
            let statusID = (raw["idStatus"] as? NSNumber)?.intValue
            let title = text("servico").isEmpty ? text("serviceName") : text("servico")
            tickets.append(Ticket(
                id: identifier,
                title: title,
                status: RequestStatus.label(statusID),
                task: text("tarefa"),
                created: text("dataHoraSolicitacaoStr"),
                url: href(text("linkSolicitacaoServico")),
                statusID: statusID
            ))
            signatures[identifier] = [text("dtLastModification"), text("requestTrackingCount"), text("qtdeMensagens"), text("qtdeAnexos")].joined(separator: "|")
        }
        return (tickets, (root["lastPage"] as? NSNumber)?.intValue, signatures)
    }

    /// Extrai o href da âncora que o portal devolve em linkSolicitacaoServico.
    /// Sem âncora não há URL: nenhuma rota é montada por conta própria.
    static func href(_ anchor: String) -> String? {
        guard let open = anchor.range(of: "href=\"") else { return nil }
        let rest = anchor[open.upperBound...]
        guard let close = rest.range(of: "\"") else { return nil }
        let value = String(rest[..<close.lowerBound])
        return value.hasPrefix("https://") ? value : nil
    }
}

/// Cliente das rotas citajax do portal, autenticado pela sessão de cookie.
public actor PortalClient {
    let config: OIDCConfig
    let maxPages: Int
    public init(config: OIDCConfig = OIDCConfig(), maxPages: Int = 30) {
        self.config = config
        self.maxPages = max(1, maxPages)
    }

    /// Traz todas as situações: o filtro é aplicado na comparação, não na consulta,
    /// para não perder a transição de um chamado que sai da faixa monitorada.
    public func myRequests(requesterID: Int) async throws -> (tickets: [String: Ticket], signatures: [String: String]) {
        var tickets: [String: Ticket] = [:]
        var signatures: [String: String] = [:]
        for page in 1...maxPages {
            let body: [String: Any] = [
                "object": [
                    "paginaSelecionada": page,
                    "idSolicitacao": NSNull(),
                    "idSolicitante": requesterID,
                    "idStatus": NSNull(),
                    "ordenarPor": "dataHoraLimiteCriacao",
                    "direcaoOrdem": "DESC",
                    "tamanhoDescricaoNaListagem": 50,
                    "descricaoNaoFormatada": true
                ],
                "realUrl": "/citsmart/experienceCenterRequests/experienceCenterRequests.load"
            ]
            let data = try await post("/citsmart/rest/citajax/experienceCenterRequests/listMyRequests", body: body)
            let decoded = try JSONParser.requests(data)
            for ticket in decoded.tickets { tickets[ticket.id] = ticket }
            signatures.merge(decoded.signatures) { _, new in new }
            if decoded.tickets.isEmpty { return (tickets, signatures) }
            if let last = decoded.lastPage, page >= last { return (tickets, signatures) }
        }
        throw MonitorError.pagination
    }

    private func post(_ path: String, body: [String: Any]) async throws -> Data {
        guard let url = URL(string: config.portalBaseURL + path), url.scheme == "https" else { throw MonitorError.malformed }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(config.portalBaseURL, forHTTPHeaderField: "Origin")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let code = (response as? HTTPURLResponse)?.statusCode else { throw MonitorError.malformed }
        if code == 401 || code == 403 { throw MonitorError.unauthorized }
        guard (200..<300).contains(code) else { throw MonitorError.status(code) }
        return data
    }
}
