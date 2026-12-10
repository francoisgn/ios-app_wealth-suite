import Foundation

@testable import WealthCore

/// Rows of `GET /api/user-data` or `/api/user-data/history`, decoded from the backend's JSON shape.
func userDataRows(_ json: String) -> [UserDataRow] {
    // swift-format-ignore: NeverUseForceTry
    try! JSONDecoder().decode([UserDataRow].self, from: Data(json.utf8))
}

func bankTx(_ id: Int, _ account: Int, _ date: String, _ value: Decimal, type: String? = nil) -> BankTransaction {
    BankTransaction(id: id, idAccount: account, date: date, value: value, wording: "tx \(id)", type: type)
}

func monthKey(_ text: String) -> MonthKey {
    MonthKey(iso: text)!
}

/// food (parent of groceries and restaurants), home, salary (income).
let sampleCategories = """
    [{"seq": 1, "kind": "category", "item": "food", "field": "data", "source": "iphone",
      "value": {"label": "Food", "kind": "spending"}},
     {"seq": 2, "kind": "category", "item": "groceries", "field": "data",
      "value": {"label": "Groceries", "kind": "spending", "parent": "food"}},
     {"seq": 3, "kind": "category", "item": "restaurants", "field": "data",
      "value": {"label": "Restaurants", "kind": "spending", "parent": "food"}},
     {"seq": 4, "kind": "category", "item": "home", "field": "data", "value": {"label": "Home", "kind": "spending"}},
     {"seq": 5, "kind": "category", "item": "salary", "field": "data", "value": {"label": "Salary", "kind": "income"}}]
    """

func sampleBook(pins: [Int: String] = [:]) -> CategoryBook {
    var book = CategoryBook()
    book.apply(userDataRows(sampleCategories))
    for (transaction, category) in pins { book.pin(transaction: transaction, to: category) }
    return book
}

/// Edit ids `e1`, `e2`, … in the order they are asked for.
final class EditIDs {
    private var last = 0
    func next() -> String {
        last += 1
        return "e\(last)"
    }
}
