import Foundation
import Testing

@testable import WealthCore

private let today = LocalDay(iso: "2026-12-09")!

private struct List<Row: Decodable>: Decodable {
    let rows: [Row]

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let key = try #require(c.allKeys.first)
        rows = try c.decode([Row].self, forKey: key)
    }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// The backend's `/api/balances/history` page (no WealthCore model on master yet).
private struct HistoryPage: Decodable {
    struct Row: Decodable {
        let seq: Int
        let idAccount: Int
        let observedAt: String
        let balance: Decimal
        let currency: String
        let type: String
        let disabled: Bool

        enum CodingKeys: String, CodingKey {
            case seq, balance, currency, type, disabled
            case idAccount = "id_account"
            case observedAt = "observed_at"
        }
    }

    let rows: [Row]
    let next: Int
    let more: Bool
    let latest: Int
}

private func decode<T: Decodable>(_ type: T.Type, _ reply: SyntheticBackend.Reply) throws -> T {
    #expect(reply.status == 200)
    return try JSONDecoder().decode(T.self, from: reply.body)
}

private let backend = SyntheticBackend(today: today)

private func history(_ b: SyntheticBackend = backend) throws -> [HistoryPage.Row] {
    var rows: [HistoryPage.Row] = []
    var after = 0
    while true {
        let page = try decode(
            HistoryPage.self, b.reply(path: "/api/balances/history", query: ["after": String(after), "limit": "500"]))
        rows += page.rows
        after = page.next
        if !page.more { return rows }
    }
}

@Suite("Synthetic household backend (#53)")
struct SyntheticBackendTests {
    @Test("same seed, same bytes; another seed, other data")
    func deterministic() {
        let again = SyntheticBackend(today: today)
        for path in ["/api/summary", "/api/accounts", "/api/transactions", "/api/investments", "/api/balances/history"]
        {
            #expect(backend.reply(path: path, query: [:]) == again.reply(path: path, query: [:]), "\(path)")
        }
        let other = SyntheticBackend(today: today, seed: 2)
        #expect(
            backend.reply(path: "/api/transactions", query: [:]) != other.reply(path: "/api/transactions", query: [:]))
    }

    @Test("every route decodes with the WealthCore models")
    func decodes() throws {
        let summary = try decode(Summary.self, backend.reply(path: "/api/summary", query: [:]))
        #expect(summary.connections.count == 3)
        let accounts = try decode(List<Account>.self, backend.reply(path: "/api/accounts", query: [:])).rows
        #expect(
            Set(accounts.compactMap(\.type)).isSuperset(of: ["checking", "livret_a", "pea", "lifeinsurance", "loan"]))
        #expect(summary.accounts == accounts.filter { !$0.disabled }.count)
        let order = accounts.map { ($0.type ?? "", $0.name ?? "") }
        #expect(zip(order, order.dropFirst()).allSatisfy { $0 <= $1 }, "store.py orders by type, then name")
        #expect(summary.lastWebhookAt == "2026-12-09T00:00:00+00:00")
        let investments = try decode(List<Investment>.self, backend.reply(path: "/api/investments", query: [:])).rows
        #expect(!investments.isEmpty)
        #expect(investments.allSatisfy { $0.idAccount != nil && $0.valuation != nil })
    }

    @Test("the net worth is the sum of the current balances")
    func netWorth() throws {
        let summary = try decode(Summary.self, backend.reply(path: "/api/summary", query: [:]))
        let accounts = try decode(List<Account>.self, backend.reply(path: "/api/accounts", query: [:])).rows
        let sum = accounts.filter { !$0.disabled }.reduce(Decimal(0)) { $0 + ($1.balance ?? 0) }
        #expect(summary.netWorth == ["EUR": sum])
    }

    @Test("each account's history ends on its current balance; cash accounts move only by their transactions")
    func coherence() throws {
        let accounts = try decode(List<Account>.self, backend.reply(path: "/api/accounts", query: [:])).rows
        let rows = try history()
        #expect(rows.map(\.seq) == Array(1...rows.count))
        let transactions = backend.transactions
        for account in accounts {
            let mine = rows.filter { $0.idAccount == account.id }
            let last = try #require(mine.last, "\(account.id)")
            #expect(last.balance == account.balance, "\(account.id)")
            if account.type == "loan" {
                #expect(mine.allSatisfy { $0.balance < 0 } && mine[0].balance < last.balance, "loan paid down")
            } else {
                #expect(mine.allSatisfy { $0.balance > 0 }, "\(account.id) never overdrawn")
            }
            guard ["checking", "livret_a", "ldds"].contains(account.type) else { continue }
            let moved = transactions.filter { $0.idAccount == account.id }.reduce(Decimal(0)) { $0 + ($1.value ?? 0) }
            #expect(last.balance - mine[0].balance == moved - firstDayMoves(account.id, mine[0], transactions))
        }
    }

    @Test("investment positions add up to their account's balance")
    func positions() throws {
        let accounts = try decode(List<Account>.self, backend.reply(path: "/api/accounts", query: [:])).rows
        let investments = try decode(List<Investment>.self, backend.reply(path: "/api/investments", query: [:])).rows
        for account in accounts where ["pea", "lifeinsurance"].contains(account.type) {
            let total = investments.filter { $0.idAccount == account.id }.reduce(Decimal(0)) {
                $0 + ($1.valuation ?? 0)
            }
            #expect(total == account.balance, "\(account.id)")
        }
    }

    @Test("transactions: latest first, filters since / account / limit as the backend, limit capped at 1000")
    func transactionFilters() throws {
        let all = backend.transactions
        #expect(all.count > 1000)
        let page = try decode(List<BankTransaction>.self, backend.reply(path: "/api/transactions", query: [:])).rows
        #expect(page.count == 200)
        #expect(page == Array(all.prefix(200)))
        let capped = try decode(
            List<BankTransaction>.self, backend.reply(path: "/api/transactions", query: ["limit": "99999"])
        ).rows
        #expect(capped.count == 1000)
        let since = try decode(
            List<BankTransaction>.self,
            backend.reply(path: "/api/transactions", query: ["since": "2026-11-01", "account": "102", "limit": "1000"])
        ).rows
        #expect(!since.isEmpty)
        #expect(since.allSatisfy { $0.idAccount == 102 && $0.date! >= "2026-11-01" })
        #expect(since == all.filter { $0.idAccount == 102 && $0.date! >= "2026-11-01" })
        let lenient = try decode(
            List<BankTransaction>.self,
            backend.reply(path: "/api/transactions", query: ["since": "", "limit": " 99999999999999999999 "])
        ).rows
        #expect(lenient.count == 1000)  // as server.py: empty since ignored, int() unbounded then clamped
        #expect(
            try decode(List<BankTransaction>.self, backend.reply(path: "/api/transactions", query: ["limit": "-5"]))
                .rows.count == 1)
        for bad in [["since": "2026-1-01"], ["limit": "x"], ["account": "1.5"], ["limit": ""], ["limit": "+"]] {
            #expect(backend.reply(path: "/api/transactions", query: bad).status == 400, "\(bad)")
        }
        #expect(all.allSatisfy { $0.date! <= "2026-12-09" })
    }

    @Test("balance history follows the cursor contract")
    func cursor() throws {
        let first = try decode(
            HistoryPage.self, backend.reply(path: "/api/balances/history", query: ["after": "0", "limit": "10"]))
        #expect(first.rows.count == 10)
        #expect(first.next == 10)
        #expect(first.more)
        let end = try decode(
            HistoryPage.self,
            backend.reply(path: "/api/balances/history", query: ["after": String(first.latest), "limit": "10"]))
        #expect(end.rows.isEmpty)
        #expect(end.next == first.latest)
        #expect(!end.more)
        for bad in [["limit": "0"], ["limit": "5001"], ["after": "-1"], ["after": "x"]] {
            #expect(backend.reply(path: "/api/balances/history", query: bad).status == 400, "\(bad)")
        }
        #expect(try history().allSatisfy { $0.observedAt.hasSuffix("+00:00") })
    }

    @Test("unknown routes are 404")
    func notFound() {
        #expect(backend.reply(path: "/api/nope", query: [:]).status == 404)
    }

    @Test("the monthly balance on it: 24 complete months, a partial one, every internal transfer paired, savings > 0")
    func monthlyBalance() throws {
        let accounts = Set(backend.accountIDs)
        let report = MonthlyBalance.report(
            transactions: backend.transactions, accounts: accounts, from: MonthKey(today.adding(months: -24)),
            through: MonthKey(today), today: today)
        #expect(report.months.count == 25)
        #expect(report.countedMonths == 24)
        #expect(report.months.last?.status == .partial)
        #expect(report.transferIDs.count == backend.internalTransferIDs.count)
        #expect(Set(report.transferIDs) == backend.internalTransferIDs)
        #expect(try #require(report.averagePerMonth) > 0)
    }
}

/// Transactions dated on the day of an account's first history row are already in that row's balance.
private func firstDayMoves(_ account: Int, _ first: HistoryPage.Row, _ transactions: [BankTransaction]) -> Decimal {
    let day = String(first.observedAt.prefix(10))
    return transactions.filter { $0.idAccount == account && $0.date == day }.reduce(Decimal(0)) { $0 + ($1.value ?? 0) }
}
