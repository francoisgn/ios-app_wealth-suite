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
        #expect(
            summary.netWorth == [
                "EUR": Decimal(string: "1234.57")!, "USD": 120, "?": Decimal(string: "0.07")!,
            ])
        #expect(summary.accounts == 4)
        #expect(summary.lastWebhookAt == "2026-12-06T22:15:03.123456+00:00")
        #expect(summary.connections.map(\.id) == [7, 8, 9])
        #expect(summary.connections.map(\.connector) == ["Banque Test", "Courtier Test", nil])
        #expect(summary.connections.map(\.lastUpdate) == ["2026-12-06 22:15:00", nil, "2026-12-05 08:00:00"])
    }

    @Test("a state alone or an error alone flags the connection; unknown fields are ignored")
    func connectionState() throws {
        let summary = try Summary.decode(fixture("summary"))
        #expect(summary.connections.map(\.needsAttention) == [false, true, true])
        #expect(summary.connections[1].state == "SCARequired")
        #expect(summary.connections[2].error == "wrongpass")
    }

    @Test("an empty backend (no webhook yet) decodes")
    func emptyBackend() throws {
        let json = #"{"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": []}"#
        let summary = try Summary.decode(Data(json.utf8))
        #expect(summary.netWorth.isEmpty)
        #expect(summary.lastWebhookAt == nil)
    }
}

@Suite("Connection.syncing (#109, decision banks.syncing)")
struct SyncingFlagTests {
    private func decode(_ item: String) throws -> Connection {
        let json = #"{"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": [\#(item)]}"#
        return try #require(Summary.decode(Data(json.utf8)).connections.first)
    }

    @Test("the optional syncing flag decodes; absent, false and null mean not syncing (older backend)")
    func decodes() throws {
        #expect(try decode(#"{"id": 1, "syncing": true, "last_update": null}"#).syncing)
        #expect(try !decode(#"{"id": 1, "syncing": false}"#).syncing)
        #expect(try !decode(#"{"id": 1, "syncing": null}"#).syncing)
        #expect(try !decode(#"{"id": 1, "connector": "Bank", "state": null}"#).syncing)
    }

    @Test("a syncing connection is not one that needs attention, whatever its Powens state says")
    func notAttention() throws {
        let item = try decode(#"{"id": 1, "state": "SCARequired", "syncing": true}"#)
        #expect(item.state == "SCARequired")
        #expect(!item.needsAttention)
        #expect(item.status == nil)
        #expect(try decode(#"{"id": 1, "state": "SCARequired"}"#).needsAttention)
    }
}

@Suite("Connection.needsAttention (Powens ConnectionState)")
struct NeedsAttentionTests {
    private func connection(state: String?, error: String? = nil) -> Connection {
        Connection(id: 1, connector: nil, state: state, error: error, lastUpdate: nil)
    }

    // https://docs.powens.com/api-reference/user-connections/connections.md#connectionstate-values
    @Test(
        "states that wait for the user",
        arguments: [
            "SCARequired", "webauthRequired", "additionalInformationNeeded", "decoupled", "actionNeeded",
            "passwordExpired", "wrongpass",
        ])
    func userActionStates(state: String) {
        #expect(connection(state: state).needsAttention)
        #expect(connection(state: nil, error: state).needsAttention)
    }

    @Test(
        "states the user cannot resolve",
        arguments: ["validating", "rateLimiting", "websiteUnavailable", "bug", "notSupported"])
    func nonActionStates(state: String) {
        #expect(!connection(state: state).needsAttention)
        #expect(!connection(state: nil, error: state).needsAttention)
    }

    @Test("null, empty and unknown values do not flag the connection")
    func nullEmptyUnknown() {
        #expect(!connection(state: nil).needsAttention)
        #expect(!connection(state: "").needsAttention)
        #expect(!connection(state: "someFutureState").needsAttention)
    }

    @Test("the value is matched case-insensitively (the docs write both wrongpass and wrongPass)")
    func caseInsensitive() {
        #expect(connection(state: "wrongPass").needsAttention)
    }
}
