import Foundation

/// A row of `GET /api/transactions/feed` (ios-app_wealth-suite_backend README; `store.py` › `transactions_feed`): a
/// transaction at its last change. A deleted one has `deleted` true and no date, value or wording. `type` and `coming`
/// (backend #37) are optional: a value of the wrong kind reads as absent.
public struct TransactionChange: Decodable, Equatable, Sendable {
    public let seq: Int
    public let id: Int
    public let idAccount: Int?
    public let date: String?
    public let value: Decimal?
    public let wording: String?
    /// Powens TransactionType, e.g. `summary_card` (the monthly debit of a deferred card).
    public let type: String?
    /// Not yet posted to the account; nil when the backend does not send it.
    public let coming: Bool?
    public let deleted: Bool

    enum CodingKeys: String, CodingKey {
        case seq, id, date, value, wording, type, coming, deleted
        case idAccount = "id_account"
    }

    public init(
        seq: Int, id: Int, idAccount: Int?, date: String?, value: Decimal?, wording: String?, type: String? = nil,
        coming: Bool? = nil, deleted: Bool
    ) {
        self.seq = seq
        self.id = id
        self.idAccount = idAccount
        self.date = date
        self.value = value
        self.wording = wording
        self.type = type
        self.coming = coming
        self.deleted = deleted
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = try c.decode(Int.self, forKey: .seq)
        id = try c.decode(Int.self, forKey: .id)
        idAccount = try c.decodeIfPresent(Int.self, forKey: .idAccount)
        date = try c.decodeIfPresent(String.self, forKey: .date)
        value = try c.decodeIfPresent(Decimal.self, forKey: .value)
        wording = try c.decodeIfPresent(String.self, forKey: .wording)
        type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? nil
        coming = (try? c.decodeIfPresent(Bool.self, forKey: .coming)) ?? nil
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
    }
}

/// A page of `GET /api/transactions/feed`: the cursor contract of the backend's feeds (`rows`, `next`, `more`,
/// `latest`; a cursor above `latest` means the backend was restored from an older copy).
public struct TransactionFeedPage: Decodable, Equatable, Sendable {
    public let rows: [TransactionChange]
    public let next: Int
    public let more: Bool
    public let latest: Int

    public init(rows: [TransactionChange], next: Int, more: Bool, latest: Int) {
        self.rows = rows
        self.next = next
        self.more = more
        self.latest = latest
    }
}

extension APIClient {
    /// One page of the transactions feed after `after`; `limit` clamped to the backend's 1...5000, nil lets the
    /// backend apply its default (1000).
    public func transactionFeed(after: Int, limit: Int? = nil) async throws(APIError) -> TransactionFeedPage {
        var query = [URLQueryItem(name: "after", value: String(max(after, 0)))]
        if let limit { query.append(URLQueryItem(name: "limit", value: String(min(max(limit, 1), 5000)))) }
        return try await fetch(TransactionMirror.route, query: query, as: TransactionFeedPage.self)
    }
}

/// The phone's copy of the transactions (#57, part of #18), kept in step with the backend by its feed: only what
/// changed since the cursor is pulled. In memory; the on-disk store is #18's.
public struct TransactionMirror: Equatable, Sendable {
    static let route = "/api/transactions/feed"

    /// The feed cursor: every change up to it is applied.
    public private(set) var cursor: Int
    /// Rows dated before this day are not kept (`app.cache-window`); nil keeps everything.
    public private(set) var keepFrom: LocalDay?
    /// When the phone last finished a pull, for the data age shown with kept transactions (#134); nil before the
    /// first one.
    public var syncedAt: Date?
    private var byID: [Int: BankTransaction]

    /// - Parameters: `cursor` and `transactions` restore a copy saved earlier.
    public init(
        keepFrom: LocalDay? = nil, cursor: Int = 0, transactions: [BankTransaction] = [], syncedAt: Date? = nil
    ) {
        self.keepFrom = keepFrom
        self.cursor = cursor
        self.syncedAt = syncedAt
        byID = Dictionary(transactions.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    /// Without sorting anything.
    var isEmpty: Bool { byID.isEmpty }

    /// Latest first (date, then id, descending), as `GET /api/transactions`.
    public var transactions: [BankTransaction] {
        byID.values.sorted { ($0.date ?? "", $0.id) > ($1.date ?? "", $1.id) }
    }

    /// Moves the window start. Later: rows now outside are dropped at once. Earlier (or none): the dropped rows are
    /// needed again, so the copy is cleared and the next pull starts from 0.
    public mutating func setWindow(from day: LocalDay?) {
        let widens: Bool
        switch (keepFrom, day) {
        case (nil, _): widens = false
        case (_, nil): widens = true
        case (let old?, let new?): widens = new < old
        }
        keepFrom = day
        if widens {
            cursor = 0
            byID = [:]
        } else {
            byID = byID.filter { keeps($0.value.date) }
        }
    }

    /// Pulls pages from `fetch(cursor)` until the feed has no more. Each page is applied whole before the next is
    /// asked, so an error leaves a consistent copy and the next pull resumes from its cursor.
    public mutating func pull(_ fetch: (Int) async throws(APIError) -> TransactionFeedPage) async throws(APIError) {
        var restarted = false
        while true {
            let asked = cursor
            let page = try await fetch(asked)
            let rowsInOrder = zip(page.rows, page.rows.dropFirst()).allSatisfy { $0.seq < $1.seq }
            guard page.next >= 0, page.latest >= 0, page.next <= page.latest || page.rows.isEmpty && page.next == asked,
                rowsInOrder,
                page.rows.allSatisfy({ $0.seq > asked && $0.seq <= page.next })
            else { throw .badResponse(route: Self.route) }
            if page.latest < asked {
                // the backend was restored from an older copy: start again from 0, once per pull
                guard !restarted else { throw .badResponse(route: Self.route) }
                restarted = true
                cursor = 0
                byID = [:]
                continue
            }
            guard page.next > asked || !page.more else { throw .badResponse(route: Self.route) }
            for row in page.rows { apply(row) }
            cursor = page.next
            if !page.more { return }
        }
    }

    private mutating func apply(_ row: TransactionChange) {
        guard !row.deleted, keeps(row.date) else {
            byID[row.id] = nil
            return
        }
        byID[row.id] = BankTransaction(
            id: row.id, idAccount: row.idAccount, date: row.date, value: row.value, wording: row.wording,
            type: row.type, coming: row.coming)
    }

    /// Undated rows are kept: nothing says they are outside the window.
    private func keeps(_ date: String?) -> Bool {
        guard let keepFrom, let date, let day = LocalDay(iso: date) else { return true }
        return day >= keepFrom
    }
}
