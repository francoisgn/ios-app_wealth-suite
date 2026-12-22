import Foundation

/// One of the user's own categories (backend README › Categories and budgets, `category.data`;
/// `docs/DECISIONS.md` › category.model): two levels at most, the id never changes.
public struct UserCategory: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case spending, income
    }

    /// The client id (1 to 64 of `A-Z a-z 0-9 _ -`).
    public let id: String
    public let label: String
    public let kind: Kind
    /// The id of its top-level category; nil on a top-level one.
    public let parent: String?

    public init(id: String, label: String, kind: Kind, parent: String? = nil) {
        self.id = id
        self.label = label
        self.kind = kind
        self.parent = parent
    }

    /// Reads a `category.data` value; nil when it is not one this version understands.
    init?(id: String, value: EditJSONValue?) {
        guard case .object(let fields) = value, case .string(let label) = fields["label"],
            case .string(let rawKind) = fields["kind"], let kind = Kind(rawValue: rawKind)
        else { return nil }
        var parent: String?
        if case .string(let text) = fields["parent"] { parent = text }
        self.init(id: id, label: label, kind: kind, parent: parent)
    }

    /// The `category.data` value, written whole (no `parent` key on a top-level category: the backend refuses null).
    var editValue: EditJSONValue {
        var fields: [String: EditJSONValue] = ["label": .string(label), "kind": .string(kind.rawValue)]
        if let parent { fields["parent"] = .string(parent) }
        return .object(fields)
    }
}

/// One standing monthly amount for a category (`budget.data`; `docs/DECISIONS.md` › budget.model).
public struct Budget: Equatable, Sendable {
    /// 0 or more.
    public let amount: Decimal
    /// Three-letter code, as stored.
    public let currency: String
    /// What is left or overspent moves into the next month.
    public let rollover: Bool

    public init(amount: Decimal, currency: String, rollover: Bool) {
        self.amount = amount
        self.currency = currency
        self.rollover = rollover
    }

    /// Reads a `budget.data` value; nil when it is not one this version understands.
    init?(value: EditJSONValue?) {
        guard case .object(let fields) = value, case .number(let amount) = fields["amount"], amount >= 0,
            case .string(let currency) = fields["currency"], case .bool(let rollover) = fields["rollover"]
        else { return nil }
        self.init(amount: amount, currency: currency, rollover: rollover)
    }
}

/// What still uses a category: the backend refuses to delete it until none of it is left (`category in use`).
public struct CategoryUsage: Equatable, Sendable {
    /// Transactions on the phone put by hand in this very category (not in its children), newest first: the list
    /// shown before moving them (`docs/DECISIONS.md` › category.model).
    public let transactions: [BankTransaction]
    /// Ids put by hand in this category that the phone does not hold: older than its cache window, or removed by
    /// the bank. They cannot be listed, only counted.
    public let unlistedTransactions: [Int]
    /// Its child categories, by id.
    public let children: [UserCategory]
    /// Its budget, if any.
    public let budget: Budget?

    /// Nothing uses it: it can be deleted at once.
    public var isEmpty: Bool {
        transactions.isEmpty && unlistedTransactions.isEmpty && children.isEmpty && budget == nil
    }
}

/// The user's categories, the category put by hand on a transaction and the current budgets, as the backend last
/// said (`GET /api/user-data`). The backend stores them and computes nothing: the sums are `CategorySpending` and
/// `BudgetMonth`.
public struct CategoryBook: Equatable, Sendable {
    /// By id.
    public private(set) var categories: [String: UserCategory]
    /// Transaction id → the category id put by hand (`transaction.category`). An id may name a category that is
    /// not known (any more): `category(of:)` then answers nil.
    public private(set) var transactionCategories: [Int: String]
    /// Category id → its current budget. The amounts of past months are in `BudgetPlan`.
    public private(set) var budgets: [String: Budget]

    public init(
        categories: [UserCategory] = [], transactionCategories: [Int: String] = [:], budgets: [String: Budget] = [:]
    ) {
        self.categories = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        self.transactionCategories = transactionCategories
        self.budgets = budgets
    }

    /// Applies rows of `GET /api/user-data` in their order (the backend's `seq`, oldest change first): the last row
    /// of an item wins. `BudgetPlan` follows the same rule.
    /// A value that is null or that this version cannot read (a kind it does not know, a missing label, a negative
    /// amount) removes the entry: a stale one is never kept. Rows of other kinds or fields, or whose item has the
    /// wrong type, change nothing.
    public mutating func apply(_ rows: [UserDataRow]) {
        for row in rows { apply(kind: row.kind, item: row.item, field: row.field, value: row.value) }
    }

    /// Applies edits in their order, as the backend will: what the screens show while the edits wait in the queue.
    /// A `clear` removes the entry. The backend's refusals are not foreseen here.
    public mutating func apply(_ edits: [Edit]) {
        for edit in edits {
            apply(kind: edit.kind, item: edit.item, field: edit.field, value: edit.op == .clear ? nil : edit.value)
        }
    }

    private mutating func apply(kind: String?, item: EditJSONValue?, field: String?, value: EditJSONValue?) {
        switch (kind, field, item) {
        case ("category", "data", .string(let id)):
            categories[id] = UserCategory(id: id, value: value)
        case ("budget", "data", .string(let id)):
            budgets[id] = Budget(value: value)
        case ("transaction", "category", .number(let number)):
            guard let id = Self.integer(number) else { return }
            if case .string(let category) = value {
                transactionCategories[id] = category
            } else {
                transactionCategories[id] = nil
            }
        default:
            return
        }
    }

    /// The category of a transaction. One put by hand beats everything else; without it the transaction is
    /// uncategorised (nil), as it is when the category is not known. Category rules come with backend #5, lot 2.
    public func category(of transaction: Int) -> UserCategory? {
        transactionCategories[transaction].flatMap { categories[$0] }
    }

    /// The top-level category of this one: its parent, or itself (also when its parent is not known).
    public func topLevel(of id: String) -> UserCategory? {
        guard let category = categories[id] else { return nil }
        return category.parent.flatMap { categories[$0] } ?? category
    }

    /// The child categories of this one, by id.
    public func children(of id: String) -> [UserCategory] {
        categories.values.filter { $0.parent == id }.sorted { $0.id < $1.id }
    }

    /// Puts a transaction in a category on the phone at once (nil: takes the hand-made choice away), before the
    /// backend answers. Returns what it had, to put back when the edit is refused (#9 error behaviours).
    @discardableResult
    public mutating func pin(transaction: Int, to category: String?) -> String? {
        let previous = transactionCategories[transaction]
        transactionCategories[transaction] = category
        return previous
    }

    /// What uses this category, from the same data the backend holds.
    /// - Parameter transactions: the transactions on the phone (`TransactionMirror.transactions`).
    public func usage(of id: String, transactions: [BankTransaction]) -> CategoryUsage {
        let pinned = Set(transactionCategories.filter { $0.value == id }.keys)
        let held = transactions.filter { pinned.contains($0.id) }
        let listed = held.sorted { ($0.date ?? "", $0.id) > ($1.date ?? "", $1.id) }
        return CategoryUsage(
            transactions: listed, unlistedTransactions: pinned.subtracting(held.map(\.id)).sorted(),
            children: children(of: id), budget: budgets[id])
    }

    /// A whole number that fits an `Int`; nil for 1.5 or 1e30.
    private static func integer(_ number: Decimal) -> Int? {
        let value = NSDecimalNumber(decimal: number)
        guard number == Decimal(value.intValue) else { return nil }
        return value.intValue
    }
}
