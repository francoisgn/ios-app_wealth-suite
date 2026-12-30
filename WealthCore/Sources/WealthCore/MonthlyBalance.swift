import Foundation

/// A calendar month, `YYYY-MM`. A transaction's month is the month of its `YYYY-MM-DD` date: the backend's date is
/// already a calendar day, so no time zone is involved.
public struct MonthKey: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    /// 1 to 12.
    public let month: Int

    public init?(year: Int, month: Int) {
        guard (1...9999).contains(year), (1...12).contains(month) else { return nil }
        self.year = year
        self.month = month
    }

    public init(_ day: LocalDay) {
        year = day.year
        month = day.month
    }

    /// Strict `YYYY-MM`, ASCII digits only.
    public init?(iso text: String) {
        let bytes = Array(text.utf8)
        guard bytes.count == 7, bytes[4] == UInt8(ascii: "-"),
            bytes.enumerated().allSatisfy({ $0.offset == 4 || (48...57).contains($0.element) }),
            let year = Int(text.prefix(4)), let month = Int(text.suffix(2))
        else { return nil }
        self.init(year: year, month: month)
    }

    /// The month after this one; nil after 9999-12.
    public var next: MonthKey? {
        month == 12 ? MonthKey(year: year + 1, month: 1) : MonthKey(year: year, month: month + 1)
    }

    /// The month before this one; nil before 0001-01.
    public var previous: MonthKey? {
        month == 1 ? MonthKey(year: year - 1, month: 12) : MonthKey(year: year, month: month - 1)
    }

    public static func < (lhs: MonthKey, rhs: MonthKey) -> Bool {
        (lhs.year, lhs.month) < (rhs.year, rhs.month)
    }

    public var description: String {
        let y = String(year)
        let m = String(month)
        return String(repeating: "0", count: 4 - y.count) + y + "-" + (m.count == 1 ? "0" + m : m)
    }
}

/// One month of the monthly balance.
public struct MonthBalance: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// A full past month with data: counted in the savings capacity.
        case complete
        /// The current month, still in progress.
        case partial
        /// No transaction at all in the scope (backend off, or before the first data): not zero spending.
        case noData
        /// These regular accounts (see `MonthlyBalance.report`) have no transaction this month, after their first
        /// one: a data gap (connection broken, backend off), not zero spending.
        case gap(accounts: [Int])
    }

    public let month: MonthKey
    /// Sum of the credits, internal transfers left out (≥ 0).
    public let income: Decimal
    /// Sum of the debits, internal transfers left out (≤ 0).
    public let spending: Decimal
    /// Transactions of the scope in this month, transfers included.
    public let transactionCount: Int
    public let status: Status

    /// `income + spending`.
    public var balance: Decimal { income + spending }

    /// Whether the month enters the savings capacity and its average.
    public var isCounted: Bool { status == .complete }
}

/// The monthly balance over a period (#39).
public struct MonthlyBalanceReport: Equatable, Sendable {
    /// Oldest first, from the period's first month to its last one or the current month, whichever comes first.
    public let months: [MonthBalance]
    /// Ids of the transactions paired as internal transfers, ascending (some may fall outside the period).
    public let transferIDs: [Int]

    /// Months that enter the savings capacity (complete ones).
    public var countedMonths: Int { months.filter(\.isCounted).count }

    /// Sum of the balances of the counted months.
    public var savingsTotal: Decimal { months.filter(\.isCounted).reduce(0) { $0 + $1.balance } }

    /// Savings capacity per counted month; nil when no month is counted.
    public var averagePerMonth: Decimal? {
        countedMonths == 0 ? nil : savingsTotal / Decimal(countedMonths)
    }

    /// No transaction of the scope in the period: the empty state.
    public var isEmpty: Bool { months.allSatisfy { $0.transactionCount == 0 } }
}

/// Income, spending and savings capacity per calendar month, computed on the phone (#39).
public enum MonthlyBalance {
    /// Largest number of days between the two legs of an internal transfer (#9 decision: "within a few days").
    public static let transferWindowDays = 3

    /// - Parameters:
    ///   - transactions: every transaction the phone holds; those outside `accounts`, or without an account, a valid
    ///     date or a value, are ignored.
    ///   - accounts: the accounts of the scope (#37). A transfer leaves the figures only when both legs are in it.
    ///   - today: the user's current day; its month is `partial`, later months are not listed.
    public static func report(
        transactions: [BankTransaction], accounts: Set<Int>, from: MonthKey, through: MonthKey, today: LocalDay
    ) -> MonthlyBalanceReport {
        Ledger(transactions: transactions, accounts: accounts).report(from: from, through: through, today: today)
    }

    /// The transactions of some accounts, read and paired once: what counts and the balance of any period come from
    /// it without pairing the transfers again, the costly part.
    struct Ledger: Sendable {
        private let rows: [Row]
        private let transfers: Set<Int>
        /// The account of the other leg of each paired transaction, by transaction id.
        let otherAccounts: [Int: Int]

        init(transactions: [BankTransaction], accounts: Set<Int>) {
            rows = transactions.compactMap(Row.init).filter { accounts.contains($0.account) }
            otherAccounts = pairTransfers(rows)
            transfers = Set(otherAccounts.keys)
        }

        /// `MonthlyBalance.counted`.
        var counted: [Counted] {
            rows.filter { counts($0, transfers: transfers) }.map {
                Counted(transaction: $0.transaction, day: $0.day, value: $0.value)
            }
        }

        func report(from: MonthKey, through: MonthKey, today: LocalDay) -> MonthlyBalanceReport {
            MonthlyBalance.report(rows, transfers: transfers, from: from, through: through, today: today)
        }
    }

    private static func report(
        _ rows: [Row], transfers: Set<Int>, from: MonthKey, through: MonthKey, today: LocalDay
    ) -> MonthlyBalanceReport {
        let current = MonthKey(today)
        let last = min(through, current)

        var byMonth: [MonthKey: [Row]] = [:]
        var activity: [MonthKey: Set<Int>] = [:]
        for row in rows {
            byMonth[row.month, default: []].append(row)
            activity[row.month, default: []].insert(row.account)
        }

        let regular = regularAccounts(rows)

        var months: [MonthBalance] = []
        var cursor: MonthKey? = from
        while let month = cursor, month <= last {
            let inMonth = byMonth[month] ?? []
            let counted = inMonth.filter { counts($0, transfers: transfers) }
            let income = counted.filter { $0.value > 0 }.reduce(Decimal(0)) { $0 + $1.value }
            let spending = counted.filter { $0.value < 0 }.reduce(Decimal(0)) { $0 + $1.value }
            let status: MonthBalance.Status
            if month == current {
                status = .partial
            } else if inMonth.isEmpty {
                status = .noData
            } else {
                let here = activity[month] ?? []
                let silent = regular.filter { $0.value < month && !here.contains($0.key) }.map(\.key).sorted()
                status = silent.isEmpty ? .complete : .gap(accounts: silent)
            }
            months.append(
                MonthBalance(
                    month: month, income: income, spending: spending, transactionCount: inMonth.count, status: status))
            cursor = month.next
        }
        return MonthlyBalanceReport(months: months, transferIDs: transfers.sorted())
    }

    /// A transaction that enters income or spending.
    public struct Counted: Equatable, Sendable {
        public let transaction: BankTransaction
        /// Its date, read.
        public let day: LocalDay
        /// Its value: negative for a debit.
        public let value: Decimal

        public var month: MonthKey { MonthKey(day) }
    }

    /// The transactions of these accounts that enter income and spending, in their input order: the same ones
    /// `report` sums (internal transfers between two accounts of the scope and deferred-card monthly debits left
    /// out; those without an account, a valid date or a value ignored). Transfers are paired over everything given,
    /// so a transfer across a month boundary is left out of both months: filter by month afterwards, not before.
    public static func counted(transactions: [BankTransaction], accounts: Set<Int>) -> [Counted] {
        Ledger(transactions: transactions, accounts: accounts).counted
    }

    /// Whether a row enters income or spending (`docs/DECISIONS.md` › balance.transfer-window, balance.deferred-card).
    private static func counts(_ row: Row, transfers: Set<Int>) -> Bool {
        !transfers.contains(row.id) && !row.isCardSummary
    }

    /// An account is regular when it has transactions in at least 3 months and in at least two thirds of the months
    /// from its first to its last one: a current account, not a savings account moved twice a year. Only a regular
    /// account's silence marks a gap. Value: the account's first month with a transaction.
    private static func regularAccounts(_ rows: [Row]) -> [Int: MonthKey] {
        var active: [Int: Set<MonthKey>] = [:]
        for row in rows { active[row.account, default: []].insert(row.month) }
        var regular: [Int: MonthKey] = [:]
        for (account, months) in active {
            guard months.count >= 3, let first = months.min(), let last = months.max() else { continue }
            let span = (last.year * 12 + last.month) - (first.year * 12 + first.month) + 1
            if months.count * 3 >= span * 2 { regular[account] = first }
        }
        return regular
    }

    private struct AmountDay: Hashable {
        let amount: Decimal
        let day: LocalDay
    }

    /// A usable transaction of the scope.
    private struct Row: Sendable {
        let id: Int
        let account: Int
        let day: LocalDay
        let value: Decimal
        /// The monthly debit of a deferred card (Powens `summary_card`): its purchases are already counted one by
        /// one on the card account (`deferred_card`), so it stays out of income and spending (#62,
        /// docs/DECISIONS.md › balance.deferred-card). It pairs only with another `summary_card` (a bank that credits
        /// the card account with it), and still counts as activity.
        let isCardSummary: Bool
        let transaction: BankTransaction

        var month: MonthKey { MonthKey(day) }

        init?(_ transaction: BankTransaction) {
            guard let account = transaction.idAccount, let date = transaction.date, let day = LocalDay(iso: date),
                let value = transaction.value
            else { return nil }
            id = transaction.id
            self.account = account
            self.day = day
            self.value = value
            isCardSummary = transaction.type == "summary_card"
            self.transaction = transaction
        }
    }

    /// Pairs debits and credits of the same amount, on two different accounts, at most `transferWindowDays` apart,
    /// one to one: the closest in time first, then the earlier debit, then the lower ids. Greedy, so deterministic
    /// but not a maximum matching: in a chain of same-amount legs a few days apart, a leg can stay unpaired.
    /// - Returns: for each paired transaction, the account of the other leg.
    private static func pairTransfers(_ rows: [Row]) -> [Int: Int] {
        let debits = rows.filter { $0.value < 0 }
        let credits = rows.filter { $0.value > 0 }
        var creditsByKey: [AmountDay: [Row]] = [:]
        for credit in credits {
            creditsByKey[AmountDay(amount: credit.value, day: credit.day), default: []].append(credit)
        }

        // only the days of the window are looked at: linear in the number of transactions, whatever the amounts
        var candidates: [(gap: Int, debit: Row, credit: Row)] = []
        for debit in debits {
            for offset in -transferWindowDays...transferWindowDays {
                let key = AmountDay(amount: -debit.value, day: debit.day.adding(days: offset))
                // a deferred-card monthly debit pairs only with its mirror credit on the card account
                for credit in creditsByKey[key] ?? []
                where credit.account != debit.account && credit.isCardSummary == debit.isCardSummary {
                    candidates.append((abs(offset), debit, credit))
                }
            }
        }
        candidates.sort {
            ($0.gap, $0.debit.day, $0.debit.id, $0.credit.id) < ($1.gap, $1.debit.day, $1.debit.id, $1.credit.id)
        }
        var paired: [Int: Int] = [:]
        for candidate in candidates where paired[candidate.debit.id] == nil && paired[candidate.credit.id] == nil {
            paired[candidate.debit.id] = candidate.credit.account
            paired[candidate.credit.id] = candidate.debit.account
        }
        return paired
    }
}
