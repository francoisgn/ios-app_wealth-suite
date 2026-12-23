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
    accounts: [Account] = [account(1), account(2)], book: CategoryBook = sampleBook(pins: pins),
    currency: String? = nil,
    counted: Set<Int>? = nil
) -> SpendingAnalysis {
    SpendingAnalysis(
        transactions: rows, accounts: accounts, counted: counted, period: period, book: book, currency: currency,
        today: today)
}

@Suite("Spending screen (#38): periods")
struct SpendingPeriodTests {
    @Test("the five presets, in months: 3, 6 and 12 complete months, the current one left out")
    func months() {
        let expected: [(SpendingPeriod, String, String)] = [
            (.currentMonth, "2026-12", "2026-12"), (.previousMonth, "2026-11", "2026-11"),
            (.threeMonths, "2026-09", "2026-11"), (.sixMonths, "2026-06", "2026-11"), (.year, "2025-12", "2026-11"),
        ]
        #expect(SpendingPeriod.allCases == expected.map(\.0))
        for (period, from, through) in expected {
            #expect(period.scope(today: today).months(today: today) == monthKey(from)...monthKey(through))
        }
        let january = LocalDay(iso: "2026-01-31")!
        #expect(
            SpendingPeriod.previousMonth.scope(today: january).months(today: january)
                == monthKey("2025-12")...monthKey("2025-12"))
        #expect(
            SpendingPeriod.threeMonths.scope(today: january).months(today: january)
                == monthKey("2025-10")...monthKey("2025-12"))
        // the phone keeps 13 months: the longest preset is whole
        let start = CacheWindow.default.start(today: today)!
        #expect(MonthKey(start) < SpendingPeriod.year.scope(today: today).months(today: today).lowerBound)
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
        // December is in progress: not in the period at all
        #expect(p.totalText == euros(100))
        // September and October have no data: November alone counts
        #expect(p.averageText == euros(100))
        #expect(p.periodText == "Sep 2026 – Nov 2026")
        // a month where the regular account is silent is a gap: nothing complete to average
        let gap = analysis(
            .threeMonths,
            transactions: ["2026-03", "2026-04", "2026-05", "2026-06", "2026-07", "2026-08"].enumerated()
                .map { bankTx(100 + $0.offset, 1, "\($0.element)-02", -5) } + [bankTx(1, 2, "2026-11-02", -5)]
        ).presentation(side: .spending, locale: us)
        #expect(gap.averageText == nil && gap.averageNote == "No complete month in this period yet.")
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
        let drawn: Double = p.slices.map(\.fraction).reduce(0, +)
        #expect(abs(drawn - 1) < 0.000_001)
        // the total is negative and stays the true one; the shares are the donut's
        #expect(p.totalText == euros(-140))
        #expect(p.rows.map(\.shareText) == ["75%", "25%", "Refund"])
    }

    @Test("a net refund: the shares of the list are the parts of the donut, and add up to 100")
    func sharesWithRefund() {
        let rows = [
            bankTx(1, 1, "2026-12-01", -148), bankTx(2, 1, "2026-12-02", -1), bankTx(3, 1, "2026-12-03", 49),
        ]
        let p = analysis(transactions: rows, book: sampleBook(pins: [1: "groceries", 3: "home"]))
            .presentation(side: .spending, locale: us)
        #expect(p.totalText == euros(100))
        #expect(p.rows.map(\.title) == ["Food", "Uncategorised", "Home"])
        #expect(p.rows.map(\.shareText) == ["99.3%", "0.7%", "Refund"])
        #expect(p.rows.map(\.amountText) == [euros(148), euros(1), euros(-49)])
        #expect(p.slices.map { ($0.fraction * 1000).rounded() } == [993, 7])
        #expect(p.chartSummary.contains("Food 99.3%") && p.chartSummary.contains("Home refund \(euros(-49))"))
        // the income side has no refunds: money that went out of an income category
        let income = analysis(transactions: rows, book: sampleBook(pins: [1: "salary"]))
            .presentation(side: .income, locale: us)
        #expect(income.rows.map(\.shareText) == ["100%", "Paid back"])
    }

    @Test("sub-categories share their parent, not the whole side")
    func childShares() {
        let rows = [
            bankTx(1, 1, "2026-12-01", -90), bankTx(2, 1, "2026-12-02", -30), bankTx(3, 1, "2026-12-03", 20),
            bankTx(4, 1, "2026-12-04", -100),
        ]
        let a = analysis(
            transactions: rows, book: sampleBook(pins: [1: "groceries", 2: "food", 3: "restaurants", 4: "home"]))
        let food = a.detail(.category("food"), side: .spending, locale: us)!
        #expect(food.shareText == "50% of spending")
        #expect(food.children.map(\.shareText) == ["75%", "25%", "Refund"])
        #expect(a.detail(food.children[0].id, side: .spending, locale: us)?.shareText == "75% of Food")
        #expect(a.detail(food.children[2].id, side: .spending, locale: us)?.shareText == "Refund")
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

    @Test("a point of the donut: clockwise from the top, nothing in the hole nor outside the ring")
    func donutPosition() {
        func at(_ x: Double, _ y: Double) -> Double? {
            SpendingPresentation.donutPosition(x: x, y: y, radius: 100, hole: 60)
        }
        #expect(at(0, -80) == 0)
        #expect(abs((at(80, 0) ?? 9) - 0.25) < 0.000_001)
        #expect(abs((at(0, 80) ?? 9) - 0.5) < 0.000_001)
        #expect(abs((at(-80, 0) ?? 9) - 0.75) < 0.000_001)
        #expect(at(10, 10) == nil && at(100, 100) == nil)
    }

    @Test("bars: one per month, one segment per category, refunds stacked under zero")
    func bars() {
        let rows = transactions + [bankTx(20, 1, "2026-11-08", 900)]
        let p = analysis(.threeMonths, transactions: rows, book: sampleBook(pins: pins.merging([20: "home"]) { $1 }))
            .presentation(side: .spending, locale: us)
        #expect(p.bars.map(\.id) == ["2026-09", "2026-10", "2026-11"])
        #expect(p.bars.map(\.title) == ["Sep", "Oct", "Nov"])
        #expect(p.bars[0].segments.isEmpty)
        #expect(p.bars[2].segments.map(\.id) == [.category("food"), .category("home")])
        #expect(p.bars[2].segments.map(\.start) == [0, 0])
        #expect(p.bars[2].segments.map(\.end) == [100, -900])
        let now = analysis().presentation(side: .spending, locale: us).bars
        let december = now[0].segments
        #expect(now.count == 1 && december.map(\.end).max() == 760)
        #expect(zip(december, december.dropFirst()).allSatisfy { $0.end == $1.start })
        #expect(now[0].totalText == euros(760))
        // each month's figures in words: colour is never alone
        #expect(p.bars[2].segments.map(\.title) == ["Food", "Home"])
        #expect(p.bars[2].segments.map(\.amountText) == [euros(100), euros(-900)])
        #expect(p.bars[2].summary == "\(euros(-800)): Food \(euros(100)), Home \(euros(-900))")
        #expect(p.bars[0].summary == "Nothing")
        #expect(p.bars[2].segments[0].colorSlot == p.rows.first { $0.title == "Food" }?.colorSlot)
    }

    @Test("Uncategorised stays listed when everything has a category: at zero, not drawn; an empty side has no row")
    func uncategorisedAtZero() {
        let rows = [bankTx(1, 1, "2026-12-01", -60), bankTx(2, 1, "2026-12-02", -40)]
        let a = analysis(transactions: rows, book: sampleBook(pins: [1: "groceries", 2: "home"]))
        let p = a.presentation(side: .spending, locale: us)
        #expect(p.rows.map(\.title) == ["Food", "Home", "Uncategorised"])
        #expect(p.rows.last?.id == .uncategorised)
        #expect(p.rows.last?.amountText == euros(0))
        #expect(p.rows.last?.countText == "0 transactions" && p.rows.last?.shareText == "0%")
        #expect(p.slices.map(\.id) == [.category("food"), .category("home")])
        #expect(p.bars[0].segments.count == 2 && !p.chartSummary.contains("Uncategorised"))
        #expect(a.presentation(side: .income, locale: us).rows.isEmpty)
    }

    @Test("what nets to zero is neither a refund nor a share")
    func zeroNet() {
        let rows = [bankTx(1, 1, "2026-12-01", -10), bankTx(2, 1, "2026-12-05", 10)]
        let a = analysis(transactions: rows, book: sampleBook(pins: [1: "home", 2: "home"]))
        let p = a.presentation(side: .spending, locale: us)
        #expect(p.rows.first?.title == "Home" && p.rows.first?.shareText == nil)
        #expect(p.chartSummary.hasSuffix("Home \(euros(0))"))
        #expect(a.detail(.category("home"), side: .spending, locale: us)?.shareText == nil)
    }

    @Test("months are named in the calendar they are counted in, whatever the device's")
    func gregorianMonths() {
        let style = SpendingAnalysis.monthStyle(.wide, year: true, us)
        #expect(style.calendar == Calendar(identifier: .gregorian))
    }

    @Test("the chart in one sentence for VoiceOver")
    func summary() {
        let text = analysis().presentation(side: .spending, locale: us).chartSummary
        #expect(text.contains("Home 92.1%") && text.contains("Food 5.9%") && text.contains(euros(760)))
    }

    @Test("one currency at a time, never summed: the one with the most counted transactions first, then the user's")
    func currencies() {
        let accounts = [account(1, currency: "USD"), account(2, currency: "USD"), account(3), account(4, currency: "")]
        let rows = [
            bankTx(1, 1, "2026-12-01", -5), bankTx(2, 3, "2026-12-02", -7), bankTx(3, 3, "2026-12-03", -8),
            bankTx(4, 4, "2026-12-03", -9),
        ]
        let mine = analysis(transactions: rows, accounts: accounts)
        // two accounts in dollars, but the money moves in euros
        #expect(mine.currency == "EUR" && mine.currencies == ["EUR", "USD", "?"])
        #expect(mine.presentation(side: .spending, locale: us).totalText == euros(15))
        let dollars = analysis(transactions: rows, accounts: accounts, currency: "USD")
        #expect(
            dollars.presentation(side: .spending, locale: us).totalText == SummaryPresentation.format(5, "USD", us))
        // a chosen currency that left the accounts: back to the default
        #expect(analysis(transactions: rows, accounts: accounts, currency: "CHF").currency == "EUR")
        #expect(analysis().currencies == ["EUR"])
    }

    @Test("transfers do not make a currency the main one")
    func currencyCountsWhatCounts() {
        let accounts = [account(1), account(2), account(3, currency: "USD")]
        let rows = [
            bankTx(1, 1, "2026-12-01", -50), bankTx(2, 2, "2026-12-01", 50), bankTx(3, 3, "2026-12-02", -7),
        ]
        #expect(analysis(transactions: rows, accounts: accounts).currency == "USD")
    }

    @Test("as many transactions in two currencies: the first by name, a known one before the unknown one")
    func currencyTie() {
        let accounts = [account(1, currency: nil), account(2, currency: "USD"), account(3, currency: "CHF")]
        let rows = [
            bankTx(1, 1, "2026-12-01", -5), bankTx(2, 2, "2026-12-02", -6), bankTx(3, 3, "2026-12-03", -7),
        ]
        #expect(analysis(transactions: rows, accounts: accounts).currency == "CHF")
        #expect(analysis(transactions: rows, accounts: Array(accounts.prefix(2))).currency == "USD")
        #expect(analysis(transactions: [], accounts: accounts).currency == "CHF")
    }

    @Test("another currency is named only for a period where its accounts moved")
    func currencyNoteFollowsThePeriod() {
        let accounts = [account(1), account(3, currency: "USD")]
        let rows = transactions + [bankTx(30, 3, "2026-11-04", -999)]
        func note(_ period: SpendingPeriod) -> String? {
            analysis(period, transactions: rows, accounts: accounts).presentation(side: .spending, locale: us)
                .currencyNote
        }
        #expect(note(.currentMonth) == nil)
        #expect(note(.previousMonth) == "Not counted here: accounts in USD.")
    }

    @Test("the other currencies are named, the unknown one in words; the note on transfers is true")
    func currencyNotes() {
        let accounts = [account(1), account(3, currency: "USD"), account(4, currency: nil)]
        let rows = transactions + [bankTx(30, 3, "2026-12-04", -999), bankTx(31, 4, "2026-12-04", -1)]
        let p = analysis(transactions: rows, accounts: accounts).presentation(side: .spending, locale: us)
        #expect(p.totalText == euros(760))
        #expect(p.currencyNote == "Not counted here: accounts in USD, accounts without a known currency.")
        #expect(
            p.transferNote
                == "Transfers between the accounts counted here are left out. One to an account in another currency "
                + "counts as spending.")
        let income = analysis(transactions: rows, accounts: accounts).presentation(side: .income, locale: us)
        #expect(income.transferNote.hasSuffix("One from an account in another currency counts as income."))
        // nothing moved there in the period: no note, but the transfer rule still holds
        let quiet = analysis(accounts: accounts).presentation(side: .spending, locale: us)
        #expect(quiet.currencyNote == nil && quiet.transferNote == p.transferNote)
        #expect(
            analysis().presentation(side: .spending, locale: us).transferNote
                == "Transfers between the accounts counted here are left out.")
        #expect(
            SpendingAnalysis.currencyName("?") == "Unknown currency" && SpendingAnalysis.currencyName("EUR") == "EUR")
    }
}

@Suite("Spending screen (#38, #37): accounts left out")
struct SpendingLeftOutTests {
    private let accounts = [account(1), account(2), account(3, name: "PEA"), account(4, currency: "USD")]
    private let rows = [
        bankTx(101, 1, "2026-12-01", -50),
        // to the PEA, left out; to the other counted account; a purchase inside the PEA
        bankTx(102, 1, "2026-12-02", -200), bankTx(103, 3, "2026-12-03", 200),
        bankTx(104, 1, "2026-12-04", -30), bankTx(105, 2, "2026-12-04", 30),
        bankTx(106, 3, "2026-12-05", -180),
        // back from it, last month
        bankTx(107, 3, "2026-11-05", -70), bankTx(108, 1, "2026-11-06", 70),
    ]

    @Test("money moved to an account left out stays spending (balance.transfer-window), and the screen says how much")
    func moved() {
        let a = analysis(transactions: rows, accounts: accounts, counted: [1, 2, 4])
        let p = a.presentation(side: .spending, locale: us)
        #expect(p.totalText == euros(250))
        #expect(p.movedNote == "Includes \(euros(200)) moved to your accounts left out (1 transfer).")
        #expect(p.transferNote.hasSuffix("One to an account left out or in another currency counts as spending."))
        let day = a.detail(.uncategorised, side: .spending, locale: us)!.days.flatMap(\.rows)
        #expect(day.map(\.movedText) == ["To PEA, left out", nil])
        // nothing of it on the other side
        #expect(a.presentation(side: .income, locale: us).movedNote == nil)
    }

    @Test("money that came back from one is income, said too; only the period's transfers are named")
    func cameBack() {
        let a = analysis(.previousMonth, transactions: rows, accounts: accounts, counted: [1, 2, 4])
        let p = a.presentation(side: .income, locale: us)
        #expect(p.totalText == euros(70))
        #expect(p.movedNote == "Includes \(euros(70)) from your accounts left out (1 transfer).")
        #expect(a.detail(.uncategorised, side: .income, locale: us)?.days[0].rows[0].movedText == "From PEA, left out")
        #expect(a.presentation(side: .spending, locale: us).movedNote == nil)
    }

    @Test("every account counted: the transfer leaves the figures, and nothing more is said")
    func allCounted() {
        let p = analysis(transactions: rows, accounts: accounts, counted: [1, 2, 3, 4])
            .presentation(side: .spending, locale: us)
        #expect(p.totalText == euros(230))
        #expect(p.movedNote == nil && !p.transferNote.contains("left out or"))
        #expect(
            analysis(transactions: rows, accounts: accounts).presentation(side: .spending, locale: us).totalText
                == p.totalText)
    }

    @Test("the currencies are those of the accounts counted")
    func currencies() {
        #expect(analysis(transactions: rows, accounts: accounts, counted: [1, 2, 3]).currencies == ["EUR"])
        #expect(analysis(transactions: rows, accounts: accounts, counted: []).currencies.isEmpty)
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
        #expect(detail.children.map(\.id) == [.direct("food"), .child("groceries", of: "food")])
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
            // "Uncategorised" at zero has nothing to open
            for row in a.presentation(side: side, locale: us).rows where row.count > 0 {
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

    @Test("a category that is both a row and a child opens the row that was tapped")
    func fullPath() {
        // `middle` sits under `top` and has a child of its own: more than the two levels the backend allows
        let book = CategoryBook(
            categories: [
                UserCategory(id: "top", label: "Top", kind: .spending),
                UserCategory(id: "middle", label: "Middle", kind: .spending, parent: "top"),
                UserCategory(id: "leaf", label: "Leaf", kind: .spending, parent: "middle"),
            ], transactionCategories: [1: "middle", 2: "leaf"])
        let a = analysis(
            transactions: [bankTx(1, 1, "2026-12-01", -10), bankTx(2, 1, "2026-12-02", -3)], book: book)
        let rows = a.presentation(side: .spending, locale: us).rows
        #expect(rows.map(\.id) == [.category("top"), .category("middle"), .uncategorised])
        let child = a.detail(.category("top"), side: .spending, locale: us)!.children[0]
        #expect(child.id == .child("middle", of: "top"))
        #expect(a.detail(child.id, side: .spending, locale: us)?.amountText == euros(10))
        #expect(a.detail(.category("middle"), side: .spending, locale: us)?.amountText == euros(3))
        #expect(rows[0].colorSlot == CategoryColor.slot(of: "top"))
        #expect(rows[1].colorSlot == CategoryColor.slot(of: "middle"))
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
