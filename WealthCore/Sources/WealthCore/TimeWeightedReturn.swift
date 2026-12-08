import Foundation

// Time-weighted return (#26): pure computation on series the caller already holds, no networking, no UI.
//
// Definition (CFA Institute, GIPS Guidance Statement on Calculation Methodology, "Time-Weighted Rate of Return",
// https://www.gipsstandards.org/wp-content/uploads/2021/03/calculation_methodology_gs_2011.pdf; same text and a
// worked example in the GIPS Handbook, 3rd edition, section 3-2, pages 108 to 114,
// https://www.gipsstandards.org/wp-content/uploads/2021/03/gips-handbook-3rd-edition.pdf):
//
//   "Valuing the portfolio and calculating interim returns each time there is an external cash flow results in the
//   most accurate method to calculate the time-weighted rates of return."
//   Without external cash flows: r = (VE - VB) / VB, ending and beginning value of the period.
//   With them: "valuing the portfolio at the time of the external cash flow, calculating the time-weighted return
//   for each sub-period (defined as the period between external cash flows), and then geometrically linking the
//   sub-period returns": rTWR = (1 + r1) x (1 + r2) x ... x (1 + rI) - 1.
//
// Here every day is a sub-period, and a flow is taken at the end of its day (as the handbook's example assumes:
// "Assume cash flows occur at the end of the day"). The closing value V(d) a bank reports already contains the flows
// F(d) of the day, so the value just before them is V(d) - F(d) and the day's return is
//
//   r(d) = (V(d) - F(d) - V(d-1)) / V(d-1)
//
// For several accounts or positions the gains V(d) - F(d) - V(d-1) are added and divided by the sum of the V(d-1):
// a transfer between two members is -x for one and +x for the other, and cancels out. A member enters the group
// with its first value, which comes in as a flow (it earns nothing on that day).
//
// Amounts are `Decimal`. A figure is in one currency: every history names its own, and a group whose members are
// in more than one gets a report without any figure (`ReturnReport.hasMixedCurrencies`), since the app has no
// exchange rates. The caller computes one currency at a time, so the "global" figure is global per currency.
//
// A member can leave: an account that is disabled or whose connection is deleted (`DatedValue.excluded`), a position
// that ends (`PositionSnapshot.deleted`). What it was worth leaves as a flow, never as a loss, and if it comes back
// its value comes in as a flow again.

/// The closing value of an account on a day.
public struct DatedValue: Equatable, Sendable {
    /// The day the value closes.
    public let day: LocalDay
    /// Value at the close of `day`, flows of the day included.
    public let value: Decimal
    /// The account does not count from `day` on, until a later value that is not excluded: disabled in Powens (the
    /// balance history's `disabled`) or its connection deleted. It is worth zero for the group from then on and what
    /// it was worth leaves as a flow, not as a loss; `value` is not read on such a row.
    public let excluded: Bool

    /// A closing value on a day.
    public init(day: LocalDay, value: Decimal, excluded: Bool = false) {
        self.day = day
        self.value = value
        self.excluded = excluded
    }
}

/// A transaction of an account: signed amount (money in > 0) and the Powens type that tells flows from performance.
public struct DatedTransaction: Equatable, Sendable {
    /// The day the transaction is posted to the account (the backend's `date`).
    public let day: LocalDay
    /// Signed amount: money in is positive.
    public let value: Decimal
    /// Powens `type`, as served; `nil` or unknown counts as a flow (`ExternalFlow`).
    public let type: String?

    /// A transaction on a day.
    public init(day: LocalDay, value: Decimal, type: String?) {
        self.day = day
        self.value = value
        self.type = type
    }
}

/// What is known of one account: a value on the days it was observed (the last one is carried forward on the others)
/// and its transactions. Order does not matter; of two values on the same day, the later one in the array wins.
public struct AccountHistory: Equatable, Sendable {
    /// The backend's account id; reports name approximate accounts by it.
    public let id: Int
    /// ISO code of the currency of every amount of this history, `nil` when the backend has none.
    public let currency: String?
    /// Closing values on the days the account was observed.
    public let values: [DatedValue]
    /// Empty means the flows are unknown: the returns that include this account are marked approximate.
    public let transactions: [DatedTransaction]

    /// The history of one account.
    public init(id: Int, currency: String?, values: [DatedValue], transactions: [DatedTransaction]) {
        self.id = id
        self.currency = currency
        self.values = values
        self.transactions = transactions
    }
}

/// A position as observed on a day; each field may be missing, as in the backend's rows.
public struct PositionSnapshot: Equatable, Sendable {
    /// The day of the observation.
    public let day: LocalDay
    /// Number of units held at the close of `day`.
    public let quantity: Decimal?
    /// Value of one unit on `day` (the backend's `unitvalue`).
    public let unitValue: Decimal?
    /// Value of the position; quantity times unit value stands in when it is missing.
    public let valuation: Decimal?
    /// The backend's `deleted`: the position ended on `day`. It is worth zero from then on and what it was worth
    /// leaves as a sale (a flow), not as a loss; the other fields of such a row are not read.
    public let deleted: Bool

    /// A position as observed on a day.
    public init(day: LocalDay, quantity: Decimal?, unitValue: Decimal?, valuation: Decimal?, deleted: Bool = false) {
        self.day = day
        self.quantity = quantity
        self.unitValue = unitValue
        self.valuation = valuation
        self.deleted = deleted
    }
}

/// The snapshots of one position (a line), in any order; the last one is carried forward between two of them. A
/// position that ended has a `deleted` snapshot (or one with a quantity and a valuation of zero). Snapshots that
/// only carry a unit value (the Powens backfill) feed the line's return and are ignored by the class.
public struct PositionHistory: Equatable, Sendable {
    /// The backend's investment id; reports name approximate positions by it.
    public let id: Int
    /// ISO code of the currency of its valuations and unit values (the backend serves the account's), `nil` when
    /// there is none.
    public let currency: String?
    /// What was observed of the position, one snapshot per change.
    public let snapshots: [PositionSnapshot]

    /// The history of one position.
    public init(id: Int, currency: String?, snapshots: [PositionSnapshot]) {
        self.id = id
        self.currency = currency
        self.snapshots = snapshots
    }
}

/// An account as the caller classified it. `Class` is the caller's asset-class type, opaque to the engine.
public struct PortfolioAccount<Class: Hashable & Sendable>: Sendable {
    /// Its values and transactions.
    public let history: AccountHistory
    /// Counts in the global figure (the caller leaves current accounts and debts out).
    public let inScope: Bool
    /// The class this account counts in as one line (an account without positions, such as a passbook); `nil` when
    /// its positions carry the classes.
    public let lineOfClass: Class?

    /// An account with the caller's classification.
    public init(history: AccountHistory, inScope: Bool, lineOfClass: Class?) {
        self.history = history
        self.inScope = inScope
        self.lineOfClass = lineOfClass
    }
}

/// A position and the asset class the caller gave it.
public struct PortfolioPosition<Class: Hashable & Sendable>: Sendable {
    /// Its snapshots.
    public let history: PositionHistory
    /// The caller's class for this position.
    public let assetClass: Class

    /// A position with the caller's classification.
    public init(history: PositionHistory, assetClass: Class) {
        self.history = history
        self.assetClass = assetClass
    }
}

/// The three levels of the Performance section, plus each account on its own.
public struct PortfolioReturns<Class: Hashable & Sendable>: Sendable {
    /// All accounts in scope together; without a figure when they are in more than one currency (call once per
    /// currency).
    public let global: ReturnReport
    /// Each asset class: its positions, and the accounts counted as one line of it.
    public let perClass: [Class: ReturnReport]
    /// Price return of each position, by position id.
    public let perLine: [Int: ReturnReport]
    /// Each account alone, in scope or not, by account id.
    public let perAccount: [Int: ReturnReport]
}

/// The time-weighted return engine. Every function is pure; `asOf` is the last day counted (today for the app), and
/// anything dated after it is ignored.
public enum TimeWeightedReturn {
    /// A group of accounts taken as one portfolio (all the accounts in scope, an envelope, one account): daily
    /// sub-periods, flows from the transactions (`ExternalFlow`), chain-linked.
    public static func accounts(_ accounts: [AccountHistory], asOf: LocalDay) -> ReturnReport {
        assetClass(positions: [], accounts: accounts, asOf: asOf)
    }

    /// One line: the chain of its unit values. A price return: quantities do not matter, and income paid outside the
    /// unit value (dividends, which Powens does not link to a position) is not in it.
    public static func line(_ position: PositionHistory, asOf: LocalDay) -> ReturnReport {
        var chain = ChainBuilder(asOf: asOf)
        var unitValues: [LocalDay: Decimal] = [:]
        for snapshot in position.snapshots {
            // A deleted row marks the end of the position: whatever unit value it carries is not a price.
            if let unitValue = snapshot.unitValue, !snapshot.deleted { unitValues[snapshot.day] = unitValue }
        }
        chain.add(values: unitValues, flows: [:], currency: position.currency)
        return chain.report(approximateAccounts: [], approximatePositions: [])
    }

    /// An asset class: the valuations of its positions, where the flow of a position on a day is its change of
    /// quantity times its unit value of that day, plus the accounts that count as one line of the class.
    public static func assetClass(
        positions: [PositionHistory], accounts: [AccountHistory], asOf: LocalDay
    ) -> ReturnReport {
        var chain = ChainBuilder(asOf: asOf)
        var approximateAccounts: Set<Int> = []
        var approximatePositions: Set<Int> = []
        for account in accounts {
            let (values, flows) = valuesAndFlows(of: account, asOf: asOf)
            let counted = chain.add(values: values, flows: flows, currency: account.currency)
            if counted && account.transactions.isEmpty { approximateAccounts.insert(account.id) }
        }
        for position in positions {
            let (values, flows, isApproximate) = valuesAndFlows(of: position, asOf: asOf)
            let counted = chain.add(values: values, flows: flows, currency: position.currency)
            if counted && isApproximate { approximatePositions.insert(position.id) }
        }
        return chain.report(
            approximateAccounts: approximateAccounts.sorted(), approximatePositions: approximatePositions.sorted())
    }

    /// Global (accounts in scope), per class, per line and per account in one call.
    public static func portfolio<Class: Hashable & Sendable>(
        accounts: [PortfolioAccount<Class>], positions: [PortfolioPosition<Class>], asOf: LocalDay
    ) -> PortfolioReturns<Class> {
        var classPositions: [Class: [PositionHistory]] = [:]
        var classAccounts: [Class: [AccountHistory]] = [:]
        var perLine: [Int: ReturnReport] = [:]
        var perAccount: [Int: ReturnReport] = [:]
        for position in positions {
            classPositions[position.assetClass, default: []].append(position.history)
            perLine[position.history.id] = line(position.history, asOf: asOf)
        }
        for account in accounts {
            if let lineOfClass = account.lineOfClass {
                classAccounts[lineOfClass, default: []].append(account.history)
            }
            perAccount[account.history.id] = self.accounts([account.history], asOf: asOf)
        }
        var perClass: [Class: ReturnReport] = [:]
        for key in Set(classPositions.keys).union(classAccounts.keys) {
            perClass[key] = assetClass(
                positions: classPositions[key] ?? [], accounts: classAccounts[key] ?? [], asOf: asOf)
        }
        return PortfolioReturns(
            global: self.accounts(accounts.filter(\.inScope).map(\.history), asOf: asOf),
            perClass: perClass, perLine: perLine, perAccount: perAccount)
    }

    /// The value of an account per day for the group (zero while it is excluded) and its flows per day.
    private static func valuesAndFlows(
        of account: AccountHistory, asOf: LocalDay
    ) -> (values: [LocalDay: Decimal], flows: [LocalDay: Decimal]) {
        // One value per day (the later one in the array wins), oldest first. An account is not in the group before
        // its first value that counts.
        var perDay: [LocalDay: DatedValue] = [:]
        for point in account.values where point.day <= asOf { perDay[point.day] = point }
        let ordered = Array(perDay.values.sorted { $0.day < $1.day }.drop { $0.excluded })
        var values: [LocalDay: Decimal] = [:]
        for point in ordered { values[point.day] = point.excluded ? 0 : point.value }
        var flows: [LocalDay: Decimal] = [:]
        for transaction in account.transactions where ExternalFlow.isExternalFlow(type: transaction.type) {
            flows[transaction.day, default: 0] += transaction.value
        }
        for (index, point) in ordered.enumerated() where point.excluded {
            // While the account is out, and on the day it comes back, its transactions say nothing the exit and
            // the re-entry do not already say.
            let back = index + 1 < ordered.count ? ordered[index + 1].day : nil
            flows = flows.filter { day, _ in day <= point.day || (back.map { day > $0 } ?? false) }
        }
        for (previous, current) in zip(ordered, ordered.dropFirst()) where previous.excluded || current.excluded {
            // Leaving and coming back are flows: the whole change, whatever is dated that day.
            flows[current.day] = (values[current.day] ?? 0) - (values[previous.day] ?? 0)
        }
        return (values, flows)
    }

    /// The valuation of a position per day and, per day, the part of its change that is a flow.
    private static func valuesAndFlows(
        of position: PositionHistory, asOf: LocalDay
    ) -> (values: [LocalDay: Decimal], flows: [LocalDay: Decimal], isApproximate: Bool) {
        // One snapshot per day (the later one in the array wins), only those that can be valued, oldest first.
        var perDay: [LocalDay: (value: Decimal, snapshot: PositionSnapshot)] = [:]
        for snapshot in position.snapshots where snapshot.day <= asOf {
            if snapshot.deleted {
                perDay[snapshot.day] = (0, snapshot)
            } else if let valuation = snapshot.valuation {
                perDay[snapshot.day] = (valuation, snapshot)
            } else if let quantity = snapshot.quantity, let unitValue = snapshot.unitValue {
                perDay[snapshot.day] = (quantity * unitValue, snapshot)
            }
        }
        // A position is not in the class before its first live snapshot.
        let ordered = perDay.values.sorted { $0.snapshot.day < $1.snapshot.day }.drop { $0.snapshot.deleted }
        var values: [LocalDay: Decimal] = [:]
        for point in ordered { values[point.snapshot.day] = point.value }
        var flows: [LocalDay: Decimal] = [:]
        var isApproximate = false
        for (previous, current) in zip(ordered, ordered.dropFirst()) {
            let change = current.value - previous.value
            if current.snapshot.deleted || previous.snapshot.deleted {
                // The end of a position is a sale and what comes after it a new purchase (backend contract).
                flows[current.snapshot.day] = change
                continue
            }
            if let before = previous.snapshot.quantity, let after = current.snapshot.quantity {
                if after == before { continue }  // nothing bought or sold: the whole change is a gain
                if let unitValue = current.snapshot.unitValue {
                    flows[current.snapshot.day] = (after - before) * unitValue
                    continue
                }
                isApproximate = true  // bought or sold at an unknown price
            } else if change != 0 {
                isApproximate = true  // no quantity: a purchase cannot be told from a rise
            }
            // Never a made-up gain: what cannot be split is taken out of the return as a flow.
            flows[current.snapshot.day] = change
        }
        return (values, flows, isApproximate)
    }
}

/// Adds up the members of a group day by day, then links the days.
struct ChainBuilder {
    let asOf: LocalDay
    /// Change of the group's closing value on a day (a member's first value included).
    private var valueChange: [LocalDay: Decimal] = [:]
    /// Gain of the group on a day: change of value minus flows, entries left out.
    private var gain: [LocalDay: Decimal] = [:]
    private var historyStart: LocalDay?
    /// Currencies of the members that count, normalised.
    private var currencies: Set<String> = []

    init(asOf: LocalDay) {
        self.asOf = asOf
    }

    /// Adds one member: its closing value on the days it is known, its flows per day and its currency. Returns
    /// `false` when it has no value up to `asOf` and so does not count.
    @discardableResult
    mutating func add(values: [LocalDay: Decimal], flows: [LocalDay: Decimal], currency: String?) -> Bool {
        let days = values.keys.filter { $0 <= asOf }.sorted()
        guard let entry = days.first, var previous = values[entry] else { return false }
        let code = (currency ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        currencies.insert(code.isEmpty ? "?" : code)
        historyStart = min(historyStart ?? entry, entry)
        // The first value comes in as a flow: it changes the group's value, not its gain.
        valueChange[entry, default: 0] += previous
        for day in days.dropFirst() {
            guard let value = values[day] else { continue }
            valueChange[day, default: 0] += value - previous
            gain[day, default: 0] += value - previous
            previous = value
        }
        // A flow dated on or before the entry day is already in the first value.
        for (day, flow) in flows where day > entry && day <= asOf {
            gain[day, default: 0] -= flow
        }
        return true
    }

    /// Links the days: r(d) = gain(d) / value at the close of d-1. A day without gain or loss has a return of zero
    /// whatever the starting value (nothing to divide); a gain or a loss on a zero or negative starting value has
    /// no return: the day is skipped and listed.
    func report(approximateAccounts: [Int], approximatePositions: [Int]) -> ReturnReport {
        // Amounts of two currencies are never added up: no figure rather than a wrong one.
        guard currencies.count <= 1 else {
            return ReturnReport(
                asOf: asOf, historyStart: nil, approximateAccounts: [], approximatePositions: [],
                currencies: currencies.sorted(), links: [])
        }
        var links: [DayLink] = []
        var closingValue: Decimal = 0
        for day in Set(valueChange.keys).union(gain.keys).sorted() {
            if let gain = gain[day], gain != 0 {
                links.append(DayLink(day: day, factor: closingValue > 0 ? 1 + gain / closingValue : nil))
            }
            closingValue += valueChange[day] ?? 0
        }
        return ReturnReport(
            asOf: asOf, historyStart: historyStart, approximateAccounts: approximateAccounts,
            approximatePositions: approximatePositions, currencies: currencies.sorted(), links: links)
    }
}
