import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct Ticket: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let status: String
    public let task: String
    public let created: String
    /// URL de detalhe informada pelo próprio portal na listagem.
    public let url: String?
    /// idStatus do portal, usado pelo filtro de situações.
    public let statusID: Int?
    public init(id: String, title: String, status: String, task: String = "", created: String = "", url: String? = nil, statusID: Int? = nil) {
        self.id = id; self.title = title; self.status = status; self.task = task; self.created = created; self.url = url; self.statusID = statusID
    }
}
public struct Change: Sendable {
    public let ticket: Ticket
    public let type: String
    public let message: String
    public init(ticket: Ticket, type: String, message: String) {
        self.ticket = ticket; self.type = type; self.message = message
    }
}
public struct Snapshot: Codable, Sendable {
    public var tickets: [String: Ticket]
    public var occurrenceSignatures: [String: String]
    public var initialized: Bool
    public init(tickets: [String: Ticket] = [:], occurrenceSignatures: [String: String] = [:], initialized: Bool = false) {
        self.tickets = tickets; self.occurrenceSignatures = occurrenceSignatures; self.initialized = initialized
    }
}
public enum MonitorError: LocalizedError {
    case malformed, unauthorized, status(Int), pagination
    public var errorDescription: String? {
        switch self {
        case .malformed: return "Resposta inesperada do CITSmart; estado anterior preservado"
        case .unauthorized: return "Autenticação inválida ou expirada (HTTP 401/403)"
        case .status(let s): return "Erro HTTP \(s)"
        case .pagination: return "Limite de paginação atingido; estado preservado"
        }
    }
}
public enum Diff {
    public static func changes(from old: Snapshot, to new: Snapshot) -> [Change] {
        guard old.initialized else { return [] }
        var output = [Change]()
        for (id, ticket) in new.tickets.sorted(by: { $0.key < $1.key }) {
            if let previous = old.tickets[id] {
                if previous.status != ticket.status {
                    output.append(Change(ticket: ticket, type: "status", message: "\(previous.status) -> \(ticket.status)"))
                }
                if let oldSignature = old.occurrenceSignatures[id], let newSignature = new.occurrenceSignatures[id], oldSignature != newSignature {
                    output.append(Change(ticket: ticket, type: "occurrence", message: "Nova movimentação ou comentário"))
                }
            } else {
                output.append(Change(ticket: ticket, type: "created", message: "Novo chamado encontrado"))
            }
        }
        return output
    }
}
public struct Settings: Codable {
    public var oidc = OIDCConfig()
    /// Falso até alguém confirmar o servidor na primeira execução.
    public var configured = false
    public var checkOccurrences = true
    public var maxPages = 30
    /// Situações monitoradas, por id. Vazio significa todas.
    /// O padrão cobre o que ainda pode se mover: em andamento, suspensa e reaberta.
    public var statuses: [Int] = [1, 2, 5]
    /// Quantos chamados aparecem no menu. O resto fica no portal.
    public var maxMenuItems = 10
    /// Intervalo da consulta, em minutos. Limitado a 25 para a sessão não expirar.
    public var pollMinutes = 15
    public var pollInterval: TimeInterval { TimeInterval(min(25, max(1, pollMinutes)) * 60) }
    public init() {}
    /// Decodificação tolerante: campo novo não descarta o que já estava salvo.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let padrao = Settings()
        oidc = try c.decodeIfPresent(OIDCConfig.self, forKey: .oidc) ?? padrao.oidc
        configured = try c.decodeIfPresent(Bool.self, forKey: .configured) ?? padrao.configured
        checkOccurrences = try c.decodeIfPresent(Bool.self, forKey: .checkOccurrences) ?? padrao.checkOccurrences
        maxPages = try c.decodeIfPresent(Int.self, forKey: .maxPages) ?? padrao.maxPages
        statuses = try c.decodeIfPresent([Int].self, forKey: .statuses) ?? padrao.statuses
        maxMenuItems = try c.decodeIfPresent(Int.self, forKey: .maxMenuItems) ?? padrao.maxMenuItems
        pollMinutes = try c.decodeIfPresent(Int.self, forKey: .pollMinutes) ?? padrao.pollMinutes
    }
}
public actor Store {
    let directory: URL
    let file: URL
    public init(directory: URL) { self.directory = directory; self.file = directory.appendingPathComponent("snapshot.json") }
    public func load() -> Snapshot {
        guard let d = try? Data(contentsOf: file), let snapshot = try? JSONDecoder().decode(Snapshot.self, from: d) else { return Snapshot() }
        return snapshot
    }
    public func save(_ state: Snapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let d = try JSONEncoder().encode(state)
        try d.write(to: file, options: .atomic)
        #if !os(Windows)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #endif
    }
}
