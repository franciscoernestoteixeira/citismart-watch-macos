import Foundation
import XCTest
@testable import CITSmartCore
final class CoreTests: XCTestCase {
    func testFirstSyncSilent() {
        let t = Ticket(id: "123", title: "Firewall", status: "Em andamento")
        XCTAssertTrue(Diff.changes(from: Snapshot(), to: Snapshot(tickets: ["123": t], initialized: true)).isEmpty)
    }
    func testCreatedAndStatusAndOccurrence() {
        let a = Ticket(id: "123", title: "Firewall", status: "Em andamento")
        let b = Ticket(id: "123", title: "Firewall", status: "Resolvida")
        let c = Ticket(id: "456", title: "Banco", status: "Em andamento")
        let old = Snapshot(tickets: ["123": a], occurrenceSignatures: ["123": "1"], initialized: true)
        let new = Snapshot(tickets: ["123": b, "456": c], occurrenceSignatures: ["123": "1|2"], initialized: true)
        XCTAssertEqual(Diff.changes(from: old, to: new).map(\.type), ["status", "occurrence", "created"])
    }
    func testParseMyRequests() throws {
        let payload = #"""
        {"lastPage":2,"requests":[{"id":2019448,"idStatus":6,"servico":"Firewall","tarefa":"Atender Solicitação","dataHoraSolicitacaoStr":"24/11/2026 15:39","dtLastModification":"2026-11-24 19:47:50 PM BRT","requestTrackingCount":0,"qtdeMensagens":0,"qtdeAnexos":2,"linkSolicitacaoServico":"<a href=\"https://demandasdatasus.saude.gov.br/citsmart/pages/serviceRequestIncident/serviceRequestIncident.load#/request?idRequest=2019448&view=true\" style=\"text-decoration:none\">2019448</a>"}]}
        """#
        let result = try JSONParser.requests(Data(payload.utf8))
        XCTAssertEqual(result.lastPage, 2)
        XCTAssertEqual(result.tickets.first?.id, "2019448")
        XCTAssertEqual(result.tickets.first?.title, "Firewall")
        XCTAssertEqual(result.tickets.first?.status, "Fechada")
        XCTAssertEqual(result.tickets.first?.statusID, 6)
        XCTAssertEqual(result.tickets.first?.url, "https://demandasdatasus.saude.gov.br/citsmart/pages/serviceRequestIncident/serviceRequestIncident.load#/request?idRequest=2019448&view=true")
        XCTAssertEqual(result.signatures["2019448"], "2026-11-24 19:47:50 PM BRT|0|0|2")
    }
    func testMalformedFailsClosed() { XCTAssertThrowsError(try JSONParser.requests(Data(#"{"anything":42}"#.utf8))) }
}
