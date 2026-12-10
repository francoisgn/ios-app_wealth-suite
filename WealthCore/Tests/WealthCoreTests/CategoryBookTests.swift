import Foundation
import Testing

@testable import WealthCore

@Suite("Categories, manual transaction categories and budgets from /api/user-data (#38, #9)")
struct CategoryBookTests {
    @Test("categories, pins and budgets are read from their rows; other kinds change nothing")
    func decoding() {
        var book = CategoryBook()
        book.apply(userDataRows(sampleCategories))
        book.apply(
            userDataRows(
                """
                [{"seq": 6, "kind": "transaction", "item": 501, "field": "category", "value": "groceries",
                  "source": "iphone", "updated_at": "2026-12-01T10:00:00Z", "later_field": [1]},
                 {"seq": 7, "kind": "budget", "item": "food", "field": "data",
                  "value": {"amount": 400, "currency": "EUR", "rollover": true, "later_key": 1}},
                 {"seq": 8, "kind": "account", "item": 12, "field": "assignment", "value": {"owner": "me", "share": 100}},
                 {"seq": 9, "kind": "manual", "item": "food", "field": "data", "value": {"label": "x", "kind": "spending"}}]
                """))
        #expect(book.categories.count == 5)
        #expect(
            book.categories["groceries"]
                == UserCategory(id: "groceries", label: "Groceries", kind: .spending, parent: "food"))
        #expect(book.categories["salary"]?.kind == .income)
        #expect(book.categories["food"]?.parent == nil)
        #expect(book.transactionCategories == [501: "groceries"])
        #expect(book.budgets == ["food": Budget(amount: 400, currency: "EUR", rollover: true)])
        #expect(book.category(of: 501)?.id == "groceries")
        #expect(book.category(of: 502) == nil)
        #expect(book.children(of: "food").map(\.id) == ["groceries", "restaurants"])
        #expect(book.topLevel(of: "groceries")?.id == "food")
        #expect(book.topLevel(of: "home")?.id == "home")
    }

    @Test("the last row wins; a null value removes the category, the pin or the budget")
    func lastRowWins() {
        var book = sampleBook(pins: [501: "groceries"])
        book.apply(
            userDataRows(
                """
                [{"seq": 10, "kind": "budget", "item": "home", "field": "data",
                  "value": {"amount": 900.5, "currency": "EUR", "rollover": false}},
                 {"seq": 11, "kind": "category", "item": "home", "field": "data",
                  "value": {"label": "Housing", "kind": "spending"}},
                 {"seq": 12, "kind": "transaction", "item": 501, "field": "category", "value": "restaurants"},
                 {"seq": 13, "kind": "transaction", "item": 502, "field": "category", "value": "home"}]
                """))
        #expect(book.categories["home"]?.label == "Housing")
        #expect(book.transactionCategories == [501: "restaurants", 502: "home"])
        #expect(book.budgets["home"]?.amount == Decimal(string: "900.5"))
        book.apply(
            userDataRows(
                """
                [{"seq": 14, "kind": "transaction", "item": 502, "field": "category", "value": null},
                 {"seq": 15, "kind": "budget", "item": "home", "field": "data", "value": null},
                 {"seq": 16, "kind": "category", "item": "home", "field": "data", "value": null}]
                """))
        #expect(book.categories["home"] == nil)
        #expect(book.transactionCategories == [501: "restaurants"])
        #expect(book.budgets.isEmpty)
    }

    @Test("a value this version cannot read removes the entry instead of failing or keeping a stale one")
    func tolerant() {
        var book = sampleBook(pins: [501: "home"])
        book.apply(
            userDataRows(
                """
                [{"seq": 20, "kind": "category", "item": "home", "field": "data",
                  "value": {"label": "Home", "kind": "transfer"}},
                 {"seq": 21, "kind": "category", "item": "food", "field": "data", "value": {"kind": "spending"}},
                 {"seq": 22, "kind": "category", "item": 7, "field": "data", "value": {"label": "n", "kind": "income"}},
                 {"seq": 23, "kind": "budget", "item": "salary", "field": "data",
                  "value": {"amount": "12", "currency": "EUR", "rollover": true}},
                 {"seq": 24, "kind": "budget", "item": "groceries", "field": "data",
                  "value": {"amount": -1, "currency": "EUR", "rollover": true}},
                 {"seq": 25, "kind": "transaction", "item": "abc", "field": "category", "value": "home"},
                 {"seq": 26, "kind": "transaction", "item": 503, "field": "category", "value": 4},
                 {"kind": "category"}, {}]
                """))
        #expect(book.categories.keys.sorted() == ["groceries", "restaurants", "salary"])
        #expect(book.budgets.isEmpty)
        // the pin on a category that is no longer known stays stored, but reads as uncategorised
        #expect(book.transactionCategories == [501: "home"])
        #expect(book.category(of: 501) == nil)
        // a child whose parent is unknown stands as its own top level
        #expect(book.topLevel(of: "groceries")?.id == "groceries")
    }

    @Test("what uses a category: pinned transactions (held or not), children, budget")
    func usage() {
        var book = sampleBook(pins: [1: "food", 2: "food", 3: "groceries", 9: "food"])
        book.apply(
            userDataRows(
                """
                [{"kind": "budget", "item": "food", "field": "data",
                  "value": {"amount": 400, "currency": "EUR", "rollover": false}}]
                """))
        let held = [bankTx(1, 1, "2026-11-02", -10), bankTx(2, 1, "2026-12-01", -20), bankTx(3, 1, "2026-12-02", -5)]
        let usage = book.usage(of: "food", transactions: held)
        #expect(usage.transactions.map(\.id) == [2, 1])
        #expect(usage.unlistedTransactions == [9])
        #expect(usage.children.map(\.id) == ["groceries", "restaurants"])
        #expect(usage.budget?.amount == 400)
        #expect(!usage.isEmpty)
        #expect(book.usage(of: "salary", transactions: held).isEmpty)
    }
}
