import Foundation

// What the time-weighted return engine (`TimeWeightedReturn`, #26) gives back: one report per group of accounts, per
// asset class or per line, read period by period.

/// The periods the app shows.
public enum ReturnPeriod: CaseIterable, Hashable, Sendable {
    case oneMonth
    case threeMonths
    case yearToDate
    /// One year, rolling.
    case oneYear
    /// From the first day of the history.
    case sinceOrigin

    /// The anchor day of the period ending on `asOf`: the return runs from the close of that day to the close of
    /// `asOf`. Same day number one, three or twelve months earlier (last day of the month when it is shorter), or
    /// 31 December of the year before; `nil` for `sinceOrigin`, which starts where the history starts.
    public func start(asOf: LocalDay) -> LocalDay? {
        switch self {
        case .oneMonth: return asOf.adding(months: -1)
        case .threeMonths: return asOf.adding(months: -3)
        case .yearToDate: return LocalDay(year: asOf.year - 1, month: 12, day: 31)
        case .oneYear: return asOf.adding(months: -12)
        case .sinceOrigin: return nil
        }
    }
}

/// The return over one period, or the reason there is none.
public struct PeriodReturn: Equatable, Sendable {
    /// The period this figure is for.
    public let period: ReturnPeriod
    /// Cumulative time-weighted return as a fraction (0.1 is 10 %), never annualised; `nil` when the history does
    /// not cover the period: show "—" and `historyStart`, never a figure.
    public let value: Decimal?
    /// Annual equivalent, 6 decimals, only for `sinceOrigin` over more than one year.
    public let annualised: Decimal?
    /// The day whose closing value is the base of the period; for `sinceOrigin`, the first day of the history.
    public let start: LocalDay?
    /// The last day of the period (the report's `asOf`).
    public let end: LocalDay
    /// The first day of the history, `nil` without any data.
    public let historyStart: LocalDay?
    /// Days of the period left out of the chain: a gain or a loss on a zero or negative starting value.
    public let skippedDays: [LocalDay]

    /// `true` when there is no figure for this period.
    public var hasInsufficientHistory: Bool { value == nil }
}

/// One day of the chain: `factor` is 1 + the day's return, `nil` when the day is skipped.
struct DayLink: Equatable, Sendable {
    let day: LocalDay
    let factor: Decimal?
}

/// Time-weighted returns of one thing (a group of accounts, an asset class, a line) up to `asOf`.
public struct ReturnReport: Equatable, Sendable {
    /// The last day of every period.
    public let asOf: LocalDay
    /// The first day with a value, `nil` without any data up to `asOf`.
    public let historyStart: LocalDay?
    /// Accounts without any transaction, in ascending order: their flows are unknown, so every change of their value
    /// counts as performance.
    public let approximateAccounts: [Int]
    /// Positions with a change of valuation that could not be split into flow and gain (no quantity, or a new
    /// quantity without a unit value), in ascending order: that change counts as a flow.
    public let approximatePositions: [Int]
    /// The currencies of the members that count, as upper-case codes in ascending order, "?" for a member without
    /// one (the key of the backend's summary). More than one: the report has no figure at all, the app has no
    /// exchange rates and amounts of two currencies are never added up.
    public let currencies: [String]
    /// Days with a gain or a loss, in ascending order; every other day has a return of zero.
    let links: [DayLink]

    /// `true` when the members are in more than one currency: every period is without a figure and `historyStart` is
    /// `nil`. Compute one currency at a time.
    public var hasMixedCurrencies: Bool { currencies.count > 1 }

    /// `true` when a figure of this report rests on an assumption: show it as approximate.
    public var isApproximate: Bool { !approximateAccounts.isEmpty || !approximatePositions.isEmpty }

    /// Every skipped day of the history, in ascending order (for the debug log).
    public var skippedDays: [LocalDay] { links.filter { $0.factor == nil }.map(\.day) }

    /// The return over `period`, ending on `asOf`.
    public subscript(period: ReturnPeriod) -> PeriodReturn {
        let anchor = period.start(asOf: asOf)
        let start = anchor ?? historyStart
        var value: Decimal?
        var skipped: [LocalDay] = []
        // A period needs a closing value on its anchor day and at least one day after it.
        if let start, let historyStart, historyStart <= start, start < asOf {
            value = cumulativeReturn(from: start, through: asOf)
            skipped = links.filter { $0.factor == nil && $0.day > start }.map(\.day)
        }
        var annualised: Decimal?
        if period == .sinceOrigin, let start, let value {
            annualised = Self.annualised(value, from: start, through: asOf)
        }
        return PeriodReturn(
            period: period, value: value, annualised: annualised, start: start, end: asOf, historyStart: historyStart,
            skippedDays: skipped)
    }

    /// The return from the close of `from` to the close of `through`, sub-period returns geometrically linked:
    /// (1 + r1) x (1 + r2) x ... - 1. `nil` outside the history (`from` before `historyStart`, `through` after `asOf`)
    /// or when `from` is after `through`.
    public func cumulativeReturn(from: LocalDay, through: LocalDay) -> Decimal? {
        guard let historyStart, historyStart <= from, from <= through, through <= asOf else { return nil }
        var growth: Decimal = 1
        for link in links where link.day > from && link.day <= through {
            if let factor = link.factor { growth *= factor }
        }
        return growth - 1
    }

    /// (1 + R)^(1/n) - 1 where n is the number of years, only when the period is longer than one year: "Returns for
    /// periods of less than one year must not be annualized" (GIPS Standards for Firms 2020, provision 2.A.12).
    /// Formula: GIPS Handbook, 3rd edition, section 3-5, provision 5.B.2.d, page 203,
    /// https://www.gipsstandards.org/wp-content/uploads/2021/03/gips-handbook-3rd-edition.pdf.
    /// n counts the whole calendar years, then the remaining days over 365 (this engine's convention: the handbook
    /// only says "the number of years"). The power goes through `Double`, hence the 6 decimals.
    static func annualised(_ cumulative: Decimal, from: LocalDay, through: LocalDay) -> Decimal? {
        guard from.adding(months: 12) < through else { return nil }
        var wholeYears = 1
        while from.adding(months: 12 * (wholeYears + 1)) <= through { wholeYears += 1 }
        let remainingDays = from.adding(months: 12 * wholeYears).days(to: through)
        let years = Double(wholeYears) + Double(remainingDays) / 365
        let growth = NSDecimalNumber(decimal: 1 + cumulative).doubleValue
        // A chain at or below zero (everything lost, or inconsistent data) has no annual equivalent.
        guard growth > 0 else { return nil }
        let yearly = pow(growth, 1 / years) - 1
        guard yearly.isFinite else { return nil }
        var exact = Decimal(yearly)
        var result = Decimal()
        NSDecimalRound(&result, &exact, 6, .plain)
        return result
    }
}
