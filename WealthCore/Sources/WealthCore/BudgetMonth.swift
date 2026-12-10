import Foundation

/// The amount each budget had month by month, built from `GET /api/user-data/history` (backend README ›
/// Categories and budgets): a budget is one standing amount, applied from the month it is set, and the past months
/// keep theirs (`docs/DECISIONS.md` › budget.model).
public struct BudgetPlan: Equatable, Sendable {
    private struct Change: Equatable, Sendable {
        let month: MonthKey
        /// nil: the budget was removed.
        let budget: Budget?
    }

    /// Per category, by month then in the order received.
    private var changes: [String: [Change]] = [:]

    /// - Parameter rows: rows of `/api/user-data/history`, oldest first. Only `budget.data` rows count. A change
    ///   belongs to the month written in its `made_at`, read as written (the offset the phone put in it is kept,
    ///   not converted); a row without a readable `made_at` is ignored. A value that is null or that this version
    ///   cannot read removes the budget from that month on.
    public init(history rows: [UserDataRow]) {
        for row in rows where row.kind == "budget" && row.field == "data" {
            guard case .string(let category) = row.item, let madeAt = row.madeAt, madeAt.utf8.count >= 10,
                let month = MonthKey(iso: String(madeAt.prefix(7)))
            else { continue }
            changes[category, default: []].append(Change(month: month, budget: Budget(value: row.value)))
        }
        for category in changes.keys {
            // stable: two changes of the same month stay in the order received, the last one is the month's
            changes[category] = changes[category]?.enumerated()
                .sorted { ($0.element.month, $0.offset) < ($1.element.month, $1.offset) }.map(\.element)
        }
    }

    /// Ids of the categories that have had a budget, ascending.
    public var categories: [String] { changes.keys.sorted() }

    /// The budget of this category in this month: the last one set in or before it; nil before the first one or
    /// once removed.
    public func budget(of category: String, in month: MonthKey) -> Budget? {
        changes[category]?.last { $0.month <= month }?.budget
    }
}

/// One category's budget in one month (#9).
public struct BudgetLine: Equatable, Sendable {
    public let category: String
    /// The standing amount of that month.
    public let budgeted: Decimal
    /// What the previous month left (positive) or overspent (negative), when the budget rolls over; else 0.
    public let carried: Decimal
    /// Spending of the category in the month, refunds taken off; for a top-level category, its children included.
    public let spent: Decimal
    /// The budget's currency, as stored.
    public let currency: String
    public let rollover: Bool

    /// `budgeted + carried`.
    public var available: Decimal { budgeted + carried }
    /// What is left; negative when overspent.
    public var remaining: Decimal { available - spent }
    /// By how much the month is over; 0 when it is not.
    public var over: Decimal { max(0, -remaining) }
}

/// The monthly budget figures, computed on the phone (`docs/DECISIONS.md` › budget.compute).
public enum BudgetMonth {
    /// The budgets of one calendar month, by category id.
    ///
    /// Spending is counted as in `CategorySpending`: internal transfers and deferred-card monthly debits left out,
    /// a transaction in the category put on it by hand. A budget on a top-level category covers its children,
    /// whether or not a child has a budget of its own (the child then also has its own line).
    ///
    /// Rollover: a month whose budget has the flag receives what the month before left or overspent, itself
    /// counted with what it had received; nothing comes from a month without a budget, with a budget in another
    /// currency, or before `earliest`.
    ///
    /// Left out: a budget whose category is not known, or is an income category.
    /// - Parameters:
    ///   - transactions: every transaction the phone holds.
    ///   - accounts: the accounts of the scope (#37).
    ///   - earliest: the first month the phone holds in full (`CacheWindow`); nil when it holds everything.
    public static func lines(
        month: MonthKey, plan: BudgetPlan, book: CategoryBook, transactions: [BankTransaction], accounts: Set<Int>,
        earliest: MonthKey?
    ) -> [BudgetLine] {
        var direct: [MonthKey: [String: Decimal]] = [:]
        for entry in MonthlyBalance.counted(transactions: transactions, accounts: accounts) {
            guard let category = book.category(of: entry.transaction.id) else { continue }
            direct[entry.month, default: [:]][category.id, default: 0] -= entry.value
        }
        func spent(_ category: String, _ month: MonthKey) -> Decimal {
            let inMonth = direct[month] ?? [:]
            return book.children(of: category).reduce(inMonth[category] ?? 0) { $0 + (inMonth[$1.id] ?? 0) }
        }

        return plan.categories.compactMap { category in
            guard let budget = plan.budget(of: category, in: month), book.categories[category]?.kind == .spending
            else { return nil }
            // back to the first month of the unbroken run that rolls into this one
            var start = month
            while let here = plan.budget(of: category, in: start), here.rollover, let before = start.previous,
                before >= (earliest ?? before), let previous = plan.budget(of: category, in: before),
                previous.currency == here.currency
            {
                start = before
            }
            var carried: Decimal = 0
            var cursor = start
            while cursor < month, let here = plan.budget(of: category, in: cursor), let next = cursor.next {
                carried = here.amount + carried - spent(category, cursor)
                cursor = next
            }
            return BudgetLine(
                category: category, budgeted: budget.amount, carried: carried, spent: spent(category, month),
                currency: budget.currency, rollover: budget.rollover)
        }
    }
}
