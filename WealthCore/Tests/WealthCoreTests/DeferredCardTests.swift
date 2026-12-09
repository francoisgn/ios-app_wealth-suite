import Foundation
import Testing

@testable import WealthCore

/// #62: the monthly debit of a deferred card (`summary_card`) is not counted again on top of its card purchases.
/// Source: docs.powens.com, API reference "Bank transactions" › TransactionType (`deferred_card`, `summary_card`).
@Suite("Deferred card (#62): each card purchase counted once")
struct DeferredCardTests {
    private let today = LocalDay(iso: "2026-12-09")!

    private func tx(_ id: Int, _ account: Int, _ date: String, _ value: Decimal, _ type: String?) -> BankTransaction {
        BankTransaction(id: id, idAccount: account, date: date, value: value, wording: nil, type: type)
    }

    private func november(_ transactions: [BankTransaction], accounts: Set<Int>) -> MonthBalance? {
        let month = MonthKey(iso: "2026-11")!
        return MonthlyBalance.report(
            transactions: transactions, accounts: accounts, from: month, through: month, today: today
        ).months.first
    }

    @Test("the monthly debit on checking leaves the figures; the purchases on the card account stay")
    func summaryLeavesPurchasesStay() {
        let rows = [
            tx(1, 1, "2026-11-01", 2000, "transfer"),
            tx(2, 1, "2026-11-30", -300, "summary_card"),
            tx(3, 2, "2026-11-05", -120, "deferred_card"),
            tx(4, 2, "2026-11-20", -180, "deferred_card"),
        ]
        let both = november(rows, accounts: [1, 2])
        #expect(both?.income == 2000)
        #expect(both?.spending == -300)
        #expect(both?.transactionCount == 4)
    }

    @Test("a bank that credits the card account with the monthly debit: both legs pair as a transfer")
    func summaryWithCardCredit() {
        let rows = [
            tx(1, 1, "2026-11-01", 2000, nil), tx(2, 1, "2026-11-30", -300, "summary_card"),
            tx(3, 2, "2026-11-30", 300, "summary_card"), tx(4, 2, "2026-11-05", -300, "deferred_card"),
        ]
        let month = november(rows, accounts: [1, 2])
        #expect(month?.income == 2000)
        #expect(month?.spending == -300)
    }

    @Test("with the card account in scope or not, the summary debit never counts")
    func summaryNeverCounts() {
        let rows = [tx(1, 1, "2026-11-01", 2000, nil), tx(2, 1, "2026-11-30", -300, "summary_card")]
        #expect(november(rows, accounts: [1])?.spending == 0)
    }

    @Test("other and unknown types, and no type, still count")
    func otherTypesCount() {
        let rows = [
            tx(1, 1, "2026-11-02", -10, "card"), tx(2, 1, "2026-11-03", -20, "brand_new_kind"),
            tx(3, 1, "2026-11-04", -30, nil), tx(4, 1, "2026-11-05", -40, "deferred_card"),
        ]
        #expect(november(rows, accounts: [1])?.spending == -100)
    }

    @Test("the feed row decodes type and coming, tolerant of their absence or a wrong kind")
    func decoding() throws {
        let json = #"""
            [{"seq": 1, "id": 1, "id_account": 1, "type": "summary_card", "coming": true},
             {"seq": 2, "id": 2, "id_account": 1},
             {"seq": 3, "id": 3, "id_account": 1, "type": 7, "coming": "yes"}]
            """#
        let rows = try JSONDecoder().decode([TransactionChange].self, from: Data(json.utf8))
        #expect(rows.map(\.type) == ["summary_card", nil, nil])
        #expect(rows.map(\.coming) == [true, nil, nil])
    }

    @Test("the mirror keeps type and coming on the transactions it holds")
    func mirrorKeepsType() async throws {
        var mirror = TransactionMirror()
        let row = TransactionChange(
            seq: 1, id: 9, idAccount: 1, date: "2026-11-30", value: -300, wording: "RELEVE", type: "summary_card",
            coming: true, deleted: false)
        try await mirror.pull { _ throws(APIError) in TransactionFeedPage(rows: [row], next: 1, more: false, latest: 1)
        }
        #expect(mirror.transactions.first?.type == "summary_card")
        #expect(mirror.transactions.first?.coming == true)
    }

    @Test("a monthly debit never pairs with an unrelated credit of the same amount")
    func summaryDoesNotEatACredit() {
        let rows = [
            tx(1, 1, "2026-11-30", -300, "summary_card"), tx(2, 3, "2026-11-29", 300, "transfer"),
            tx(3, 2, "2026-11-05", -300, "deferred_card"),
        ]
        let month = november(rows, accounts: [1, 2, 3])
        #expect(month?.income == 300)
        #expect(month?.spending == -300)
    }

    @Test("on the synthetic household, moving the card purchases to a deferred card keeps every month's figures")
    func syntheticHousehold() {
        let backend = SyntheticBackend(today: today)
        let card = 999
        var moved: [BankTransaction] = []
        var debits: [MonthKey: Decimal] = [:]
        var nextID = (backend.transactions.map(\.id).max() ?? 0) + 1
        for t in backend.transactions {
            guard t.idAccount == 101, t.wording?.hasPrefix("CB ") == true, let value = t.value, let date = t.date,
                let day = LocalDay(iso: date)
            else {
                moved.append(t)
                continue
            }
            moved.append(
                BankTransaction(
                    id: t.id, idAccount: card, date: date, value: value, wording: t.wording, type: "deferred_card"))
            debits[MonthKey(day), default: 0] += value
        }
        for (month, total) in debits {
            let last = LocalDay(iso: "\(month)-28")!
            moved.append(
                BankTransaction(
                    id: nextID, idAccount: 101, date: last.description, value: total, wording: "RELEVE CARTE",
                    type: "summary_card"))
            nextID += 1
        }
        #expect(!debits.isEmpty)
        let scope = Set(backend.accountIDs)
        let from = MonthKey(iso: "2025-01")!
        let through = MonthKey(iso: "2026-12")!
        let before = MonthlyBalance.report(
            transactions: backend.transactions, accounts: scope, from: from, through: through, today: today)
        let after = MonthlyBalance.report(
            transactions: moved, accounts: scope.union([card]), from: from, through: through, today: today)
        #expect(before.months.map(\.income) == after.months.map(\.income))
        #expect(before.months.map(\.spending) == after.months.map(\.spending))
    }
}
