import Foundation
import Testing
@testable import WealthCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Suite("GET /api/summary")
struct SummaryTests {
    @Test("decodes the backend summary, net worth per currency")
    func decodesSummary() throws {
        let summary = try Summary.decode(fixture("summary"))
        #expect(summary.netWorth == ["EUR": Decimal(string: "6234.5")!, "USD": 120])
        #expect(summary.accounts == 3)
        #expect(summary.lastWebhookAt == "2026-12-06T22:15:03+00:00")
        #expect(summary.connections.map(\.connector) == ["Banque Test", "Courtier Test"])
    }

    @Test("a connection in error is flagged, unknown fields are ignored")
    func connectionState() throws {
        let summary = try Summary.decode(fixture("summary"))
        #expect(summary.connections[0].needsAttention == false)
        #expect(summary.connections[1].needsAttention == true)
    }

    @Test("an empty backend (no webhook yet) decodes")
    func emptyBackend() throws {
        let json = #"{"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": []}"#
        let summary = try Summary.decode(Data(json.utf8))
        #expect(summary.netWorth.isEmpty)
        #expect(summary.lastWebhookAt == nil)
    }
}
