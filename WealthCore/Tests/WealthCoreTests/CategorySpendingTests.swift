import Foundation
import Testing

@testable import WealthCore

private let today = LocalDay(iso: "2026-12-10")!

private func scope(_ from: String, _ through: String, accounts: Set<Int> = [1, 2]) -> AnalysisScope.Resolved {
    AnalysisScope.Resolved(accounts: accounts, from: monthKey(from), through: monthKey(through), empty: nil)
}

private func line(_ side: CategorySpendingReport.Side, _ category: String?) -> CategoryLine? {
    side.lines.first { $0.category == category }
}

@Suite("Spending by category (#38)")
struct CategorySpendingTests {
    private let transactions = [
        bankTx(1, 1, "2026-11-03", -60), bankTx(2, 1, "2026-11-20", -40), bankTx(3, 1, "2026-12-02", -30),
        bankTx(4, 1, "2026-12-03", -25), bankTx(5, 1, "2026-12-04", 10), bankTx(6, 1, "2026-12-05", -700),
        bankTx(7, 1, "2026-12-01", 3000), bankTx(8, 1, "2026-12-06", -15), bankTx(9, 1, "2026-12-07", 50),
        bankTx(10, 3, "2026-12-07", -999),
    ]
    private let book = sampleBook(pins: [
        1: "groceries", 2: "restaurants", 3: "groceries", 4: "food", 5: "groceries", 6: "home", 7: "salary",
        10: "home",
    ])

    @Test("sums, counts and shares per category; a refund reduces its category; a parent holds its children")
    func sums() {
        let report = CategorySpending.report(
            transactions: transactions, scope: scope("2026-12", "2026-12"), book: book, today: today)
        #expect(report.months == [monthKey("2026-12")])
        let spending = report.spending
        // food = 30 + 25 − 10 (refund) = 45, home = 700, uncategorised = 15
        #expect(spending.lines.map(\.category) == ["home", "food", nil])
        #expect(spending.total == 760)
        let food = line(spending, "food")!
        #expect(food.amount == 45)
        #expect(food.count == 3)
        #expect(food.share == Decimal(45) * 100 / 760)
        #expect(food.children.map(\.category) == ["food", "groceries"])
        #expect(food.children.map(\.amount) == [25, 20])
        #expect(food.children.map(\.count) == [1, 2])
        #expect(line(spending, "home")?.amount == 700)
        #expect(line(spending, "home")?.children.isEmpty == true)
        #expect(line(spending, nil)?.amount == 15)
        // income: the salary, and the uncategorised credit in its own row
        #expect(report.income.lines.map(\.category) == ["salary", nil])
        #expect(report.income.total == 3050)
        #expect(line(report.income, nil)?.count == 1)
        #expect(abs(spending.lines.compactMap(\.share).reduce(0, +) - 100) < Decimal(string: "0.000001")!)
    }

    @Test("drill-down: the transactions of a row give its count and its amount, newest first")
    func drillDown() {
        let report = CategorySpending.report(
            transactions: transactions, scope: scope("2026-11", "2026-12"), book: book, today: today)
        for side in [report.spending, report.income] {
            for row in side.lines + side.lines.flatMap(\.children) {
                #expect(row.transactions.count == row.count)
                let sum = row.transactions.compactMap(\.value).reduce(0, +)
                #expect(abs(sum) == abs(row.amount), "\(row.category ?? "uncategorised")")
                #expect(row.transactions.map(\.date) == row.transactions.map(\.date).sorted(by: { $0! > $1! }))
            }
        }
        let food = line(report.spending, "food")!
        #expect(food.transactions.map(\.id) == [5, 4, 3, 2, 1])
        #expect(food.children.first { $0.category == "groceries" }?.transactions.map(\.id) == [5, 3, 1])
        #expect(food.children.map(\.category) == ["groceries", "restaurants", "food"])
    }

    @Test("per month over the months of the period up to the current one; the average counts complete months only")
    func months() {
        let report = CategorySpending.report(
            transactions: transactions, scope: scope("2026-10", "2027-03"), book: book, today: today)
        #expect(report.months == [monthKey("2026-10"), monthKey("2026-11"), monthKey("2026-12")])
        let food = line(report.spending, "food")!
        #expect(food.monthly == [0, 100, 45])
        #expect(food.amount == 145)
        // spending.average: October has no data (not counted by the monthly balance), December is in progress:
        // only November is a complete month
        #expect(food.averagePerMonth == 100)
        #expect(report.spending.monthly == [0, 100, 760])
        #expect(report.spending.averagePerMonth == 100)
        let balance = MonthlyBalance.report(
            transactions: transactions, accounts: [1, 2], from: monthKey("2026-10"), through: monthKey("2027-03"),
            today: today)
        #expect(balance.months.map(\.isCounted) == [false, true, false])
        #expect(food.children.first { $0.category == "restaurants" }?.monthly == [0, 40, 0])
    }

    @Test("internal transfers and deferred-card monthly debits are left out, as in the monthly balance")
    func excluded() {
        let all = [
            bankTx(1, 1, "2026-11-30", -500), bankTx(2, 2, "2026-12-02", 500),
            bankTx(3, 1, "2026-12-05", -320, type: "summary_card"),
            bankTx(4, 2, "2026-12-03", -120, type: "deferred_card"),
            bankTx(5, 1, "2026-12-04", -200), bankTx(6, 3, "2026-12-04", 200),
        ]
        let book = sampleBook(pins: [1: "home", 2: "salary", 3: "home", 4: "home"])
        let report = CategorySpending.report(
            transactions: all, scope: scope("2026-11", "2026-12"), book: book, today: today)
        // 1 and 2 pair across the month boundary although each is categorised; 3 is the card's monthly debit;
        // 5 goes to an account outside the scope: it stays spending
        #expect(report.spending.lines.map(\.category) == [nil, "home"])
        #expect(line(report.spending, "home")?.transactions.map(\.id) == [4])
        #expect(line(report.spending, nil)?.transactions.map(\.id) == [5])
        #expect(report.income.lines.isEmpty)
        #expect(report.income.isEmpty)
        let balance = MonthlyBalance.report(
            transactions: all, accounts: [1, 2], from: monthKey("2026-11"), through: monthKey("2026-12"), today: today)
        #expect(report.spending.total == -balance.months.reduce(0) { $0 + $1.spending })
        #expect(report.income.total == balance.months.reduce(0) { $0 + $1.income })
    }

    @Test("a pin on an unknown category is uncategorised; no data gives the empty state, not zero rows")
    func uncategorisedAndEmpty() {
        var book = sampleBook(pins: [1: "gone"])
        let one = [bankTx(1, 1, "2026-12-02", -30), bankTx(2, 1, "2026-12-03", 0)]
        var report = CategorySpending.report(
            transactions: one, scope: scope("2026-12", "2026-12"), book: book, today: today)
        #expect(report.spending.lines.map(\.category) == [nil])
        #expect(report.spending.lines.first?.count == 2)
        // a refund larger than the spending: the row stays, its share is not a percentage of anything
        book.pin(transaction: 1, to: "home")
        report = CategorySpending.report(
            transactions: [bankTx(1, 1, "2026-12-02", 30)], scope: scope("2026-12", "2026-12"), book: book,
            today: today)
        #expect(line(report.spending, "home")?.amount == -30)
        #expect(line(report.spending, "home")?.share == nil)
        report = CategorySpending.report(
            transactions: one, scope: scope("2026-12", "2026-12", accounts: []), book: book, today: today)
        #expect(report.spending.isEmpty && report.income.isEmpty)
        // only the current month: shown, but no complete month to average
        #expect(report.spending.averagePerMonth == nil)
        report = CategorySpending.report(
            transactions: one, scope: scope("2027-01", "2027-02"), book: book, today: today)
        #expect(report.months.isEmpty)
        #expect(report.spending.averagePerMonth == nil)
    }
}
