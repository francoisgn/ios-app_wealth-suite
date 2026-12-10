import Foundation
import Testing

@testable import WealthCore

private func change(_ seq: Int, _ category: String, _ madeAt: String, _ value: String) -> String {
    """
    {"seq": \(seq), "kind": "budget", "item": "\(category)", "field": "data", "actor": "iphone",
     "made_at": "\(madeAt)", "applied_at": "\(madeAt)", "value": \(value)}
    """
}

private func budget(_ amount: Decimal, rollover: Bool = false, currency: String = "EUR") -> String {
    "{\"amount\": \(amount), \"currency\": \"\(currency)\", \"rollover\": \(rollover)}"
}

private func makePlan(_ changes: String...) -> BudgetPlan {
    BudgetPlan(history: userDataRows("[" + changes.joined(separator: ",") + "]"))
}

@Suite("Budget per month (#9, budget.model)")
struct BudgetMonthTests {
    @Test("a standing amount applies from the month it is set; past months keep theirs")
    func standingAmount() {
        let plan = makePlan(
            change(1, "food", "2026-09-14T08:00:00+02:00", budget(300)),
            change(2, "food", "2026-11-02T08:00:00Z", budget(350)),
            change(3, "food", "2026-11-28T08:00:00Z", budget(400)),
            change(4, "home", "2026-10-01T00:00:00Z", budget(900)),
            change(5, "home", "2026-12-03T00:00:00Z", "null"),
            change(6, "food", "not a date", budget(1)),
            """
            {"seq": 7, "kind": "category", "item": "food", "field": "data", "made_at": "2026-01-01T00:00:00Z",
             "value": {"label": "Food", "kind": "spending"}}
            """)
        #expect(plan.budget(of: "food", in: monthKey("2026-08")) == nil)
        #expect(plan.budget(of: "food", in: monthKey("2026-09"))?.amount == 300)
        #expect(plan.budget(of: "food", in: monthKey("2026-10"))?.amount == 300)
        #expect(plan.budget(of: "food", in: monthKey("2026-11"))?.amount == 400)
        #expect(plan.budget(of: "food", in: monthKey("2027-06"))?.amount == 400)
        #expect(plan.budget(of: "home", in: monthKey("2026-11"))?.amount == 900)
        #expect(plan.budget(of: "home", in: monthKey("2026-12")) == nil)
        #expect(plan.budget(of: "salary", in: monthKey("2026-12")) == nil)
    }

    private let transactions = [
        bankTx(1, 1, "2026-10-05", -250), bankTx(2, 1, "2026-11-05", -380), bankTx(3, 1, "2026-12-05", -100),
        bankTx(4, 1, "2026-12-06", -50), bankTx(5, 1, "2026-12-07", 20), bankTx(6, 1, "2026-12-08", -40),
        bankTx(7, 1, "2026-12-08", -500), bankTx(8, 2, "2026-12-09", 500),
        bankTx(9, 1, "2026-12-09", -60, type: "summary_card"),
    ]
    private let book = sampleBook(pins: [
        1: "groceries", 2: "groceries", 3: "groceries", 4: "restaurants", 5: "groceries", 6: "food", 7: "food",
        9: "food",
    ])

    private func lines(_ month: String, _ plan: BudgetPlan, earliest: String? = nil) -> [BudgetLine] {
        BudgetMonth.lines(
            month: monthKey(month), plan: plan, book: book, transactions: transactions, accounts: [1, 2],
            earliest: earliest.map(monthKey))
    }

    @Test("spent, remaining and over; a parent covers its children; transfers and card summaries left out")
    func figures() {
        let plan = makePlan(
            change(1, "food", "2026-10-01T00:00:00Z", budget(300)),
            change(2, "restaurants", "2026-12-01T00:00:00Z", budget(30)),
            change(3, "home", "2026-12-01T00:00:00Z", budget(900)),
            change(4, "salary", "2026-12-01T00:00:00Z", budget(100)),
            change(5, "gone", "2026-12-01T00:00:00Z", budget(100)))
        let december = lines("2026-12", plan)
        #expect(december.map(\.category) == ["food", "home", "restaurants"])
        let food = december[0]
        // groceries 100 − 20 (refund), restaurants 50, food itself 40
        #expect(food.spent == 170)
        #expect(food.budgeted == 300)
        #expect(food.carried == 0)
        #expect(food.remaining == 130)
        #expect(food.over == 0)
        #expect(food.currency == "EUR")
        #expect(december[1].spent == 0)
        #expect(december[1].remaining == 900)
        #expect(december[2].spent == 50)
        #expect(december[2].remaining == -20)
        #expect(december[2].over == 20)
        let november = lines("2026-11", plan)
        #expect(november.map(\.category) == ["food"])
        #expect(november[0].over == 80)
    }

    @Test("rollover carries what is left or overspent into the next month, per category")
    func rollover() {
        let plan = makePlan(
            change(1, "food", "2026-10-01T00:00:00Z", budget(300, rollover: true)),
            change(2, "home", "2026-10-01T00:00:00Z", budget(900)))
        // October: 300 − 250 = 50 left; November: 300 + 50 − 380 = −30; December: 300 − 30 − 170
        #expect(lines("2026-10", plan)[0].carried == 0)
        #expect(lines("2026-11", plan)[0].carried == 50)
        #expect(lines("2026-11", plan)[0].available == 350)
        let december = lines("2026-12", plan)
        #expect(december[0].carried == -30)
        #expect(december[0].remaining == 100)
        #expect(december[1].carried == 0)
        #expect(december[1].remaining == 900)
        // nothing is carried from a month the phone does not hold in full
        #expect(lines("2026-12", plan, earliest: "2026-12")[0].carried == 0)
        #expect(lines("2026-12", plan, earliest: "2026-11")[0].carried == -80)
    }

    @Test("rollover follows the flag of each month and stops where there was no budget")
    func rolloverChanges() {
        // off in October, on from November: the month that has the flag receives, so November gets October's 50
        var plan = makePlan(
            change(1, "food", "2026-10-01T00:00:00Z", budget(300)),
            change(2, "food", "2026-11-10T00:00:00Z", budget(300, rollover: true)))
        #expect(lines("2026-11", plan)[0].carried == 50)
        #expect(lines("2026-12", plan)[0].carried == -30)
        // switched off in December: nothing comes in
        plan = makePlan(
            change(1, "food", "2026-10-01T00:00:00Z", budget(300, rollover: true)),
            change(2, "food", "2026-12-01T00:00:00Z", budget(300)))
        #expect(lines("2026-12", plan)[0].carried == 0)
        // removed in November, set again in December: a fresh start
        plan = makePlan(
            change(1, "food", "2026-10-01T00:00:00Z", budget(300, rollover: true)),
            change(2, "food", "2026-11-01T00:00:00Z", "null"),
            change(3, "food", "2026-12-01T00:00:00Z", budget(300, rollover: true)))
        #expect(lines("2026-11", plan).isEmpty)
        #expect(lines("2026-12", plan)[0].carried == 0)
        // another currency: amounts of two currencies are never added
        plan = makePlan(
            change(1, "food", "2026-10-01T00:00:00Z", budget(300, rollover: true)),
            change(2, "food", "2026-12-01T00:00:00Z", budget(300, rollover: true, currency: "USD")))
        #expect(lines("2026-12", plan)[0].carried == 0)
    }

    @Test("one order rule: the rows come in server order, the last change wins, for the plan as for the book")
    func serverOrder() {
        // a later row made in an earlier month (client clocks differ): received last, so it wins
        let later = [
            change(1, "food", "2026-11-02T08:00:00Z", budget(400)),
            change(2, "food", "2026-10-02T08:00:00Z", budget(300)),
        ]
        var plan = makePlan(later[0], later[1])
        #expect(plan.budget(of: "food", in: monthKey("2026-09")) == nil)
        #expect(plan.budget(of: "food", in: monthKey("2026-10"))?.amount == 300)
        #expect(plan.budget(of: "food", in: monthKey("2026-12"))?.amount == 300)
        var book = CategoryBook()
        book.apply(userDataRows("[" + later.joined(separator: ",") + "]"))
        #expect(book.budgets["food"]?.amount == 300)
        // a clear made in October, received after a set made in November: both say there is no budget
        let cleared = [
            change(1, "food", "2026-11-02T08:00:00Z", budget(400)),
            change(2, "food", "2026-10-02T08:00:00Z", "null"),
        ]
        plan = makePlan(cleared[0], cleared[1])
        book = CategoryBook()
        book.apply(userDataRows("[" + cleared.joined(separator: ",") + "]"))
        #expect(plan.budget(of: "food", in: monthKey("2026-12")) == nil)
        #expect(book.budgets["food"] == nil)
    }

    @Test("a budget line follows the kind of the top-level category (budget.side)")
    func sideFollowsTopLevel() {
        var book = book
        book.apply(
            userDataRows(
                """
                [{"seq": 9, "kind": "category", "item": "tips", "field": "data",
                  "value": {"label": "Tips", "kind": "income", "parent": "food"}},
                 {"seq": 10, "kind": "category", "item": "bonus", "field": "data",
                  "value": {"label": "Bonus", "kind": "spending", "parent": "salary"}}]
                """))
        let plan = makePlan(
            change(1, "tips", "2026-12-01T00:00:00Z", budget(20)),
            change(2, "bonus", "2026-12-01T00:00:00Z", budget(20)),
            change(3, "salary", "2026-12-01T00:00:00Z", budget(20)))
        book.pin(transaction: 6, to: "tips")
        let december = BudgetMonth.lines(
            month: monthKey("2026-12"), plan: plan, book: book, transactions: transactions, accounts: [1, 2],
            earliest: nil)
        // tips: its own kind says income, its top level (food) says spending: a line, 40 spent
        #expect(december.map(\.category) == ["tips"])
        #expect(december[0].spent == 40)
    }

    @Test("a total counts the parent only: a child's spending and sub-limit are inside its envelope")
    func total() {
        let plan = makePlan(
            change(1, "food", "2026-10-01T00:00:00Z", budget(300)),
            change(2, "restaurants", "2026-12-01T00:00:00Z", budget(30)),
            change(3, "home", "2026-12-01T00:00:00Z", budget(900)),
            change(4, "groceries", "2026-10-01T00:00:00Z", budget(80)),
            change(5, "restaurants", "2026-10-01T00:00:00Z", budget(30)))
        let december = lines("2026-12", plan)
        #expect(december.map(\.category) == ["food", "groceries", "home", "restaurants"])
        let total = BudgetMonth.total(of: december, book: book)
        #expect(total.budgeted == 1200)
        #expect(total.spent == 170)
        #expect(total.remaining == 1030)
        // a child with a budget but no budgeted parent has no envelope above it: it counts itself
        let alone = BudgetMonth.total(of: december.filter { $0.category != "food" }, book: book)
        #expect(alone.budgeted == 1010)
        #expect(alone.spent == 130)  // home 0, groceries 100 − 20, restaurants 50
    }
}
