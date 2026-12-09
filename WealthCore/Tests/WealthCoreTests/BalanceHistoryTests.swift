import Foundation
import Testing

@testable import WealthCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private let day1 = "2026-12-07T09:00:00+00:00"

/// An in-memory copy of what the phone holds, to start a pull from.
private func stored(cursor: Int, _ rows: [BalanceObservation]) -> StoredBalanceHistory {
    StoredBalanceHistory(cursor: cursor, rows: rows)
}

@Suite("GET /api/balances/history: request and decoding")
struct BalanceHistoryRouteTests {
    @Test("after and limit go in the query; limit is clamped to 1...5000 and a negative cursor to 0")
    func query() async throws {
        let empty = historyPage([], next: 0)
        let transport = HistoryTransport([empty, empty, empty])
        let client = transport.client()
        _ = try await client.balanceHistory(after: 42, limit: 1000)
        _ = try await client.balanceHistory(after: -3, limit: 9000)
        _ = try await client.balanceHistory(after: 0, limit: 0)
        #expect(
            transport.requests.map { "\($0.method) \($0.url.absoluteString)" } == [
                "GET https://wealth.example.com/api/balances/history?after=42&limit=1000",
                "GET https://wealth.example.com/api/balances/history?after=0&limit=5000",
                "GET https://wealth.example.com/api/balances/history?after=0&limit=1",
            ])
    }

    @Test("decodes rows, cursor, more and latest; null columns and unknown fields are tolerated")
    func decoding() async throws {
        let transport = HistoryTransport([.success(HTTPReply(status: 200, body: try fixture("balance-history")))])
        let page = try await transport.client().balanceHistory(after: 0, limit: 1000)
        #expect(page.next == 3 && page.more && page.latest == 7)
        #expect(page.rows.map(\.seq) == [1, 2, 3])
        #expect(page.rows[0].idAccount == 11 && page.rows[0].balance == Decimal(string: "1234.57"))
        #expect(page.rows[0].observedAt == "2026-12-07T09:14:03.123456+00:00")
        #expect(page.rows[1].type == "loan" && page.rows[1].balance == -150_000)
        #expect(page.rows[2].balance == nil && page.rows[2].currency == nil && page.rows[2].type == nil)
        #expect(page.rows[2].disabled && !page.rows[0].disabled)
    }

    @Test("a backend from before `latest` still decodes; a row without `disabled` counts as enabled")
    func olderBackend() async throws {
        let body = #"{"rows": [{"seq": 1, "id_account": 4, "observed_at": "\#(day1)"}], "next": 1, "more": false}"#
        let transport = HistoryTransport([.success(HTTPReply(status: 200, body: Data(body.utf8)))])
        let page = try await transport.client().balanceHistory(after: 0, limit: 10)
        #expect(page.latest == nil && page.rows.first?.disabled == false)
    }

    @Test("a backend without the endpoint answers 404, typed with the route")
    func missingEndpoint() async {
        let transport = HistoryTransport([.success(HTTPReply(status: 404, body: Data("Not Found".utf8)))])
        await #expect(throws: APIError.server(route: "/api/balances/history", status: 404)) {
            try await transport.client().balanceHistory(after: 0, limit: 10)
        }
    }
}

@Suite("Balance history: incremental pull")
struct BalanceHistorySyncTests {
    private let a = observation(1, at: day1, 100)
    private let b = observation(2, at: day1, 200)
    private let c = observation(3, at: day1, 300)

    @Test("the first pull starts at 0 and follows `more` page by page with the cursor of each reply")
    func pages() async throws {
        let transport = HistoryTransport([
            historyPage([a, b], next: 2, more: true, latest: 3), historyPage([c], next: 3, latest: 3),
        ])
        var state = StoredBalanceHistory.empty
        try await BalanceHistorySync.pull(transport.client(), into: &state, pageSize: 2)
        #expect(transport.queries == ["after=0&limit=2", "after=2&limit=2"])
        #expect(state == stored(cursor: 3, [a, b, c]))
    }

    @Test("a later pull asks only for what is above the stored cursor and appends it")
    func incremental() async throws {
        let transport = HistoryTransport([historyPage([c], next: 3, latest: 3)])
        var state = stored(cursor: 2, [a, b])
        try await BalanceHistorySync.pull(transport.client(), into: &state)
        #expect(transport.queries == ["after=2&limit=1000"])
        #expect(state == stored(cursor: 3, [a, b, c]))
    }

    @Test("nothing new: rows and cursor stay as they are")
    func nothingNew() async throws {
        let transport = HistoryTransport([historyPage([], next: 2, latest: 2)])
        var state = stored(cursor: 2, [a, b])
        try await BalanceHistorySync.pull(transport.client(), into: &state)
        #expect(state == stored(cursor: 2, [a, b]))
    }

    @Test("a cursor above `latest` means a restored database: the rows are replaced by a pull from 0")
    func restoredDatabase() async throws {
        let restored = observation(1, at: day1, 999)
        let transport = HistoryTransport([
            historyPage([], next: 3, latest: 1), historyPage([restored], next: 1, latest: 1),
        ])
        var state = stored(cursor: 3, [a, b, c])
        try await BalanceHistorySync.pull(transport.client(), into: &state)
        #expect(transport.queries == ["after=3&limit=1000", "after=0&limit=1000"])
        #expect(state == stored(cursor: 1, [restored]))
    }

    @Test("a restored and empty database empties the phone too")
    func restoredEmpty() async throws {
        let transport = HistoryTransport([historyPage([], next: 3, latest: 0), historyPage([], next: 0, latest: 0)])
        var state = stored(cursor: 3, [a, b, c])
        try await BalanceHistorySync.pull(transport.client(), into: &state)
        #expect(state == .empty)
    }

    @Test("a restored database whose new pull fails keeps the rows of the phone until a pull from 0 succeeds")
    func restoredThenUnreachable() async {
        let transport = HistoryTransport([historyPage([], next: 3, latest: 1), .failure(.unreachable)])
        var state = stored(cursor: 3, [a, b, c])
        await #expect(throws: APIError.unreachable) {
            try await BalanceHistorySync.pull(transport.client(), into: &state)
        }
        #expect(state == stored(cursor: 3, [a, b, c]))
    }

    @Test("a restored database whose new pull fails after a first page shows no half history: the rows stay")
    func restoredThenFailureMidway() async {
        let restored = observation(1, at: day1, 999)
        let transport = HistoryTransport([
            historyPage([], next: 3, latest: 2), historyPage([restored], next: 1, more: true, latest: 2),
            .failure(.unreachable),
        ])
        var state = stored(cursor: 3, [a, b, c])
        await #expect(throws: APIError.unreachable) {
            try await BalanceHistorySync.pull(transport.client(), into: &state, pageSize: 1)
        }
        #expect(state == stored(cursor: 3, [a, b, c]))
    }

    @Test("a failure in the middle keeps the pages already pulled, so the next pull resumes there")
    func failureMidway() async {
        let transport = HistoryTransport([historyPage([a, b], next: 2, more: true, latest: 3), .failure(.timedOut)])
        var state = StoredBalanceHistory.empty
        await #expect(throws: APIError.timedOut) {
            try await BalanceHistorySync.pull(transport.client(), into: &state, pageSize: 2)
        }
        #expect(state == stored(cursor: 2, [a, b]))
    }

    @Test("rows at or below the cursor are not stored twice")
    func duplicates() async throws {
        let transport = HistoryTransport([historyPage([b, c], next: 3, latest: 3)])
        var state = stored(cursor: 2, [a, b])
        try await BalanceHistorySync.pull(transport.client(), into: &state)
        #expect(state.rows.map(\.seq) == [1, 2, 3])
    }

    @Test("`more` without a cursor that moves is a bad response, not an endless loop")
    func stuckCursor() async {
        let stuck = historyPage([], next: 2, more: true, latest: 9)
        let transport = HistoryTransport([stuck, stuck, stuck])
        var state = stored(cursor: 2, [a, b])
        await #expect(throws: APIError.badResponse(route: "/api/balances/history")) {
            try await BalanceHistorySync.pull(transport.client(), into: &state)
        }
        #expect(transport.requests.count == 1)
        #expect(state == stored(cursor: 2, [a, b]))
    }

    @Test("a cursor that goes backwards without a `latest` to explain it is a bad response; nothing moves")
    func cursorBackwards() async {
        let transport = HistoryTransport([historyPage([], next: 1), historyPage([], next: 1, latest: 9)])
        var state = stored(cursor: 2, [a, b])
        await #expect(throws: APIError.badResponse(route: "/api/balances/history")) {
            try await BalanceHistorySync.pull(transport.client(), into: &state)
        }
        #expect(state == stored(cursor: 2, [a, b]))
        await #expect(throws: APIError.badResponse(route: "/api/balances/history")) {
            try await BalanceHistorySync.pull(transport.client(), into: &state)
        }
        #expect(state == stored(cursor: 2, [a, b]))
    }

    @Test("a restored database that still claims a `latest` below 0 is a bad response, not an endless loop")
    func restartOnce() async {
        let odd = historyPage([], next: 0, latest: -1)
        let transport = HistoryTransport([odd, odd, odd])
        var state = stored(cursor: 2, [a, b])
        await #expect(throws: APIError.badResponse(route: "/api/balances/history")) {
            try await BalanceHistorySync.pull(transport.client(), into: &state)
        }
        #expect(transport.requests.count == 2)
        #expect(state == stored(cursor: 2, [a, b]))
    }
}

@Suite("Balance history: file on the phone")
struct BalanceHistoryStoreTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("wealthcore-tests-\(UUID().uuidString)")
    }

    @Test("what is saved is read back, amounts to the cent")
    func roundTrip() throws {
        let store = FileBalanceHistoryStore(directory: directory())
        defer { store.clear() }
        let value = StoredBalanceHistory(
            cursor: 2,
            rows: [
                observation(1, at: day1, Decimal(string: "1234.57")),
                observation(2, account: 9, at: day1, nil, currency: nil, type: nil, disabled: true),
            ])
        store.save(value)
        #expect(store.load() == value)
        #expect(FileBalanceHistoryStore(directory: store.fileURL.deletingLastPathComponent()).load() == value)
    }

    @Test("no file is an empty history")
    func missing() {
        #expect(FileBalanceHistoryStore(directory: directory()).load() == .empty)
    }

    @Test("a corrupt file is an empty history and is removed")
    func corrupt() throws {
        let store = FileBalanceHistoryStore(directory: directory())
        try FileManager.default.createDirectory(
            at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: store.fileURL)
        #expect(store.load() == .empty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("a file written by a later version (unknown fields, another version number) is still read")
    func laterVersion() throws {
        let store = FileBalanceHistoryStore(directory: directory())
        defer { store.clear() }
        try FileManager.default.createDirectory(
            at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = """
            {"version": 2, "cursor": 1, "pulled_at": "2027-01-01T00:00:00Z",
             "rows": [{"seq": 1, "id_account": 1, "observed_at": "\(day1)", "balance": 5, "owner": "me"}]}
            """
        try Data(json.utf8).write(to: store.fileURL)
        let expected = observation(1, at: day1, 5, currency: nil, type: nil)
        #expect(store.load() == StoredBalanceHistory(cursor: 1, rows: [expected]))
    }

    @Test("the history goes with the certificate only when the Keychain says there is none")
    func wipedWithTheCertificate() {
        let value = StoredBalanceHistory(cursor: 1, rows: [observation(1, at: day1, 1)])
        let store = FileBalanceHistoryStore(directory: directory())
        defer { store.clear() }
        store.save(value)
        store.clearIfNoCertificate(.present)
        #expect(store.load() == value)
        // Locked phone, Keychain error: the certificate may well be there, the history stays.
        store.clearIfNoCertificate(.unknown)
        #expect(store.load() == value)
        store.clearIfNoCertificate(.absent)
        #expect(store.load() == .empty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("clear removes the file")
    func clear() {
        let store = FileBalanceHistoryStore(directory: directory())
        store.save(StoredBalanceHistory(cursor: 1, rows: [observation(1, at: day1, 1)]))
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        store.clear()
        #expect(store.load() == .empty)
    }
}
