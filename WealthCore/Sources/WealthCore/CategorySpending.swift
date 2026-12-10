import Foundation

/// One row of the spending-by-category list (#38): a category, or the transactions without one.
public struct CategoryLine: Equatable, Sendable {
    /// The category id; nil for "Uncategorised".
    public let category: String?
    /// Positive in the normal case. On the spending side: what was spent, refunds taken off (negative when the
    /// refunds exceed the spending). On the income side: what came in.
    public let amount: Decimal
    /// Number of transactions behind the row.
    public let count: Int
    /// `amount` as a percentage of its side's total; nil when that total is not positive.
    public let share: Decimal?
    /// `amount` month by month, aligned with `CategorySpendingReport.months`.
    public let monthly: [Decimal]
    /// `amount` of the complete months divided by their number (the current month is left out, as in the monthly
    /// balance); nil without any complete month.
    public let averagePerMonth: Decimal?
    /// Under a top-level category that has child categories in use: one row per child, and one whose `category`
    /// is the parent itself for the transactions put directly on it; largest first. Empty otherwise.
    public let children: [CategoryLine]
    /// The transactions behind the row (children included), newest first: their number is `count`, their values
    /// add up to `amount` (sign apart).
    public let transactions: [BankTransaction]
}

/// Spending and income per category over a scope (#38), computed on the phone (`docs/DECISIONS.md` › budget.compute).
public struct CategorySpendingReport: Equatable, Sendable {
    /// The Spending or the Income tab.
    public struct Side: Equatable, Sendable {
        /// Sum of the rows.
        public let total: Decimal
        /// `total` month by month, aligned with `months`.
        public let monthly: [Decimal]
        /// `total` of the complete months divided by their number; nil without any complete month.
        public let averagePerMonth: Decimal?
        /// Top-level categories and "Uncategorised", largest first.
        public let lines: [CategoryLine]

        /// No transaction: the empty state, not an empty chart.
        public var isEmpty: Bool { lines.isEmpty }
    }

    /// Oldest first, from the scope's first month to its last one or the current month, whichever comes first.
    public let months: [MonthKey]
    public let spending: Side
    public let income: Side
}

/// Where the money went, by category (#38).
public enum CategorySpending {
    /// - Parameters:
    ///   - transactions: every transaction the phone holds, not only those of the period: a transfer is paired
    ///     across a month boundary.
    ///   - scope: `AnalysisScope.resolved`: the accounts and the months.
    ///   - today: the user's current day; later months are not listed.
    ///
    /// Left out: internal transfers and deferred-card monthly debits, exactly as `MonthlyBalance` does. A
    /// transaction is in the category put on it by hand, else uncategorised. A categorised one goes to the side of
    /// its top-level category's kind, so a refund in a spending category reduces it; an uncategorised one goes to
    /// income when it is a credit, to spending otherwise.
    public static func report(
        transactions: [BankTransaction], scope: AnalysisScope.Resolved, book: CategoryBook, today: LocalDay
    ) -> CategorySpendingReport {
        var months: [MonthKey] = []
        var cursor: MonthKey? = scope.from
        let last = min(scope.through, MonthKey(today))
        while let month = cursor, month <= last {
            months.append(month)
            cursor = month.next
        }
        // spending.average: the months the monthly balance counts, the current one left out
        let complete = Set(
            MonthlyBalance.report(
                transactions: transactions, accounts: scope.accounts, from: scope.from, through: scope.through,
                today: today
            ).months.filter(\.isCounted).map(\.month))
        let counted = months.map { complete.contains($0) }
        let index = Dictionary(uniqueKeysWithValues: months.enumerated().map { ($0.element, $0.offset) })

        var sides: [UserCategory.Kind: [String?: [String?: Bucket]]] = [.spending: [:], .income: [:]]
        for entry in MonthlyBalance.counted(transactions: transactions, accounts: scope.accounts) {
            guard let position = index[entry.month] else { continue }
            let category = book.category(of: entry.transaction.id)
            let top = category.flatMap { book.topLevel(of: $0.id) }
            let side = top?.kind ?? (entry.value > 0 ? .income : .spending)
            let amount = side == .spending ? -entry.value : entry.value
            sides[side, default: [:]][top?.id, default: [:]][category?.id, default: Bucket(months: months.count)]
                .add(entry, amount: amount, at: position)
        }
        return CategorySpendingReport(
            months: months, spending: side(sides[.spending] ?? [:], counted: counted),
            income: side(sides[.income] ?? [:], counted: counted))
    }

    /// The transactions of one category (or of none), being summed.
    private struct Bucket {
        var amount: Decimal = 0
        var monthly: [Decimal]
        var entries: [MonthlyBalance.Counted] = []

        init(months: Int) {
            monthly = Array(repeating: 0, count: months)
        }

        mutating func add(_ entry: MonthlyBalance.Counted, amount: Decimal, at position: Int) {
            self.amount += amount
            monthly[position] += amount
            entries.append(entry)
        }

        mutating func add(_ other: Bucket) {
            amount += other.amount
            for position in monthly.indices { monthly[position] += other.monthly[position] }
            entries += other.entries
        }
    }

    private static func side(_ tops: [String?: [String?: Bucket]], counted: [Bool]) -> CategorySpendingReport.Side {
        let months = counted.count
        let completeMonths = counted.filter { $0 }.count
        func average(_ monthly: [Decimal]) -> Decimal? {
            completeMonths == 0
                ? nil : monthly.indices.filter { counted[$0] }.reduce(0) { $0 + monthly[$1] } / Decimal(completeMonths)
        }
        var whole = Bucket(months: months)
        var merged: [(id: String?, bucket: Bucket, parts: [String?: Bucket])] = []
        for (id, parts) in tops {
            var bucket = Bucket(months: months)
            for part in parts.values { bucket.add(part) }
            whole.add(bucket)
            merged.append((id, bucket, parts))
        }
        let total = whole.amount
        func line(_ id: String?, _ bucket: Bucket, children: [CategoryLine]) -> CategoryLine {
            CategoryLine(
                category: id, amount: bucket.amount, count: bucket.entries.count,
                share: total > 0 ? bucket.amount * 100 / total : nil, monthly: bucket.monthly,
                averagePerMonth: average(bucket.monthly), children: children,
                transactions: bucket.entries.sorted { ($0.day, $0.transaction.id) > ($1.day, $1.transaction.id) }
                    .map(\.transaction))
        }
        let lines = merged.map { top in
            // a category used alone needs no second level
            let split = top.parts.keys.contains { $0 != top.id }
            let children = split ? sorted(top.parts.map { line($0.key, $0.value, children: []) }) : []
            return line(top.id, top.bucket, children: children)
        }
        return CategorySpendingReport.Side(
            total: total, monthly: whole.monthly, averagePerMonth: average(whole.monthly),
            lines: sorted(lines))
    }

    /// Largest first, then by id, "Uncategorised" last among equals: a stable order for the list and the chart.
    private static func sorted(_ lines: [CategoryLine]) -> [CategoryLine] {
        lines.sorted { a, b in
            if a.amount != b.amount { return a.amount > b.amount }
            switch (a.category, b.category) {
            case (let x?, let y?): return x < y
            case (.some, nil): return true
            default: return false
            }
        }
    }
}
