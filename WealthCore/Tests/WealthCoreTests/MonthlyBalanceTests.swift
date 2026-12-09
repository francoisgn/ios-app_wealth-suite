import Foundation
import Testing

@testable import WealthCore

private func tx(_ id: Int, _ account: Int, _ date: String, _ value: Decimal) -> BankTransaction {
    BankTransaction(id: id, idAccount: account, date: date, value: value, wording: nil)
}

private func month(_ text: String) -> MonthKey {
    MonthKey(iso: text)!
}

private let today = LocalDay(iso: "2026-12-09")!

private func report(
    _ transactions: [BankTransaction], accounts: Set<Int> = [1, 2], from: String = "2026-09",
    through: String = "2026-12"
) -> MonthlyBalanceReport {
    MonthlyBalance.report(
        transactions: transactions, accounts: accounts, from: month(from), through: month(through), today: today)
}

private func row(_ report: MonthlyBalanceReport, _ text: String) -> MonthBalance? {
    report.months.first { $0.month == month(text) }
}

@Suite("Monthly balance (#39): income, spending, savings capacity")
struct MonthlyBalanceTests {
    @Test("a month key reads YYYY-MM and refuses anything else")
    func monthKey() {
        #expect(month("2026-02").description == "2026-02")
        #expect(MonthKey(LocalDay(iso: "2026-02-28")!) == month("2026-02"))
        for bad in ["2026-13", "2026-00", "2026-2", "26-02", "2026-02-01", "", "２０２６-02"] {
            #expect(MonthKey(iso: bad) == nil, "\(bad)")
        }
        #expect(month("2026-12").next == month("2027-01"))
        #expect(month("2026-01") < month("2026-12"))
        #expect(month("2026-01").previous == month("2025-12"))
        #expect(month("0001-01").previous == nil)
        #expect(month("9999-12").next == nil)
    }

    @Test("the first and last representable months do not trap")
    func extremeMonths() {
        let first = report([tx(1, 1, "0001-01-15", 10)], from: "0001-01", through: "0001-02")
        #expect(first.months.map(\.status) == [.complete, .noData])
        let far = MonthlyBalance.report(
            transactions: [], accounts: [1], from: month("9999-11"), through: month("9999-12"),
            today: LocalDay(iso: "9999-12-31")!)
        #expect(far.months.map(\.status) == [.noData, .partial])
    }

    @Test("sums income and spending per calendar month, balance = income + spending")
    func monthlySums() throws {
        let r = report(
            [
                tx(1, 1, "2026-10-01", 3000), tx(2, 1, "2026-10-15", -800.50), tx(3, 2, "2026-10-31", -199.50),
                tx(4, 1, "2026-11-01", 3000), tx(5, 1, "2026-11-30", -3500),
            ], from: "2026-10", through: "2026-11")
        let oct = try #require(row(r, "2026-10"))
        #expect(oct.income == 3000)
        #expect(oct.spending == -1000)
        #expect(oct.balance == 2000)
        #expect(oct.status == .complete)
        let nov = try #require(row(r, "2026-11"))
        #expect(nov.balance == -500)
        #expect(r.months.map(\.month) == [month("2026-10"), month("2026-11")])
    }

    @Test("leaves out transactions of accounts outside the scope, without an account, date or value")
    func scope() throws {
        let r = report(
            [
                tx(1, 1, "2026-10-01", 100), tx(2, 9, "2026-10-02", -5000),
                BankTransaction(id: 3, idAccount: nil, date: "2026-10-03", value: -1, wording: nil),
                BankTransaction(id: 4, idAccount: 1, date: nil, value: -1, wording: nil),
                BankTransaction(id: 5, idAccount: 1, date: "2026-10-04", value: nil, wording: nil),
                BankTransaction(id: 6, idAccount: 1, date: "not a day", value: -1, wording: nil),
            ], from: "2026-10", through: "2026-10")
        let oct = try #require(row(r, "2026-10"))
        #expect(oct.income == 100)
        #expect(oct.spending == 0)
    }

    @Test("an internal transfer between two accounts of the scope is left out")
    func transferExcluded() throws {
        let r = report(
            [tx(1, 1, "2026-10-01", 2000), tx(2, 1, "2026-10-10", -500), tx(3, 2, "2026-10-12", 500)],
            from: "2026-10", through: "2026-10")
        let oct = try #require(row(r, "2026-10"))
        #expect(oct.income == 2000)
        #expect(oct.spending == 0)
        #expect(r.transferIDs == [2, 3])
    }

    @Test(
        "a pair is not a transfer when too far apart, on the same account or leaving the scope",
        arguments: [
            ([tx(2, 1, "2026-10-10", -500), tx(3, 2, "2026-10-14", 500)], Set([1, 2])),  // 4 days
            ([tx(2, 1, "2026-10-10", -500), tx(3, 2, "2026-10-06", 500)], Set([1, 2])),  // 4 days before
            ([tx(2, 1, "2026-10-10", -500), tx(3, 1, "2026-10-10", 500)], Set([1, 2])),  // same account
            ([tx(2, 1, "2026-10-10", -500), tx(3, 2, "2026-10-10", 500)], Set([1])),  // partner's account
            ([tx(2, 1, "2026-10-10", -500), tx(3, 2, "2026-10-10", 499.99)], Set([1, 2])),  // other amount
        ])
    func notATransfer(transactions: [BankTransaction], accounts: Set<Int>) throws {
        let r = report(transactions, accounts: accounts, from: "2026-10", through: "2026-10")
        #expect(r.transferIDs.isEmpty)
        #expect(try #require(row(r, "2026-10")).spending == -500)
    }

    @Test("the 3-day window is inclusive, both ways")
    func windowEdge() {
        let early = report(
            [tx(3, 2, "2026-10-07", 500), tx(2, 1, "2026-10-10", -500)], from: "2026-10", through: "2026-10")
        #expect(early.transferIDs == [2, 3])
    }

    @Test("transfers pair one to one, the closest in time first")
    func oneToOne() throws {
        let r = report(
            [
                tx(1, 1, "2026-10-10", -500), tx(2, 2, "2026-10-12", 500), tx(3, 2, "2026-10-10", 500),
                tx(4, 1, "2026-10-11", -500),
            ], from: "2026-10", through: "2026-10")
        #expect(r.transferIDs == [1, 2, 3, 4])
        let lone = report(
            [tx(1, 1, "2026-10-10", -500), tx(2, 2, "2026-10-11", 500), tx(3, 2, "2026-10-11", 500)],
            from: "2026-10", through: "2026-10")
        #expect(lone.transferIDs == [1, 2])
        #expect(try #require(row(lone, "2026-10")).income == 500)
    }

    @Test("a transfer across a month edge and the period edge is still matched")
    func transferAcrossEdges() throws {
        let r = report(
            [tx(1, 1, "2026-09-30", -700), tx(2, 2, "2026-10-01", 700), tx(3, 1, "2026-10-05", 10)],
            from: "2026-10", through: "2026-10")
        #expect(r.transferIDs == [1, 2])
        #expect(try #require(row(r, "2026-10")).income == 10)
    }

    @Test("the current month is partial and stays out of the average; later months are not listed")
    func partialMonth() throws {
        let r = report(
            [
                tx(1, 1, "2026-10-01", 1000), tx(2, 1, "2026-11-01", 3000), tx(3, 1, "2026-12-02", -9000),
            ], from: "2026-10", through: "2027-02")
        #expect(r.months.map(\.month).last == month("2026-12"))
        #expect(try #require(row(r, "2026-12")).status == .partial)
        #expect(r.countedMonths == 2)
        #expect(r.savingsTotal == 4000)
        #expect(r.averagePerMonth == 2000)
    }

    @Test("a month without any transaction in the scope is no data, not zero spending")
    func noData() throws {
        let r = report(
            [tx(1, 1, "2026-09-01", 1000), tx(2, 1, "2026-11-01", 3000)], from: "2026-09", through: "2026-11")
        #expect(try #require(row(r, "2026-10")).status == .noData)
        #expect(r.countedMonths == 2)
        #expect(r.averagePerMonth == 2000)
    }

    @Test("an account silent between two months with transactions marks a gap")
    func gap() throws {
        let r = report(
            [
                tx(1, 1, "2026-09-01", 100), tx(2, 2, "2026-09-02", -10),
                tx(3, 1, "2026-10-01", 100),
                tx(4, 1, "2026-11-01", 100), tx(5, 2, "2026-11-02", -10),
            ], from: "2026-09", through: "2026-11")
        #expect(try #require(row(r, "2026-10")).status == .gap(accounts: [2]))
        #expect(try #require(row(r, "2026-09")).status == .complete)
        #expect(r.countedMonths == 2)
        let dormant = report(
            [tx(1, 1, "2026-09-01", 100), tx(2, 2, "2026-09-02", -10), tx(3, 1, "2026-10-01", 100)],
            from: "2026-09", through: "2026-11")
        #expect(try #require(row(dormant, "2026-10")).status == .complete)
    }

    @Test("a month whose only movements are transfers still has data, at zero")
    func transfersOnly() throws {
        let r = report(
            [tx(1, 1, "2026-10-10", -500), tx(2, 2, "2026-10-10", 500)], from: "2026-10", through: "2026-10")
        let oct = try #require(row(r, "2026-10"))
        #expect(oct.status == .complete)
        #expect(oct.balance == 0)
    }

    @Test("no transaction at all: every month is no data, nothing counted, no average")
    func empty() {
        let r = report([], from: "2026-09", through: "2026-11")
        #expect(r.months.allSatisfy { $0.status == .noData })
        #expect(r.isEmpty)
        #expect(r.countedMonths == 0)
        #expect(r.savingsTotal == 0)
        #expect(r.averagePerMonth == nil)
        #expect(report([], from: "2026-11", through: "2026-09").months.isEmpty)
    }

    @Test("the average is exact in decimal")
    func decimalAverage() {
        let r = report(
            [tx(1, 1, "2026-09-01", 100), tx(2, 1, "2026-10-01", 100), tx(3, 1, "2026-11-01", 100.01)],
            from: "2026-09", through: "2026-11")
        #expect(r.savingsTotal == Decimal(string: "300.01"))
        #expect(r.averagePerMonth == Decimal(string: "300.01")! / 3)
    }
}
