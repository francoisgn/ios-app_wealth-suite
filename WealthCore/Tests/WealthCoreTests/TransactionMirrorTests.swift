import Foundation
import Testing

@testable import WealthCore

private func change(
    _ seq: Int, _ id: Int, date: String? = "2026-11-10", value: Decimal? = -10, deleted: Bool = false,
    account: Int = 1
) -> TransactionChange {
    TransactionChange(
        seq: seq, id: id, idAccount: account, date: deleted ? nil : date, value: deleted ? nil : value,
        wording: deleted ? nil : "X\(id)", deleted: deleted)
}

private func page(_ rows: [TransactionChange], next: Int? = nil, more: Bool = false, latest: Int? = nil)
    -> TransactionFeedPage
{
    let last = rows.last?.seq ?? 0
    return TransactionFeedPage(rows: rows, next: next ?? last, more: more, latest: latest ?? max(last, next ?? 0))
}

/// Serves scripted pages by cursor; records the cursors asked.
private final class Feed: @unchecked Sendable {
    var pages: [Int: TransactionFeedPage]
    var asked: [Int] = []
    var failAt: Int?

    init(_ pages: [Int: TransactionFeedPage]) { self.pages = pages }

    func fetch(_ after: Int) async throws(APIError) -> TransactionFeedPage {
        asked.append(after)
        if after == failAt { throw .unreachable }
        return pages[after] ?? TransactionFeedPage(rows: [], next: after, more: false, latest: after)
    }
}

@Suite("Transaction mirror (#57): the phone's copy, pulled from the backend feed")
struct TransactionMirrorTests {
    @Test("the feed page decodes, tolerant of unknown fields and missing values")
    func decoding() throws {
        let json = #"""
            {"rows": [
              {"seq": 1, "id": 100, "id_account": 11, "date": "2026-12-01", "value": -12.3, "wording": "B",
               "deleted": false, "future": 1},
              {"seq": 2, "id": 101, "id_account": 11, "date": null, "value": null, "wording": null, "deleted": true}
            ], "next": 2, "more": false, "latest": 2}
            """#
        let got = try JSONDecoder().decode(TransactionFeedPage.self, from: Data(json.utf8))
        #expect(got.rows.count == 2)
        #expect(got.rows[0].value == Decimal(string: "-12.3"))
        #expect(got.rows[1].deleted)
        #expect(got.next == 2 && !got.more && got.latest == 2)
        let noDeleted = #"{"seq": 3, "id": 7, "id_account": 1}"#
        #expect(try JSONDecoder().decode(TransactionChange.self, from: Data(noDeleted.utf8)).deleted == false)
    }

    @Test("pages are applied in order: insert, change, tombstone; the cursor follows")
    func applies() async throws {
        let feed = Feed([
            0: page([change(1, 100), change(2, 101)], more: true, latest: 4),
            2: page([change(3, 100, value: -11), change(4, 101, deleted: true)], latest: 4),
        ])
        var mirror = TransactionMirror()
        try await mirror.pull(feed.fetch)
        #expect(feed.asked == [0, 2])
        #expect(mirror.cursor == 4)
        #expect(mirror.transactions.map(\.id) == [100])
        #expect(mirror.transactions.first?.value == -11)
    }

    @Test("transactions come out latest first, as /api/transactions")
    func order() async throws {
        let feed = Feed([
            0: page([
                change(1, 5, date: "2026-11-02"), change(2, 9, date: "2026-11-01"), change(3, 7, date: "2026-11-02"),
            ])
        ])
        var mirror = TransactionMirror()
        try await mirror.pull(feed.fetch)
        #expect(mirror.transactions.map(\.id) == [7, 5, 9])
    }

    @Test("rows dated before the window start are not kept; undated rows are")
    func window() async throws {
        let feed = Feed([
            0: page([change(1, 1, date: "2025-10-31"), change(2, 2, date: "2025-11-01"), change(3, 3, date: nil)])
        ])
        var mirror = TransactionMirror(keepFrom: LocalDay(iso: "2025-11-01"))
        try await mirror.pull(feed.fetch)
        #expect(Set(mirror.transactions.map(\.id)) == [2, 3])
        #expect(mirror.cursor == 3)
    }

    @Test("a later window start prunes at once; an earlier one starts again from 0")
    func windowMoves() async throws {
        let rows = [change(1, 1, date: "2025-06-01"), change(2, 2, date: "2025-12-01")]
        let feed = Feed([0: page(rows)])
        var mirror = TransactionMirror(keepFrom: LocalDay(iso: "2025-01-01"))
        try await mirror.pull(feed.fetch)
        mirror.setWindow(from: LocalDay(iso: "2025-07-01"))
        #expect(mirror.transactions.map(\.id) == [2])
        #expect(mirror.cursor == 2)
        mirror.setWindow(from: LocalDay(iso: "2025-01-01"))
        #expect(mirror.cursor == 0)
        #expect(mirror.transactions.isEmpty)
        try await mirror.pull(feed.fetch)
        #expect(mirror.transactions.map(\.id) == [2, 1])
        mirror.setWindow(from: nil)
        #expect(mirror.cursor == 0)
    }

    @Test("a backend restored from an older copy (latest below the cursor) is pulled again from 0")
    func restored() async throws {
        let feed = Feed([0: page([change(1, 1), change(2, 2)])])
        var mirror = TransactionMirror()
        try await mirror.pull(feed.fetch)
        feed.pages = [
            2: TransactionFeedPage(rows: [], next: 2, more: false, latest: 1),
            0: page([change(1, 1)]),
        ]
        feed.asked = []
        try await mirror.pull(feed.fetch)
        #expect(feed.asked == [2, 0])
        #expect(mirror.transactions.map(\.id) == [1])
        #expect(mirror.cursor == 1)
    }

    @Test("a backend that looks restored twice in one pull, or sends a negative cursor, is a bad response")
    func restoredTwice() async {
        let feed = Feed([
            5: TransactionFeedPage(rows: [], next: 5, more: false, latest: 1),
            0: TransactionFeedPage(rows: [], next: 0, more: false, latest: -1),
        ])
        var mirror = TransactionMirror(cursor: 5)
        await #expect(throws: APIError.badResponse(route: "/api/transactions/feed")) {
            try await mirror.pull(feed.fetch)
        }
        #expect(feed.asked == [5, 0])
        let again = Feed([
            5: TransactionFeedPage(rows: [], next: 5, more: true, latest: 1),
            0: TransactionFeedPage(rows: [change(1, 1)], next: 1, more: true, latest: 1),
            1: TransactionFeedPage(rows: [], next: 1, more: false, latest: 0),
        ])
        var other = TransactionMirror(cursor: 5)
        await #expect(throws: APIError.badResponse(route: "/api/transactions/feed")) {
            try await other.pull(again.fetch)
        }
        #expect(again.asked == [5, 0, 1])
    }

    @Test("a page whose cursor runs past latest is a bad response")
    func pastLatest() async {
        let feed = Feed([0: TransactionFeedPage(rows: [change(1, 1)], next: 5, more: false, latest: 1)])
        var mirror = TransactionMirror(cursor: 0)
        await #expect(throws: APIError.badResponse(route: "/api/transactions/feed")) {
            try await mirror.pull(feed.fetch)
        }
        #expect(mirror.cursor == 0)
        #expect(mirror.transactions.isEmpty)
    }

    @Test(
        "a page with rows at or before the cursor, past its next, or out of order is a bad response",
        arguments: [
            TransactionFeedPage(rows: [change(2, 1)], next: 3, more: false, latest: 3),  // seq 2 = the cursor
            TransactionFeedPage(rows: [change(4, 1)], next: 3, more: false, latest: 4),  // past next
            TransactionFeedPage(rows: [change(4, 1), change(3, 2)], next: 4, more: false, latest: 4),  // order
            TransactionFeedPage(rows: [], next: -1, more: false, latest: 4),  // negative cursor
        ])
    func badRows(bad: TransactionFeedPage) async {
        let feed = Feed([2: bad])
        var mirror = TransactionMirror(cursor: 2)
        await #expect(throws: APIError.badResponse(route: "/api/transactions/feed")) {
            try await mirror.pull(feed.fetch)
        }
        #expect(mirror.cursor == 2)
    }

    @Test("a page that does not move forward while more is true is a bad response, not an endless loop")
    func stuck() async {
        let feed = Feed([0: TransactionFeedPage(rows: [], next: 0, more: true, latest: 9)])
        var mirror = TransactionMirror()
        await #expect(throws: APIError.badResponse(route: "/api/transactions/feed")) {
            try await mirror.pull(feed.fetch)
        }
    }

    @Test("an error mid-pull keeps what was applied; the next pull resumes from there")
    func resumes() async throws {
        let feed = Feed([
            0: page([change(1, 1)], more: true, latest: 2),
            1: page([change(2, 2)], latest: 2),
        ])
        feed.failAt = 1
        var mirror = TransactionMirror()
        await #expect(throws: APIError.unreachable) { try await mirror.pull(feed.fetch) }
        #expect(mirror.cursor == 1)
        #expect(mirror.transactions.map(\.id) == [1])
        feed.failAt = nil
        try await mirror.pull(feed.fetch)
        #expect(Set(mirror.transactions.map(\.id)) == [1, 2])
    }

    @Test("the API client asks the feed route with the cursor and a clamped limit")
    func client() async throws {
        let backend = SyntheticBackend(today: LocalDay(iso: "2026-12-09")!)
        let transport = SyntheticTransport(backend: backend)
        let api = APIClient(baseURL: try BackendURL("https://x.example"), transport: transport, hasIdentity: { true })
        let first = try await api.transactionFeed(after: 0, limit: 99_999)
        #expect(first.rows.count == 5000 || !first.more)
        #expect(transport.queries.last == "after=0&limit=5000")
        _ = try await api.transactionFeed(after: 7, limit: 0)
        #expect(transport.queries.last == "after=7&limit=1")
        _ = try await api.transactionFeed(after: 7)
        #expect(transport.queries.last == "after=7")
    }

    @Test("on the synthetic household the mirror equals every transaction, beyond the 1000 cap")
    func synthetic() async throws {
        let today = LocalDay(iso: "2026-12-09")!
        let backend = SyntheticBackend(today: today)
        let api = APIClient(
            baseURL: try BackendURL("https://x.example"), transport: SyntheticTransport(backend: backend),
            hasIdentity: { true })
        var mirror = TransactionMirror()
        try await mirror.pull { after throws(APIError) in try await api.transactionFeed(after: after, limit: 300) }
        #expect(mirror.transactions.count > 1000)
        #expect(mirror.transactions == backend.transactions)
    }
}

/// Answers from a `SyntheticBackend`; records each query string.
private final class SyntheticTransport: Transport, @unchecked Sendable {
    let backend: SyntheticBackend
    var queries: [String] = []

    init(backend: SyntheticBackend) { self.backend = backend }

    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        let parts = URLComponents(url: request.url, resolvingAgainstBaseURL: false)
        queries.append(parts?.query ?? "")
        let query = Dictionary((parts?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        let reply = backend.reply(path: request.url.path, query: query)
        return HTTPReply(status: reply.status, body: reply.body)
    }
}
