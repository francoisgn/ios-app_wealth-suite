import Foundation

/// Which side of the net worth an account sits on, from its Powens account type name.
///
/// Source of the names: docs.powens.com, "Bank account types" › AccountTypeName values, 29 values read on
/// 2026-12-08 (https://docs.powens.com/api-reference/products/data-aggregation/bank-account-types#accounttypename-values).
/// The page lists the names with a one-line description and says nothing of assets or liabilities: the grouping
/// below is this app's reading of those descriptions (issue #16), each name placed explicitly.
public enum AccountKind: Equatable, Sendable {
    /// Money owed.
    case liability
    /// An asset that can be spent or moved within days.
    case liquid
    /// Any other asset: invested, locked or of unknown nature.
    case invested

    /// "Loan.", "Consumer credit account or personal loan.", "Revolving credit account / line of credit".
    static let liabilityTypes: Set<String> = ["loan", "consumercredit", "revolvingcredit"]

    /// Current accounts ("Checking account.", the deprecated "Joint account.", "Deposit account.", "Card.") and
    /// savings books ("Savings account.", "Livret A Savings Account", "Livret B Savings Account.", LDDS, "General
    /// Savings Account. (Compte sur Livre)", "Home Savings Account [...] (Compte Épargne Logement)"). The card sits
    /// with the current account so that its balance nets against it.
    static let liquidTypes: Set<String> = [
        "checking", "joint", "deposit", "card", "savings", "livret_a", "livret_b", "ldds", "csl", "cel",
    ]

    /// Securities, insurance and retirement contracts, employee savings, plans and term deposits ("Home Savings
    /// Plan", "Term Deposit Account"), real estate, crowdlending, and Powens' own "Unknown account type.".
    static let investedTypes: Set<String> = [
        "market", "pea", "lifeinsurance", "capitalisation", "per", "perp", "perco", "pee", "rsp", "madelin",
        "article83", "cat", "pel", "real_estate", "crowdlending", "unknown",
    ]

    /// No type, or a name Powens adds after this list was read, counts as an asset that is not liquid: it stays in
    /// the net worth without inflating the liquid part.
    public init(powensType: String?) {
        guard let powensType else {
            self = .invested
            return
        }
        if Self.liabilityTypes.contains(powensType) {
            self = .liability
        } else if Self.liquidTypes.contains(powensType) {
            self = .liquid
        } else {
            self = .invested
        }
    }
}

/// The totals of one currency at the end of one local day.
public struct NetWorthPoint: Equatable, Sendable, Identifiable {
    public let day: DayDate
    /// Start of that day in the time zone the series was computed for.
    public let date: Date
    /// Sum of the balances of the accounts that are not liabilities (an overdrawn account lowers it).
    public let assets: Decimal
    /// Debt as a positive figure: minus the sum of the balances of the liability accounts. The Powens
    /// documentation does not give the sign of a loan's `balance`; a debt is expected below zero, as the backend's
    /// own net worth (the plain sum of the balances) already assumes. Whatever the sign, assets minus liabilities
    /// is that same sum.
    public let liabilities: Decimal
    /// The part of `assets` held in liquid accounts (`AccountKind.liquid`).
    public let liquidAssets: Decimal

    public var id: Date { date }
    /// Sum of the balances of the enabled accounts, like `net_worth` of `GET /api/summary`.
    public var netWorth: Decimal { assets - liabilities }
    /// What is left of the liquid assets once every debt is paid.
    public var liquidNetWorth: Decimal { liquidAssets - liabilities }
    /// Liabilities over assets; nil without assets to compare to.
    public var debtToAssets: Decimal? { assets > 0 ? liabilities / assets : nil }
}

/// Turns balance observations into one point per local day (local-first: the backend sends raw observations and
/// the phone computes, issue #16).
public enum NetWorthSeries {
    /// Key of the accounts without a currency, the one the backend's summary uses.
    public static let unknownCurrency = "?"

    /// One series per currency, from the day of its first observation to the day of `now` (or of the last
    /// observation if the phone's clock is behind it). The value of a day is the state at its end: each account
    /// counts with its last observation so far (carried forward), unless that observation says it is disabled or
    /// has no balance. Days are those of `timeZone`, so a day lasts 23 or 25 hours when the clocks change.
    /// A row whose `observed_at` cannot be read is left out.
    public static func daily(_ rows: [BalanceObservation], through now: Date, timeZone: TimeZone)
        -> [String: [NetWorthPoint]]
    {
        let dated =
            rows
            .compactMap { row in BalanceObservation.date(row.observedAt).map { (date: $0, row: row) } }
            .sorted { ($0.date, $0.row.seq) < ($1.date, $1.row.seq) }
        guard let first = dated.first, let last = dated.last else { return [:] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let firstDay = calendar.startOfDay(for: first.date)
        let end = max(now, last.date)

        var series: [String: [NetWorthPoint]] = [:]
        var accounts: [Int: BalanceObservation] = [:]
        var next = dated.startIndex
        var offset = 0
        var day = firstDay
        while day <= end {
            // Each boundary is recomputed from the first day: adding a day to the previous boundary would keep
            // the shifted hour of a day that has no midnight.
            offset += 1
            guard let following = calendar.date(byAdding: .day, value: offset, to: firstDay).map(calendar.startOfDay)
            else { break }
            while next < dated.endIndex, dated[next].date < following {
                accounts[dated[next].row.idAccount] = dated[next].row
                next += 1
            }
            var totals: [String: Totals] = [:]
            for account in accounts.values where !account.disabled {
                guard let balance = account.balance else { continue }
                totals[account.currency ?? unknownCurrency, default: Totals()].add(balance, account.type)
            }
            // A currency keeps its series once seen, at zero when no account holds it any more.
            for currency in Set(series.keys).union(totals.keys) {
                let total = totals[currency] ?? Totals()
                series[currency, default: []].append(
                    NetWorthPoint(
                        day: DayDate(day, timeZone: timeZone), date: day, assets: total.assets,
                        liabilities: total.liabilities, liquidAssets: total.liquid))
            }
            day = following
        }
        return series
    }

    private struct Totals {
        var assets: Decimal = 0
        var liabilities: Decimal = 0
        var liquid: Decimal = 0

        mutating func add(_ balance: Decimal, _ type: String?) {
            switch AccountKind(powensType: type) {
            case .liability: liabilities -= balance
            case .liquid:
                assets += balance
                liquid += balance
            case .invested: assets += balance
            }
        }
    }

    /// Currency codes in the order the app lists them: alphabetical, the unknown currency last.
    public static func ordered(_ currencies: some Sequence<String>) -> [String] {
        currencies.sorted { ($0 == unknownCurrency ? 1 : 0, $0) < ($1 == unknownCurrency ? 1 : 0, $1) }
    }
}

/// The span of the chart.
public enum HistoryRange: String, CaseIterable, Sendable, Identifiable {
    case month, quarter, year, all

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .month: "1M"
        case .quarter: "3M"
        case .year: "1Y"
        case .all: "All"
        }
    }

    /// What the change line says after the figures.
    public var caption: String {
        switch self {
        case .month: "in 1 month"
        case .quarter: "in 3 months"
        case .year: "in 1 year"
        case .all: "since the start"
        }
    }

    /// The first day of the range ending on the day of `now`: the same day one, three or twelve calendar months
    /// earlier (itself included); nil for the whole history.
    func start(now: Date, calendar: Calendar) -> Date? {
        let months: Int
        switch self {
        case .month: months = 1
        case .quarter: months = 3
        case .year: months = 12
        case .all: return nil
        }
        return calendar.date(byAdding: .month, value: -months, to: calendar.startOfDay(for: now))
    }
}

/// What the screen shows for one currency over one range.
public struct NetWorthHistory: Equatable, Sendable {
    public let currency: String
    public let range: HistoryRange
    /// The days of the range, oldest first. A range that starts before the history starts at the first day known.
    public let points: [NetWorthPoint]

    /// - Parameter series: the daily points of `currency` (`NetWorthSeries.daily`), computed for `timeZone`.
    public init(currency: String, series: [NetWorthPoint], range: HistoryRange, now: Date, timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.currency = currency
        self.range = range
        if let start = range.start(now: now, calendar: calendar) {
            points = series.filter { $0.date >= start }
        } else {
            points = series
        }
    }

    /// Today's totals.
    public var latest: NetWorthPoint? { points.last }

    /// A line needs two days: under that the screen says the history starts today (issue #16).
    public var hasChart: Bool { points.count >= 2 }

    /// Net worth today minus net worth on the first day of the range; nil without two days to compare.
    public var change: Decimal? {
        guard hasChart, let first = points.first, let last = points.last else { return nil }
        return last.netWorth - first.netWorth
    }

    /// `change` as a share of the size of the starting net worth (so going from -1000 to -500 is +50 %); nil when
    /// it started at zero.
    public var changeFraction: Decimal? {
        guard let change, let first = points.first, first.netWorth != 0 else { return nil }
        return change / abs(first.netWorth)
    }
}

/// Amounts and percentages as the history screen writes them.
public enum HistoryFormat {
    /// An amount in its currency; the unknown currency is written as a plain number with two decimals.
    public static func amount(_ value: Decimal, currency: String, locale: Locale = .current) -> String {
        guard currency != NetWorthSeries.unknownCurrency else {
            return value.formatted(.number.precision(.fractionLength(2)).locale(locale))
        }
        return value.formatted(.currency(code: currency).locale(locale))
    }

    /// An amount that always carries its sign.
    public static func change(_ value: Decimal, currency: String, locale: Locale = .current) -> String {
        guard currency != NetWorthSeries.unknownCurrency else {
            return value.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always()).locale(locale))
        }
        return value.formatted(.currency(code: currency).sign(strategy: .always()).locale(locale))
    }

    /// A fraction as a percentage with one decimal (0.5 is "50.0%").
    public static func percent(_ fraction: Decimal, signed: Bool, locale: Locale = .current) -> String {
        let style = Decimal.FormatStyle.Percent.percent.precision(.fractionLength(1)).locale(locale)
        return fraction.formatted(signed ? style.sign(strategy: .always()) : style)
    }
}
