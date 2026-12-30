import Foundation
import Testing

@testable import WealthCore

private let euros = Locale(identifier: "en_US_POSIX")

private func tx(
    _ id: Int, account: Int? = 11, _ date: String?, _ value: Decimal?, _ wording: String? = "Shop",
    coming: Bool? = nil
) -> BankTransaction {
    BankTransaction(id: id, idAccount: account, date: date, value: value, wording: wording, coming: coming)
}

private func presentation(
    _ transactions: [BankTransaction], account: Int = 11, window: CacheWindow = .default
) -> AccountTransactionsPresentation {
    AccountTransactionsPresentation(
        transactions: transactions, account: account, currency: "EUR", window: window, locale: euros)
}

@Suite("Account transactions (#134): one account, by day")
struct AccountTransactionsPresentationTests {
    @Test("only the account's transactions, grouped by day, latest day first, latest id first in a day")
    func groupsByDay() {
        let p = presentation([
            tx(1, "2026-12-01", -10), tx(2, "2026-12-03", -20), tx(3, account: 12, "2026-12-03", -99),
            tx(4, "2026-12-03", 50), tx(5, account: nil, "2026-12-02", -1),
        ])
        #expect(p.days.map(\.id) == ["2026-12-03", "2026-12-01"])
        #expect(p.days[0].rows.map(\.id) == [4, 2])
        #expect(p.days[1].rows.map(\.id) == [1])
        #expect(p.emptyText == nil)
    }

    @Test("amounts in the account's currency, negative ones flagged, a pending one marked")
    func rows() {
        let p = presentation([tx(1, "2026-12-01", Decimal(string: "-12.30")), tx(2, "2026-12-01", 5, coming: true)])
        let rows = p.days[0].rows
        #expect(rows[0].id == 2 && rows[0].isPending && !rows[0].isNegative)
        #expect(rows[1].isNegative && !rows[1].isPending)
        #expect(rows[1].amountText == SummaryPresentation.format(Decimal(string: "-12.30")!, "EUR", euros))
    }

    @Test("no date, or a date that does not read, goes under Undated, after every dated day")
    func undated() {
        let p = presentation([tx(1, nil, -1), tx(2, "2026-12-01", -2), tx(3, "not a date", -3)])
        #expect(p.days.map(\.id) == ["2026-12-01", AccountTransactionsPresentation.undatedID])
        #expect(p.days.last?.title == "Undated")
        #expect(p.days.last?.rows.map(\.id) == [3, 1])
    }

    @Test("no amount and no wording read as words, never as an empty line")
    func missingFields() {
        let row = presentation([tx(1, "2026-12-01", nil, nil)]).days[0].rows[0]
        #expect(row.amountText == "No amount" && !row.hasAmount && !row.isNegative)
        #expect(row.wording == "No description")
        let blank = presentation([tx(2, "2026-12-01", 1, "  ")]).days[0].rows[0]
        #expect(blank.wording == "No description")
    }

    @Test("a day title is the date in words, in the user's locale")
    func dayTitle() {
        let p = presentation([tx(1, "2026-12-03", -1)])
        #expect(p.days[0].title == "Dec 3, 2026")
    }

    @Test("nothing for this account: the empty text names the cache window")
    func empty() {
        #expect(
            presentation([tx(1, account: 12, "2026-12-01", -1)]).emptyText == "No transaction in the last 13 months.")
        #expect(presentation([], window: .months(3)).emptyText == "No transaction in the last 3 months.")
        #expect(presentation([], window: .all).emptyText == "No transaction on this iPhone.")
        #expect(presentation([]).days.isEmpty)
    }
}

// MARK: - Model

private let now = "2026-12-18T12:00:00+00:00"
private let route = "/api/transactions/feed"

/// A `GET /api/transactions/feed` reply in the backend's shape.
private func feed(_ rows: [String], next: Int, more: Bool = false, latest: Int? = nil) -> Result<HTTPReply, APIError> {
    let body =
        #"{"rows": [\#(rows.joined(separator: ","))], "next": \#(next), "more": \#(more), "latest": \#(latest ?? next)}"#
    return .success(HTTPReply(status: 200, body: Data(body.utf8)))
}

private func row(_ seq: Int, id: Int, account: Int = 11, date: String = "2026-12-10", value: String = "-5") -> String {
    #"{"seq": \#(seq), "id": \#(id), "id_account": \#(account), "date": "\#(date)", "value": \#(value), "wording": "W\#(id)", "deleted": false}"#
}

private func deleted(_ seq: Int, id: Int) -> String {
    #"{"seq": \#(seq), "id": \#(id), "id_account": 11, "deleted": true}"#
}

private final class MemoryMirrorStore: TransactionMirrorStore, @unchecked Sendable {
    var saved: TransactionMirror?
    private(set) var saves = 0
    init(_ saved: TransactionMirror? = nil) { self.saved = saved }
    func load() -> TransactionMirror? { saved }
    func save(_ mirror: TransactionMirror) {
        saved = mirror
        saves += 1
    }
    func clear() { saved = nil }
}

private final class Clock: @unchecked Sendable {
    var date = historyInstant(now)
}

@MainActor
private func model(
    _ transport: HistoryTransport, _ store: MemoryMirrorStore, clock: Clock = Clock(),
    isCurrent: @escaping @MainActor () -> Bool = { true }
) -> TransactionsModel {
    TransactionsModel(
        client: transport.client(), store: store, window: .default, timeZone: timeZone("UTC"),
        now: { clock.date }, isCurrent: isCurrent)
}

/// Answers after a pause, so two refreshes can overlap.
private final class SlowTransport: Transport, @unchecked Sendable {
    @Guarded private(set) var count = 0
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        count += 1
        try? await Task.sleep(for: .milliseconds(50))
        return try feed([], next: 0).get()
    }
}

@MainActor
@Suite("Account transactions (#134): the phone's copy")
struct TransactionsModelTests {
    @Test("the transactions kept on the phone show before any request")
    func startsFromTheStore() {
        let transport = HistoryTransport([])
        let kept = TransactionMirror(cursor: 4, transactions: [tx(1, "2026-12-10", -5)])
        let m = model(transport, MemoryMirrorStore(kept))
        #expect(transport.requests.isEmpty)
        #expect(m.transactions(account: 11).map(\.id) == [1])
        #expect(m.error == nil && !m.isLoading && !m.hasSynced)
    }

    @Test("the window is the default 13 months: older kept rows are dropped at once")
    func window() {
        let kept = TransactionMirror(cursor: 2, transactions: [tx(1, "2025-11-17", -5), tx(2, "2025-11-18", -6)])
        let m = model(HistoryTransport([]), MemoryMirrorStore(kept))
        #expect(m.transactions(account: 11).map(\.id) == [2])
    }

    @Test("a refresh pulls from the cursor, applies deletions and saves the copy")
    func refresh() async {
        let kept = TransactionMirror(cursor: 2, transactions: [tx(1, "2026-12-10", -5), tx(2, "2026-12-11", -6)])
        let store = MemoryMirrorStore(kept)
        let transport = HistoryTransport([feed([row(3, id: 3), deleted(4, id: 1)], next: 4)])
        let m = model(transport, store)
        await m.refresh()
        #expect(transport.requests.map(\.url.path) == [route])
        #expect(transport.queries == ["after=2"])
        #expect(m.transactions(account: 11).map(\.id) == [2, 3])
        #expect(store.saved?.cursor == 4)
        #expect(m.error == nil && m.banner == nil && m.hasSynced && !m.isLoading)
    }

    @Test("the time of the last successful refresh is kept for the data age; a failure keeps the earlier one")
    func lastSynced() async {
        let transport = HistoryTransport([feed([], next: 0), .failure(.unreachable)])
        let m = model(transport, MemoryMirrorStore())
        #expect(m.lastSyncedAt == nil)
        await m.refresh()
        #expect(m.lastSyncedAt == historyInstant(now))
        await m.refresh()
        #expect(m.lastSyncedAt == historyInstant(now) && m.error == .unreachable)
    }

    @Test("nothing new: only the sync time is written, the rows and cursor stay")
    func nothingNew() async {
        let store = MemoryMirrorStore(TransactionMirror(cursor: 2, transactions: [tx(1, "2026-12-10", -5)]))
        let m = model(HistoryTransport([feed([], next: 2)]), store)
        await m.refresh()
        #expect(store.saves == 1 && m.hasSynced)
        #expect(store.saved?.cursor == 2 && store.saved?.transactions.map(\.id) == [1])
        #expect(store.saved?.syncedAt == historyInstant(now))
    }

    @Test("the sync time survives a relaunch: a new model reads it from the store (criterion 4)")
    func syncTimePersists() async {
        let store = MemoryMirrorStore()
        await model(HistoryTransport([feed([], next: 0)]), store).refresh()
        let relaunched = model(HistoryTransport([]), store)
        #expect(relaunched.lastSyncedAt == historyInstant(now))
    }

    @Test("not current any more (certificate removed, backend changed): the pull is dropped, nothing is written")
    func notCurrent() async {
        let store = MemoryMirrorStore()
        var current = true
        let transport = HistoryTransport([feed([row(1, id: 1)], next: 1)])
        let m = model(transport, store, isCurrent: { current })
        current = false
        await m.refresh()
        #expect(store.saves == 0 && store.saved == nil)
        #expect(m.transactions(account: 11).isEmpty && !m.hasSynced && m.lastSyncedAt == nil)
    }

    @Test("the clock going back a day never empties the copy: the window only moves forward")
    func clockBack() {
        let kept = TransactionMirror(
            keepFrom: LocalDay(iso: "2025-11-19"), cursor: 3, transactions: [tx(1, "2025-11-19", -5)])
        let m = model(HistoryTransport([]), MemoryMirrorStore(kept))
        #expect(m.transactions(account: 11).map(\.id) == [1])
    }

    @Test("a refresh on a later day drops the rows that fell out of the window")
    func windowMovesOnRefresh() async {
        let clock = Clock()
        let kept = TransactionMirror(cursor: 2, transactions: [tx(1, "2025-11-18", -5), tx(2, "2025-11-20", -6)])
        let m = model(HistoryTransport([feed([], next: 2)]), MemoryMirrorStore(kept), clock: clock)
        #expect(m.transactions(account: 11).map(\.id) == [2, 1])
        clock.date = historyInstant("2026-12-19T12:00:00+00:00")
        await m.refresh()
        #expect(m.transactions(account: 11).map(\.id) == [2])
    }

    @Test("two refreshes at once make one request")
    func reentrancy() async {
        let transport = SlowTransport()
        // swift-format-ignore: NeverUseForceTry
        let client = APIClient(
            baseURL: try! BackendURL("https://wealth.example.com"), transport: transport, hasIdentity: { true })
        let m = TransactionsModel(client: client, store: MemoryMirrorStore(), now: { historyInstant(now) })
        async let first: Void = m.refresh()
        async let second: Void = m.refresh()
        _ = await (first, second)
        #expect(transport.count == 1)
    }

    @Test("certificate missing or refused: the banner says so")
    func certificateBanner() async {
        let m = model(HistoryTransport([.failure(.certificateRequired)]), MemoryMirrorStore())
        await m.refresh()
        #expect(
            m.banner == "This iPhone's client certificate is missing or refused. The transactions were not updated.")
    }

    @Test("backend unreachable: the kept transactions stay, a banner says so, nothing is written")
    func unreachable() async {
        let store = MemoryMirrorStore(TransactionMirror(cursor: 2, transactions: [tx(1, "2026-12-10", -5)]))
        let m = model(HistoryTransport([.failure(.unreachable)]), store)
        await m.refresh()
        #expect(m.transactions(account: 11).map(\.id) == [1])
        #expect(m.error == .unreachable)
        #expect(m.banner == "Backend unreachable. Showing the transactions kept on this iPhone.")
        #expect(store.saves == 0)
    }

    @Test("unreachable with nothing on the phone: the banner promises nothing")
    func unreachableEmpty() async {
        let m = model(HistoryTransport([.failure(.timedOut)]), MemoryMirrorStore())
        await m.refresh()
        #expect(m.banner == "Backend unreachable. No transaction on this iPhone yet.")
    }

    @Test("a failure after a first page keeps that page: the next refresh resumes after it")
    func partial() async {
        let store = MemoryMirrorStore()
        let transport = HistoryTransport([feed([row(1, id: 1)], next: 1, more: true, latest: 2), .failure(.timedOut)])
        let m = model(transport, store)
        await m.refresh()
        #expect(store.saved?.cursor == 1)
        #expect(m.transactions(account: 11).map(\.id) == [1])
        #expect(m.error == .timedOut)
    }

    @Test("a cancelled refresh changes neither the error nor the synced state")
    func cancelled() async {
        let m = model(HistoryTransport([.failure(.cancelled)]), MemoryMirrorStore())
        await m.refresh()
        #expect(m.error == nil && !m.hasSynced)
    }

    @Test("the presentation of one account comes from the copy")
    func presentationOfOneAccount() async {
        let m = model(
            HistoryTransport([feed([row(1, id: 1), row(2, id: 2, account: 12)], next: 2)]), MemoryMirrorStore())
        await m.refresh()
        let p = m.presentation(account: 11, currency: "EUR", locale: euros)
        #expect(p.days.flatMap(\.rows).map(\.id) == [1])
    }
}
