import Foundation
import Testing

@testable import WealthCore

private let today = LocalDay(iso: "2026-12-10")!
private let us = Locale(identifier: "en_US_POSIX")

private func account(_ id: Int, currency: String? = "EUR", name: String? = nil, disabled: Bool = false) -> Account {
    let code = currency.map { "\"\($0)\"" } ?? "null"
    let json =
        #"{"id": \#(id), "name": "\#(name ?? "Account \(id)")", "type": "checking", "currency": \#(code), "disabled": \#(disabled)}"#
    // swift-format-ignore: NeverUseForceTry
    return try! JSONDecoder().decode(Account.self, from: Data(json.utf8))
}

private func euros(_ value: Decimal) -> String { SummaryPresentation.format(value, "EUR", us) }

private let transactions = [
    bankTx(1, 1, "2026-11-03", -60), bankTx(2, 1, "2026-11-20", -40), bankTx(3, 1, "2026-12-02", -30),
    bankTx(4, 1, "2026-12-03", -25), bankTx(5, 1, "2026-12-04", 10), bankTx(6, 1, "2026-12-05", -700),
    bankTx(7, 1, "2026-12-01", 3000), bankTx(8, 1, "2026-12-06", -15), bankTx(9, 1, "2026-12-07", 50),
]
private let pins = [
    1: "groceries", 2: "restaurants", 3: "groceries", 4: "food", 5: "groceries", 6: "home", 7: "salary",
]

private func analysis(
    _ period: SpendingPeriod = .currentMonth, transactions rows: [BankTransaction] = transactions,
    accounts: [Account] = [account(1), account(2)], book: CategoryBook = sampleBook(pins: pins)
) -> SpendingAnalysis {
    SpendingAnalysis(transactions: rows, accounts: accounts, period: period, book: book, today: today)
}

@Suite("Spending screen (#38): periods")
struct SpendingPeriodTests {
    @Test("the five presets, in months")
    func months() {
        let expected: [(SpendingPeriod, String, String)] = [
            (.currentMonth, "2026-12", "2026-12"), (.previousMonth, "2026-11", "2026-11"),
            (.threeMonths, "2026-10", "2026-12"), (.sixMonths, "2026-07", "2026-12"), (.year, "2026-01", "2026-12"),
        ]
        #expect(SpendingPeriod.allCases == expected.map(\.0))
        for (period, from, through) in expected {
            #expect(period.scope(today: today).months(today: today) == monthKey(from)...monthKey(through))
        }
        let january = LocalDay(iso: "2026-01-31")!
        #expect(
            SpendingPeriod.previousMonth.scope(today: january).months(today: january)
                == monthKey("2025-12")...monthKey("2025-12"))
    }
}

@Suite("Spending screen (#38): what it shows")
struct SpendingPresentationTests {
    @Test("rows: name, amount, share, number of transactions; a refund lowers its category; Uncategorised always there")
    func rows() {
        let p = analysis().presentation(side: .spending, locale: us)
        #expect(p.rows.map(\.title) == ["Home", "Food", "Uncategorised"])
        #expect(p.rows.map(\.id) == [.category("home"), .category("food"), .uncategorised])
        #expect(p.rows.map(\.amountText) == [euros(700), euros(45), euros(15)])
        #expect(p.rows.map(\.countText) == ["1 transaction", "3 transactions", "1 transaction"])
        #expect(p.rows.map(\.shareText) == ["92.1%", "5.9%", "2%"])
        #expect(p.totalText == euros(760))
        #expect(p.periodText == "December 2026")
        #expect(p.emptyText == nil)
        #expect(p.rows[2].colorSlot == nil)
        #expect(p.rows[0].colorSlot == CategoryColor.slot(of: "home"))
    }

    @Test("income: the same view, an uncategorised credit in its own row")
    func income() {
        let p = analysis().presentation(side: .income, locale: us)
        #expect(p.rows.map(\.title) == ["Salary", "Uncategorised"])
        #expect(p.totalText == euros(3050))
    }

    @Test("several months: the average counts complete months only; one month alone shows none")
    func average() {
        #expect(analysis().presentation(side: .spending, locale: us).averageText == nil)
        #expect(analysis(.previousMonth).presentation(side: .spending, locale: us).averageText == nil)
        let p = analysis(.threeMonths).presentation(side: .spending, locale: us)
        #expect(p.totalText == euros(860))
        // October has no data, December is in progress: November alone counts
        #expect(p.averageText == euros(100))
        #expect(p.periodText == "Oct 2026 – Dec 2026")
        let onlyNow = analysis(.threeMonths, transactions: [bankTx(1, 1, "2026-12-02", -5)])
            .presentation(side: .spending, locale: us)
        #expect(onlyNow.averageText == nil && onlyNow.averageNote == "No complete month in this period yet.")
        #expect(p.averageNote == "Average per month, complete months only")
    }

    @Test("nothing on this side in the period: words, no chart")
    func empty() {
        let p = analysis(transactions: [bankTx(1, 1, "2026-11-03", -5)]).presentation(side: .spending, locale: us)
        #expect(p.emptyText == "No spending in this period.")
        #expect(p.rows.isEmpty && p.slices.isEmpty && p.bars.isEmpty)
        #expect(
            analysis(transactions: []).presentation(side: .income, locale: us).emptyText == "No income in this period.")
    }

    @Test("donut: positive rows only, their parts add up to one")
    func slices() {
        let refund = transactions + [bankTx(20, 1, "2026-12-08", 900)]
        let p = analysis(transactions: refund, book: sampleBook(pins: pins.merging([20: "home"]) { $1 }))
            .presentation(side: .spending, locale: us)
        // home = 700 − 900: listed, not drawn
        #expect(p.rows.last?.id == .category("home"))
        #expect(p.slices.map(\.id) == [.category("food"), .uncategorised])
        #expect(abs(p.slices.map(\.fraction).reduce(0, +) - 1) < 0.000_001)
        // the total is negative: no share, never a wrong one
        #expect(p.rows.allSatisfy { $0.shareText == nil })
    }

    @Test("a tap on the donut names the slice under it")
    func sliceAt() {
        let p = analysis().presentation(side: .spending, locale: us)
        // home 92.1 %, food 5.9 %, uncategorised 2 %
        #expect(p.slice(at: 0) == .category("home") && p.slice(at: 0.92) == .category("home"))
        #expect(p.slice(at: 0.95) == .category("food"))
        #expect(p.slice(at: 0.99) == .uncategorised && p.slice(at: 1) == .uncategorised)
        #expect(p.slice(at: 1.01) == nil && p.slice(at: -0.1) == nil)
    }

    @Test("bars: one per month, one segment per category, refunds stacked under zero")
    func bars() {
        let rows = transactions + [bankTx(20, 1, "2026-11-08", 900)]
        let p = analysis(.threeMonths, transactions: rows, book: sampleBook(pins: pins.merging([20: "home"]) { $1 }))
            .presentation(side: .spending, locale: us)
        #expect(p.bars.map(\.id) == ["2026-10", "2026-11", "2026-12"])
        #expect(p.bars.map(\.title) == ["Oct", "Nov", "Dec"])
        #expect(p.bars[0].segments.isEmpty)
        #expect(p.bars[1].segments.map(\.id) == [.category("food"), .category("home")])
        #expect(p.bars[1].segments.map(\.start) == [0, 0])
        #expect(p.bars[1].segments.map(\.end) == [100, -900])
        let december = p.bars[2].segments
        #expect(december.map(\.end).max() == 760)
        #expect(zip(december, december.dropFirst()).allSatisfy { $0.end == $1.start })
        #expect(p.bars[2].totalText == euros(760))
    }

    @Test("the chart in one sentence for VoiceOver")
    func summary() {
        let text = analysis().presentation(side: .spending, locale: us).chartSummary
        #expect(text.contains("Home 92.1%") && text.contains("Food 5.9%") && text.contains(euros(760)))
    }

    @Test("one currency: accounts in another one are left out and named, never summed")
    func currencies() {
        let mixed = analysis(
            transactions: transactions + [bankTx(30, 3, "2026-12-04", -999)],
            accounts: [account(1), account(2), account(3, currency: "USD")])
        #expect(mixed.currency == "EUR")
        let p = mixed.presentation(side: .spending, locale: us)
        #expect(p.totalText == euros(760))
        #expect(p.currencyNote == "Accounts in another currency are not counted: USD.")
        // silent when the other account has nothing in the period
        let quiet = analysis(accounts: [account(1), account(2), account(3, currency: "USD")])
        #expect(quiet.presentation(side: .spending, locale: us).currencyNote == nil)
        // an unknown currency never wins over a known one
        #expect(
            analysis(accounts: [account(1, currency: nil), account(2, currency: nil), account(3)]).currency == "EUR")
    }
}

@Suite("Spending screen (#38): drill-down")
struct SpendingDetailTests {
    @Test("a parent lists its children, then its transactions by day; count and amount are the row's")
    func parent() {
        let a = analysis()
        let row = a.presentation(side: .spending, locale: us).rows[1]
        let detail = a.detail(row.id, side: .spending, locale: us)!
        #expect(detail.title == "Food" && detail.amountText == row.amountText && detail.countText == row.countText)
        #expect(detail.children.map(\.title) == ["Directly in Food", "Groceries"])
        #expect(detail.children.map(\.id) == [.direct("food"), .category("groceries")])
        #expect(detail.children.allSatisfy { $0.colorSlot == row.colorSlot })
        #expect(detail.days.map(\.id) == ["2026-12-04", "2026-12-03", "2026-12-02"])
        #expect(detail.days.flatMap(\.rows).count == row.count)
        #expect(detail.days.flatMap(\.rows).map(\.categoryTitle) == ["Groceries", "Food", "Groceries"])
        #expect(detail.days[0].rows[0].accountName == "Account 1")
        // signed, as on the account
        #expect(detail.days[1].rows[0].amountText == euros(-25))
    }

    @Test("every row at every level opens on its own transactions")
    func everyRow() {
        let a = analysis(.year)
        for side in [SpendingSide.spending, .income] {
            for row in a.presentation(side: side, locale: us).rows {
                let detail = a.detail(row.id, side: side, locale: us)!
                #expect(detail.days.flatMap(\.rows).count == row.count)
                for child in detail.children {
                    let inner = a.detail(child.id, side: side, locale: us)
                    #expect(inner?.amountText == child.amountText)
                    #expect(inner?.days.flatMap(\.rows).count == child.count)
                    #expect(inner?.children.isEmpty == true)
                }
            }
        }
    }

    @Test("uncategorised opens too; a category with nothing left gives none")
    func edges() {
        let detail = analysis().detail(.uncategorised, side: .spending, locale: us)
        #expect(detail?.days.flatMap(\.rows).map(\.id) == [8])
        #expect(detail?.days[0].rows[0].categoryID == nil)
        #expect(analysis().detail(.category("restaurants"), side: .spending, locale: us) == nil)
    }
}

@Suite("Category colours: fixed to the category")
struct CategoryColorTests {
    @Test("the slot depends on the id alone and stays the same across versions")
    func stable() {
        // FNV-1a 32 bits mod 7: changing it would repaint every user's categories
        #expect(CategoryColor.slot(of: "a") == Int(0xE40C_292C as UInt32 % 7) + 1)
        #expect((1...200).allSatisfy { (1...CategoryColor.count).contains(CategoryColor.slot(of: "c\($0)")) })
    }

    @Test("new categories take the colours not used yet, then the least used")
    func spread() {
        var used: [String] = []
        for _ in 0..<14 { used.append(CategoryColor.newID(besides: used) { UUID().uuidString.lowercased() }) }
        #expect(Set(used.prefix(7).map(CategoryColor.slot)).count == 7)
        #expect(Set(used.suffix(7).map(CategoryColor.slot)).count == 7)
        // a generator that never varies still ends
        #expect(CategoryColor.newID(besides: ["same"]) { "same" } == "same")
    }
}
